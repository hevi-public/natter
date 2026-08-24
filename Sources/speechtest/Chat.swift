import AVFoundation
import Foundation
import Speech

/// Interruptible voice conversation:
///   mic → SpeechAnalyzer → claude -p → TTS → speakers
///
/// The TTS reply plays through the same AVAudioEngine that captures the mic,
/// with voice processing (echo cancellation) enabled, so speech recognition
/// keeps running while the bot talks — start speaking to interrupt it.
func runChat(_ args: [String]) async throws {
    let opts = Options(args)
    let engineName = opts.named["engine"] ?? "kokoro"
    let ttsVoice = opts.named["voice"]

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

    // All state changes flow through one event stream consumed by a single
    // loop below — no shared mutable state across tasks.
    enum Event {
        case transcript(text: String, isFinal: Bool)
        case tick
        case playbackDone
        case quit
    }
    let (events, eventBuilder) = AsyncStream<Event>.makeStream()

    let transcriptTask = Task {
        do {
            for try await result in transcriber.results {
                let text = String(result.text.characters).trimmingCharacters(in: .whitespaces)
                eventBuilder.yield(.transcript(text: text, isFinal: result.isFinal))
            }
        } catch {
            fputs("\ntranscriber error: \(error.localizedDescription)\n", stderr)
            eventBuilder.yield(.quit)
        }
    }
    let tickerTask = Task {
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
            eventBuilder.yield(.tick)
        }
    }
    let quitTask = Task.detached {
        _ = readLine()
        eventBuilder.yield(.quit)
    }

    print("chat ready (tts: \(engineName), echo cancellation: \(echoCancellation ? "on" : "OFF — use headphones or the bot hears itself"))")
    print("speak when ready; talk over the bot to interrupt; press Return to quit\n")

    var finals: [String] = []
    var volatileText = ""
    var lastActivity = Date()
    var speaking = false
    var claudeSession: String?

    func stopPlayback() {
        player.stop()
        speaking = false
    }

    for await event in events {
        switch event {
        case .transcript(let text, let isFinal):
            if speaking {
                // Without echo cancellation the bot hears its own voice, so
                // barge-in would immediately self-trigger — ignore the mic
                // while speaking in that mode.
                guard echoCancellation else { continue }
                // Barge-in: real speech while the bot is talking cuts it off.
                // Short fragments are ignored as echo/noise.
                guard text.count >= 4 else { continue }
                stopPlayback()
                print("[interrupted]")
            }
            lastActivity = Date()
            if isFinal {
                if !text.isEmpty { finals.append(text) }
                volatileText = ""
            } else {
                volatileText = text
            }
            printPartial(volatileText.isEmpty ? finals.joined(separator: " ") : volatileText)

        case .tick:
            guard !speaking else { continue }
            let idle = Date().timeIntervalSince(lastActivity)
            // A pause finalizes the utterance: short pause when the recognizer
            // already finalized, longer if volatile text is still hanging.
            let ready = (!finals.isEmpty && volatileText.isEmpty && idle > 1.2)
                || ((!finals.isEmpty || !volatileText.isEmpty) && idle > 2.5)
            guard ready else { continue }
            var utterance = finals.joined(separator: " ")
            if !volatileText.isEmpty { utterance += " " + volatileText }
            utterance = utterance.trimmingCharacters(in: .whitespaces)
            finals.removeAll()
            volatileText = ""
            guard !utterance.isEmpty else { continue }

            printFinalSegment("you: \(utterance)")
            printPartial("claude is thinking…")
            do {
                let (reply, session) = try await askClaude(utterance, resume: claudeSession)
                claudeSession = session
                printFinalSegment("claude: \(reply)")
                printPartial("generating speech…")
                let wav = try await generateReplyAudio(engineName: engineName, text: reply, voice: ttsVoice)
                printPartial("")
                let file = try AVAudioFile(forReading: wav)
                audio.disconnectNodeOutput(player)
                audio.connect(player, to: audio.mainMixerNode, format: file.processingFormat)
                speaking = true
                lastActivity = Date()
                player.scheduleFile(file, at: nil, completionCallbackType: .dataPlayedBack) { _ in
                    try? FileManager.default.removeItem(at: wav)
                    eventBuilder.yield(.playbackDone)
                }
                player.play()
            } catch {
                printFinalSegment("error: \(error.localizedDescription)")
            }

        case .playbackDone:
            speaking = false
            lastActivity = Date()

        case .quit:
            stopPlayback()
            input.removeTap(onBus: 0)
            audio.stop()
            inputBuilder.finish()
            transcriptTask.cancel()
            tickerTask.cancel()
            quitTask.cancel()
            print("\nbye")
            return
        }
    }
}

// MARK: - claude -p bridge

private let voiceSystemPrompt = """
You are in a spoken voice conversation. Reply in one to three short sentences \
of plain conversational text. No markdown, no lists, no code blocks, no emoji.
"""

/// Sends one user turn to `claude -p` and returns (reply, sessionID).
/// Passing the previous sessionID resumes the conversation so Claude keeps context.
private func askClaude(_ text: String, resume sessionID: String?) async throws -> (String, String?) {
    var args = ["claude", "-p", "--output-format", "json", "--append-system-prompt", voiceSystemPrompt]
    if let sessionID {
        args += ["--resume", sessionID]
    }
    args.append(text)

    let output = try await runCapturing("/usr/bin/env", args)
    guard let data = output.data(using: .utf8),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else {
        throw CLIError("claude returned unparseable output: \(output.prefix(200))")
    }
    if let isError = json["is_error"] as? Bool, isError {
        throw CLIError("claude error: \((json["result"] as? String) ?? output.prefix(200).description)")
    }
    guard let reply = json["result"] as? String, !reply.isEmpty else {
        throw CLIError("claude returned an empty reply")
    }
    return (reply, json["session_id"] as? String)
}

private func generateReplyAudio(engineName: String, text: String, voice: String?) async throws -> URL {
    if engineName == "apple" {
        return try await appleGenerateWav(text: text, voiceID: voice)
    }
    return try await LocalTTS.generateWav(engineName: engineName, text: text, voice: voice, instruct: nil)
}

/// Runs a process and returns stdout, without blocking the cooperative thread pool.
private func runCapturing(_ launchPath: String, _ args: [String]) async throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: launchPath)
    process.arguments = args
    let stdout = Pipe()
    process.standardOutput = stdout
    process.standardError = FileHandle.nullDevice

    let data: Data = try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global().async {
            do {
                try process.run()
                let data = stdout.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else {
                    continuation.resume(throwing: CLIError("\(args.first ?? launchPath) exited with status \(process.terminationStatus)"))
                    return
                }
                continuation.resume(returning: data)
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
    return String(decoding: data, as: UTF8.self)
}
