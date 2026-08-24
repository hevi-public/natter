import AVFoundation
import Foundation
import Speech

// MARK: - authorization

func ensureSpeechAuthorization() async throws {
    let status = await withCheckedContinuation { (continuation: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
        SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
    }
    guard status == .authorized else {
        throw CLIError("speech recognition not authorized (status \(status.rawValue)) — check System Settings > Privacy & Security > Speech Recognition")
    }
}

func ensureMicrophoneAuthorization() async throws {
    let granted = await AVCaptureDevice.requestAccess(for: .audio)
    guard granted else {
        throw CLIError("microphone access denied — check System Settings > Privacy & Security > Microphone")
    }
}

// MARK: - file transcription (SFSpeechURLRecognitionRequest)

func classicTranscribeFile(url: URL, localeID: String?) async throws {
    try await ensureSpeechAuthorization()

    let locale = localeID.map(Locale.init(identifier:)) ?? Locale.current
    guard let recognizer = SFSpeechRecognizer(locale: locale) else {
        throw CLIError("no SFSpeechRecognizer for locale \(locale.identifier)")
    }
    guard recognizer.isAvailable else {
        throw CLIError("SFSpeechRecognizer for \(locale.identifier) is not available right now")
    }

    let request = SFSpeechURLRecognitionRequest(url: url)
    request.shouldReportPartialResults = false
    if recognizer.supportsOnDeviceRecognition {
        request.requiresOnDeviceRecognition = true
    }

    let transcript: String = try await withCheckedThrowingContinuation { continuation in
        var task: SFSpeechRecognitionTask?
        task = recognizer.recognitionTask(with: request) { result, error in
            if let result, result.isFinal {
                continuation.resume(returning: result.bestTranscription.formattedString)
                task = nil
            } else if let error {
                continuation.resume(throwing: error)
                task = nil
            }
        }
        _ = task
    }
    print(transcript)
}

// MARK: - live microphone (SFSpeechAudioBufferRecognitionRequest)

func classicListen(localeID: String?) async throws {
    try await ensureMicrophoneAuthorization()
    try await ensureSpeechAuthorization()

    let locale = localeID.map(Locale.init(identifier:)) ?? Locale.current
    guard let recognizer = SFSpeechRecognizer(locale: locale) else {
        throw CLIError("no SFSpeechRecognizer for locale \(locale.identifier)")
    }

    let request = SFSpeechAudioBufferRecognitionRequest()
    request.shouldReportPartialResults = true
    if recognizer.supportsOnDeviceRecognition {
        request.requiresOnDeviceRecognition = true
    }

    let engine = AVAudioEngine()
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
        request.append(buffer)
    }
    engine.prepare()
    try engine.start()

    print("[classic] listening (\(locale.identifier), on-device: \(recognizer.supportsOnDeviceRecognition)) — press Return to stop")

    let stream = AsyncThrowingStream<SFSpeechRecognitionResult, Error> { continuation in
        recognizer.recognitionTask(with: request) { result, error in
            if let result {
                continuation.yield(result)
                if result.isFinal { continuation.finish() }
            }
            if let error {
                continuation.finish(throwing: error)
            }
        }
    }

    // Stop when the user presses Return.
    let stopTask = Task.detached {
        _ = readLine()
        input.removeTap(onBus: 0)
        engine.stop()
        request.endAudio()
    }

    var finalTranscript = ""
    do {
        for try await result in stream {
            let text = result.bestTranscription.formattedString
            printPartial(text)
            if result.isFinal { finalTranscript = text }
        }
    } catch {
        // A cancellation error after endAudio is normal; anything else is real.
        stopTask.cancel()
        if finalTranscript.isEmpty { throw error }
    }
    stopTask.cancel()
    print("\nfinal: \(finalTranscript)")
}

/// Rewrites the current terminal line with the latest partial transcript.
/// Clips to the terminal width so the line never wraps — a wrapped line can't
/// be cleared with \r and leaves stale copies of itself on screen.
func printPartial(_ text: String) {
    let width = max(terminalWidth() - 1, 20)
    let flat = text.replacingOccurrences(of: "\n", with: " ")
    let clipped = flat.count > width ? "…" + flat.suffix(width - 1) : flat
    print("\r\u{1B}[2K\(clipped)", terminator: "")
    fflush(stdout)
}

/// Prints a finalized transcript segment as a permanent line, replacing any
/// partial text currently on the line.
func printFinalSegment(_ text: String) {
    print("\r\u{1B}[2K\(text)")
    fflush(stdout)
}

func terminalWidth() -> Int {
    var ws = winsize()
    if ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws) == 0, ws.ws_col > 0 {
        return Int(ws.ws_col)
    }
    return 80
}
