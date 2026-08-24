import AVFoundation
import Foundation
import Speech

/// Interruptible voice conversation with a persistent, streaming Claude session:
///   mic → SpeechAnalyzer → claude (stream-json) → sentence-chunked TTS → speakers
///
/// One `claude` process lives for the whole conversation (context carries over).
/// Reply text streams in as deltas; each completed sentence is synthesized while
/// the previous one is still playing, so speech starts before the reply is done.
/// The TTS plays through the same AVAudioEngine that captures the mic, with
/// voice processing (echo cancellation) enabled — talk over the bot to interrupt.
func runChat(_ args: [String]) async throws {
    let opts = Options(args)
    let engineName = opts.named["engine"] ?? "kokoro"
    let ttsVoice = opts.named["voice"]
    // Short pause = eager send; a false trigger mid-thought is repaired by the
    // continuation logic below instead of making the user wait out a long pause.
    let pauseSeconds = opts.named["pause"].flatMap(Double.init) ?? 0.8
    // Speech within this window of a send — while the reply is under two
    // sentences — is treated as a continuation of the same thought.
    let newThoughtSeconds = opts.named["new-thought"].flatMap(Double.init) ?? 4.0

    try await ensureMicrophoneAuthorization()

    let transcriber = try await makeTranscriber(localeID: opts.named["locale"], volatileResults: true)
    let analyzer = SpeechAnalyzer(modules: [transcriber])
    guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
        throw CLIError("no compatible audio format for SpeechTranscriber")
    }

    let audio = AVAudioEngine()
    let input = audio.inputNode
    let player = AVAudioPlayerNode()
    audio.attach(player)
    audio.connect(player, to: audio.mainMixerNode, format: nil)

    var echoCancellation = opts.named["aec"] != "off"
    if echoCancellation {
        do {
            try input.setVoiceProcessingEnabled(true)
        } catch {
            echoCancellation = false
        }
    }

    // All state changes flow through one event stream consumed by a single
    // loop below — no shared mutable state across tasks.
    enum Event {
        case transcript(text: String, isFinal: Bool)
        case micLevel(Float)
        case tick
        case forceSend
        case claudeReady(session: String)
        case claudeDelta(String)
        case claudeBlockDone
        case claudeToolUse(name: String)
        case claudeTurnDone(isError: Bool, message: String?)
        case claudeFailed(String)
        case spokenStart
        case spokenEnd
        case quit
    }
    let (events, eventBuilder) = AsyncStream<Event>.makeStream()

    let (inputSequence, inputBuilder) = AsyncStream<AnalyzerInput>.makeStream()
    // With voice processing enabled the input node delivers a multichannel
    // format (processed mic + echo-reference channels). Channel 0 is the
    // processed mic signal — extract it to mono before resampling, otherwise
    // the downmix across reference channels turns speech into near-silence.
    let micFormat = input.outputFormat(forBus: 0)
    guard micFormat.commonFormat == .pcmFormatFloat32,
          let monoFormat = AVAudioFormat(
              commonFormat: .pcmFormatFloat32,
              sampleRate: micFormat.sampleRate,
              channels: 1,
              interleaved: false
          ),
          let converter = AVAudioConverter(from: monoFormat, to: analyzerFormat)
    else {
        throw CLIError("cannot convert \(micFormat) to \(analyzerFormat)")
    }
    input.installTap(onBus: 0, bufferSize: 4096, format: micFormat) { buffer, _ in
        guard let src = buffer.floatChannelData, buffer.frameLength > 0,
              let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameLength)
        else { return }
        mono.frameLength = buffer.frameLength
        memcpy(mono.floatChannelData![0], src[0], Int(buffer.frameLength) * MemoryLayout<Float>.size)

        // Cheap mic level estimate (sampled, not full RMS) for fast barge-in:
        // recognition takes over a second, energy shows up in ~100ms.
        var levelAccumulator: Float = 0
        let frames = Int(mono.frameLength)
        let samples = mono.floatChannelData![0]
        var sampleCount = 0
        for i in stride(from: 0, to: frames, by: 16) {
            levelAccumulator += abs(samples[i])
            sampleCount += 1
        }
        eventBuilder.yield(.micLevel(levelAccumulator / Float(max(sampleCount, 1))))

        let ratio = analyzerFormat.sampleRate / micFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(mono.frameLength) * ratio) + 16
        guard let converted = AVAudioPCMBuffer(pcmFormat: analyzerFormat, frameCapacity: capacity) else { return }
        var fed = false
        var convError: NSError?
        converter.convert(to: converted, error: &convError) { _, outStatus in
            if fed {
                outStatus.pointee = .noDataNow
                return nil
            }
            fed = true
            outStatus.pointee = .haveData
            return mono
        }
        if convError == nil, converted.frameLength > 0 {
            inputBuilder.yield(AnalyzerInput(buffer: converted))
        }
    }

    audio.prepare()
    try audio.start()
    try await analyzer.start(inputSequence: inputSequence)

    // Interruption epoch: bumping it invalidates every queued/playing sentence.
    let epoch = Epoch()

    let claude = try ClaudeStream()
    // Persistent TTS process: model loads once (overlapping chat startup),
    // then each sentence costs only generation time instead of a full
    // process spawn + model load.
    let ttsWorker: TTSWorker? = engineName == "apple" ? nil : try TTSWorker(engineName: engineName)
    let claudePumpTask = Task {
        for await streamEvent in claude.events {
            switch streamEvent {
            case .ready(let session): eventBuilder.yield(.claudeReady(session: session))
            case .delta(let text): eventBuilder.yield(.claudeDelta(text))
            case .blockDone: eventBuilder.yield(.claudeBlockDone)
            case .toolUse(let name): eventBuilder.yield(.claudeToolUse(name: name))
            case .turnDone(let isError, let message): eventBuilder.yield(.claudeTurnDone(isError: isError, message: message))
            case .died(let reason): eventBuilder.yield(.claudeFailed(reason))
            }
        }
    }

    // TTS pipeline: sentences → (generate wav) → wavs → (play). Two stages so
    // the next sentence is synthesized while the current one is still playing.
    let (sentences, sentenceBuilder) = AsyncStream<(String, Int)>.makeStream()
    let (wavs, wavBuilder) = AsyncStream<(URL, Int)>.makeStream()

    let genWorkerTask = Task {
        for await (sentence, sentenceEpoch) in sentences {
            guard sentenceEpoch == epoch.current() else { continue }
            let generated: URL?
            if let ttsWorker {
                generated = try? await ttsWorker.generate(text: sentence, voice: ttsVoice)
            } else {
                generated = try? await appleGenerateWav(text: sentence, voiceID: ttsVoice)
            }
            guard let wav = generated else {
                fputs("\n[tts failed for: \(sentence.prefix(40))…]\n", stderr)
                continue
            }
            if sentenceEpoch == epoch.current() {
                wavBuilder.yield((wav, sentenceEpoch))
            } else {
                try? FileManager.default.removeItem(at: wav)
            }
        }
        wavBuilder.finish()
    }

    let playWorkerTask = Task {
        var lastFormat: AVAudioFormat?
        for await (wav, wavEpoch) in wavs {
            defer { try? FileManager.default.removeItem(at: wav) }
            guard wavEpoch == epoch.current() else { continue }
            guard let file = try? AVAudioFile(forReading: wav) else { continue }
            if lastFormat != file.processingFormat {
                audio.disconnectNodeOutput(player)
                audio.connect(player, to: audio.mainMixerNode, format: file.processingFormat)
                lastFormat = file.processingFormat
            }
            eventBuilder.yield(.spokenStart)
            player.scheduleFile(file, at: nil, completionHandler: nil)
            player.play()
            // Wait out the file's duration rather than trusting completion
            // callbacks (which are unreliable across stop()), checking for
            // interruption as we go.
            var remaining = Double(file.length) / file.processingFormat.sampleRate
            while remaining > 0, wavEpoch == epoch.current() {
                try? await Task.sleep(for: .milliseconds(100))
                remaining -= 0.1
            }
            eventBuilder.yield(.spokenEnd)
        }
    }

    let transcriptTask = startTranscriptPump(transcriber) { text, isFinal in
        eventBuilder.yield(.transcript(text: text, isFinal: isFinal))
    } onError: { message in
        fputs("\ntranscriber error: \(message)\n", stderr)
        eventBuilder.yield(.quit)
    }
    let tickerTask = Task {
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
            eventBuilder.yield(.tick)
        }
    }
    // Raw terminal mode so single keypresses arrive immediately:
    // Space = send the current utterance now, Return/q = quit.
    var savedTermios = termios()
    let interactiveTTY = isatty(STDIN_FILENO) == 1
    if interactiveTTY {
        tcgetattr(STDIN_FILENO, &savedTermios)
        var raw = savedTermios
        raw.c_lflag &= ~tcflag_t(ECHO | ICANON)
        raw.c_cc.16 = 1  // VMIN: deliver every byte
        raw.c_cc.17 = 0  // VTIME: no read timeout
        tcsetattr(STDIN_FILENO, TCSANOW, &raw)
    }
    let keyTask = Task.detached {
        var byte: UInt8 = 0
        while true {
            let count = read(STDIN_FILENO, &byte, 1)
            guard count > 0 else {
                eventBuilder.yield(.quit)
                return
            }
            switch byte {
            case 0x20:
                eventBuilder.yield(.forceSend)
            case 0x0A, 0x0D, UInt8(ascii: "q"):
                eventBuilder.yield(.quit)
                return
            default:
                break
            }
        }
    }

    print("chat ready (tts: \(engineName), streaming claude session, echo cancellation: \(echoCancellation ? "on" : "OFF — barge-in disabled, use headphones"))")
    print("speak when ready; pause \(String(format: "%.1f", pauseSeconds))s (or Space) to send — keep talking to continue your thought; talk over the bot to interrupt; Return to quit\n")

    var finals: [String] = []
    var volatileText = ""
    var lastActivity = Date()
    var speaking = false
    var inTurn = false
    var turnEpoch = 0
    var replyBuffer = ""
    var lastSentUtterance = ""
    var turnStartedAt = Date.distantPast
    var turnSentenceCount = 0
    // The you:/claude: lines print only once the reply actually starts, so a
    // send that gets cancelled by a continuation leaves no trace on screen.
    var turnHeaderPrinted = false
    var forceSendArmed = false
    // Without echo cancellation, transcripts of the bot's own voice keep
    // arriving for a while after playback ends (recognition lags the audio).
    var echoCooldownUntil = Date.distantPast

    // Noise floor tracked while the bot is silent; used by the fast
    // energy-based barge-in below.
    var noiseFloor: Float = 0.005
    var loudBufferCount = 0
    let vadEnabled = opts.named["vad"] != "off"

    func interruptPlayback() {
        _ = epoch.bump()
        player.stop()
        speaking = false
        replyBuffer = ""
    }

    func bargeIn() {
        interruptPlayback()
        if inTurn {
            claude.interrupt()
            inTurn = false
        }
        lastSentUtterance = ""
        print("\n[interrupted]")
    }

    /// The user resumed talking right after an eager send, before the reply
    /// got anywhere — they weren't done. Cancel the reply and put the sent
    /// fragment back so their continuing speech extends it into one utterance.
    func isContinuation() -> Bool {
        inTurn
            && !lastSentUtterance.isEmpty
            && turnSentenceCount < 2
            && Date().timeIntervalSince(turnStartedAt) < newThoughtSeconds
    }

    func continueUtterance() {
        interruptPlayback()
        claude.interrupt()
        inTurn = false
        finals = [lastSentUtterance]
        lastSentUtterance = ""
        // Only mark the seam if the reply had already started printing;
        // an invisible cancel stays invisible.
        if turnHeaderPrinted { print("\n[continuing]") }
    }

    // Only finalized text is ever sent. Volatile text is display-only: the
    // recognizer will re-deliver that same audio as a final shortly after,
    // so sending it would duplicate the words when a continuation merges.
    func takeUtterance() -> String? {
        let utterance = finals.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        finals.removeAll()
        return utterance.isEmpty ? nil : utterance
    }

    func sendUtterance(_ utterance: String) {
        inTurn = true
        turnEpoch = epoch.current()
        replyBuffer = ""
        lastSentUtterance = utterance
        turnStartedAt = Date()
        turnSentenceCount = 0
        turnHeaderPrinted = false
        forceSendArmed = false
        claude.send(utterance)
    }

    func printTurnHeaderIfNeeded() {
        guard !turnHeaderPrinted else { return }
        turnHeaderPrinted = true
        printFinalSegment("you: \(lastSentUtterance)")
        print("claude: ", terminator: "")
        fflush(stdout)
    }

    for await event in events {
        switch event {
        case .transcript(let text, let isFinal):
            if !echoCancellation, Date() < echoCooldownUntil {
                finals.removeAll()
                volatileText = ""
                continue
            }
            if speaking || inTurn {
                // Without echo cancellation the bot hears its own voice while
                // audio plays — ignore the mic in that mode. Short fragments
                // are ignored as echo/noise everywhere.
                if speaking, !echoCancellation { continue }
                guard text.count >= 4 else { continue }
                if isContinuation() {
                    continueUtterance()
                } else {
                    bargeIn()
                }
            }
            lastActivity = Date()
            if isFinal {
                if !text.isEmpty { finals.append(text) }
                volatileText = ""
            } else {
                volatileText = text
            }
            if !inTurn {
                printPartial(volatileText.isEmpty ? finals.joined(separator: " ") : volatileText)
            }
            if forceSendArmed, !inTurn, !speaking, volatileText.isEmpty,
               let utterance = takeUtterance() {
                forceSendArmed = false
                sendUtterance(utterance)
            }

        case .micLevel(let level):
            if !speaking {
                // Slow-moving average of ambient level while the bot is quiet.
                noiseFloor = noiseFloor * 0.95 + level * 0.05
                loudBufferCount = 0
            } else if vadEnabled, echoCancellation {
                // Fast barge-in: sustained energy well above the noise floor
                // while the bot talks means the user is speaking — stop now
                // instead of waiting ~1.5s for the recognizer to produce text.
                if level > max(noiseFloor * 6, 0.006) {
                    loudBufferCount += 1
                    if loudBufferCount >= 4 {  // ~350ms of sustained sound
                        loudBufferCount = 0
                        if isContinuation() {
                            continueUtterance()
                        } else {
                            bargeIn()
                        }
                    }
                } else if loudBufferCount > 0 {
                    loudBufferCount -= 1
                }
            }

        case .tick:
            guard !speaking, !inTurn else { continue }
            let idle = Date().timeIntervalSince(lastActivity)
            // Safety valve: if the recognizer leaves text volatile through a
            // long silence, promote it ourselves rather than stalling forever.
            if !volatileText.isEmpty, idle > max(pauseSeconds * 4, 3.0) {
                finals.append(volatileText)
                volatileText = ""
            }
            let ready = !finals.isEmpty && volatileText.isEmpty && idle > pauseSeconds
            guard ready, let utterance = takeUtterance() else { continue }
            sendUtterance(utterance)

        case .forceSend:
            guard !inTurn, !speaking else { continue }
            if volatileText.isEmpty, let utterance = takeUtterance() {
                sendUtterance(utterance)
            } else {
                // The tail of the speech hasn't finalized yet — fire the send
                // the moment it does.
                forceSendArmed = true
            }

        case .claudeBlockDone:
            if inTurn, epoch.current() == turnEpoch {
                let rest = replyBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                replyBuffer = ""
                if !rest.isEmpty {
                    sentenceBuilder.yield((cleanForSpeech(rest), turnEpoch))
                    turnSentenceCount += 1
                }
            }

        case .claudeToolUse(let name):
            if inTurn {
                printTurnHeaderIfNeeded()
                print("\n[\(name)…] ", terminator: "")
                fflush(stdout)
            }

        case .claudeDelta(let text):
            guard inTurn else { continue }
            printTurnHeaderIfNeeded()
            print(text, terminator: "")
            fflush(stdout)
            guard epoch.current() == turnEpoch else { continue }
            replyBuffer += text
            for sentence in extractSentences(from: &replyBuffer) {
                sentenceBuilder.yield((cleanForSpeech(sentence), turnEpoch))
                turnSentenceCount += 1
            }

        case .claudeTurnDone(let isError, let message):
            if inTurn {
                if turnHeaderPrinted { print("") }
                if isError {
                    printTurnHeaderIfNeeded()
                    printFinalSegment("claude error: \(message ?? "(turn aborted)")")
                } else if epoch.current() == turnEpoch {
                    let rest = replyBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !rest.isEmpty { sentenceBuilder.yield((cleanForSpeech(rest), turnEpoch)) }
                }
            }
            inTurn = false
            replyBuffer = ""
            lastSentUtterance = ""
            lastActivity = Date()

        case .claudeReady:
            // The init event can arrive mid-turn and garble the streamed
            // reply text, so the session start isn't printed.
            break

        case .claudeFailed(let reason):
            printFinalSegment("claude process died: \(reason)")
            eventBuilder.yield(.quit)

        case .spokenStart:
            speaking = true

        case .spokenEnd:
            speaking = false
            lastActivity = Date()
            if !echoCancellation {
                echoCooldownUntil = Date().addingTimeInterval(2.0)
            }

        case .quit:
            interruptPlayback()
            input.removeTap(onBus: 0)
            audio.stop()
            inputBuilder.finish()
            sentenceBuilder.finish()
            claude.shutdown()
            ttsWorker?.shutdown()
            transcriptTask.cancel()
            claudePumpTask.cancel()
            genWorkerTask.cancel()
            playWorkerTask.cancel()
            tickerTask.cancel()
            keyTask.cancel()
            if interactiveTTY {
                tcsetattr(STDIN_FILENO, TCSANOW, &savedTermios)
            }
            print("\nbye")
            return
        }
    }
}

// MARK: - transcript pump

private func startTranscriptPump(
    _ transcriber: SpeechTranscriber,
    into yield: @escaping (String, Bool) -> Void,
    onError: @escaping (String) -> Void
) -> Task<Void, Never> {
    Task {
        do {
            for try await result in transcriber.results {
                let text = String(result.text.characters).trimmingCharacters(in: .whitespaces)
                yield(text, result.isFinal)
            }
        } catch {
            onError(error.localizedDescription)
        }
    }
}

// MARK: - streaming claude session

private let voiceSystemPrompt = """
You are in a spoken voice conversation. Reply in one to three short sentences \
of plain conversational text. No markdown, no lists, no code blocks, no emoji.
"""

/// A persistent `claude -p` process speaking stream-json over stdin/stdout.
/// One instance = one conversation; context carries across turns.
private final class ClaudeStream {
    enum StreamEvent {
        case ready(session: String)
        case delta(String)
        case blockDone
        case toolUse(name: String)
        case turnDone(isError: Bool, message: String?)
        case died(String)
    }

    let events: AsyncStream<StreamEvent>
    private let eventsBuilder: AsyncStream<StreamEvent>.Continuation
    private let process = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()

    init() throws {
        (events, eventsBuilder) = AsyncStream<StreamEvent>.makeStream()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [
            "claude", "-p",
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--include-partial-messages",
            "--verbose",
            "--append-system-prompt", voiceSystemPrompt,
        ]
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice

        var buffer = Data()
        let builder = eventsBuilder
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            buffer.append(data)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<newline])
                buffer = Data(buffer[buffer.index(after: newline)...])
                ClaudeStream.parse(line: line, into: builder)
            }
        }
        process.terminationHandler = { process in
            builder.yield(.died("exit status \(process.terminationStatus)"))
        }
        try process.run()
    }

    private static func parse(line: Data, into builder: AsyncStream<StreamEvent>.Continuation) {
        guard !line.isEmpty,
              let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = json["type"] as? String
        else { return }
        switch type {
        case "system":
            if json["subtype"] as? String == "init", let session = json["session_id"] as? String {
                builder.yield(.ready(session: session))
            }
        case "stream_event":
            guard let event = json["event"] as? [String: Any] else { break }
            switch event["type"] as? String {
            case "content_block_delta":
                if let delta = event["delta"] as? [String: Any],
                   delta["type"] as? String == "text_delta",
                   let text = delta["text"] as? String {
                    builder.yield(.delta(text))
                }
            case "content_block_stop":
                // A text block can end mid-turn (e.g. before tool use); flush
                // so its trailing sentence gets spoken without waiting for
                // the whole turn.
                builder.yield(.blockDone)
            case "content_block_start":
                if let block = event["content_block"] as? [String: Any],
                   block["type"] as? String == "tool_use",
                   let name = block["name"] as? String {
                    builder.yield(.toolUse(name: name))
                }
            default:
                break
            }
        case "result":
            builder.yield(.turnDone(
                isError: json["is_error"] as? Bool ?? false,
                message: json["result"] as? String
            ))
        default:
            break
        }
    }

    func send(_ text: String) {
        write([
            "type": "user",
            "message": ["role": "user", "content": [["type": "text", "text": text]]],
        ])
    }

    /// Asks Claude to stop generating the current turn (used on barge-in).
    func interrupt() {
        write([
            "type": "control_request",
            "request_id": UUID().uuidString,
            "request": ["subtype": "interrupt"],
        ])
    }

    private func write(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        stdinPipe.fileHandleForWriting.write(data)
        stdinPipe.fileHandleForWriting.write(Data([0x0A]))
    }

    func shutdown() {
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        try? stdinPipe.fileHandleForWriting.close()
        process.terminate()
    }
}

// MARK: - helpers

/// Thread-safe interruption counter shared between the event loop and workers.
private final class Epoch: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func current() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
    func bump() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}

/// Removes complete sentences from the front of the buffer and returns them.
/// A sentence ends at . ! ? followed by whitespace (so "3.5" survives), or at
/// a newline. Trailing text without a terminator stays in the buffer.
private func extractSentences(from buffer: inout String) -> [String] {
    var sentences: [String] = []
    var index = buffer.startIndex
    while index < buffer.endIndex {
        let char = buffer[index]
        let next = buffer.index(after: index)
        let isEnd = char == "\n"
            || (".!?".contains(char) && next < buffer.endIndex && buffer[next].isWhitespace)
        if isEnd {
            let sentence = String(buffer[..<next]).trimmingCharacters(in: .whitespacesAndNewlines)
            buffer.removeSubrange(buffer.startIndex..<next)
            index = buffer.startIndex
            if !sentence.isEmpty { sentences.append(sentence) }
        } else {
            index = next
        }
    }
    return sentences
}

/// Strips characters that TTS engines tend to read out loud or stumble on.
private func cleanForSpeech(_ text: String) -> String {
    text.replacingOccurrences(of: "*", with: "")
        .replacingOccurrences(of: "`", with: "")
        .replacingOccurrences(of: "#", with: "")
        .trimmingCharacters(in: .whitespaces)
}

