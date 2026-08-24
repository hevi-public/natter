import AVFoundation
import Foundation

// MARK: - voices

func listVoices() {
    let args = Options(Array(CommandLine.arguments.dropFirst(2)))
    let langFilter = args.named["lang"]?.lowercased()
    let voices = AVSpeechSynthesisVoice.speechVoices()
        .filter { langFilter == nil || $0.language.lowercased().hasPrefix(langFilter!) }
        .sorted { ($0.language, $0.name) < ($1.language, $1.name) }
    for v in voices {
        let quality: String
        switch v.quality {
        case .enhanced: quality = "enhanced"
        case .premium: quality = "premium"
        default: quality = "default"
        }
        print("\(v.language)  \(v.name.padding(toLength: 24, withPad: " ", startingAt: 0))  \(quality.padding(toLength: 9, withPad: " ", startingAt: 0))  \(v.identifier)")
    }
    print("\n\(voices.count) voices. Use --voice <identifier> with the speak command.")
}

// MARK: - speak

func runSpeak(_ args: [String]) async throws {
    let opts = Options(args)
    guard let text = opts.positional.first, !text.isEmpty else {
        throw CLIError("speak: missing text argument")
    }

    let utterance = AVSpeechUtterance(string: text)
    if let voiceID = opts.named["voice"] {
        guard let voice = AVSpeechSynthesisVoice(identifier: voiceID) else {
            throw CLIError("speak: unknown voice identifier '\(voiceID)' (see: speechtest voices)")
        }
        utterance.voice = voice
    }
    if let rate = opts.named["rate"].flatMap(Float.init) {
        utterance.rate = rate  // 0.0–1.0, default ~0.5
    }
    if let pitch = opts.named["pitch"].flatMap(Float.init) {
        utterance.pitchMultiplier = pitch  // 0.5–2.0
    }

    if let outPath = opts.named["out"] {
        let url = URL(fileURLWithPath: outPath)
        try await renderToFile(utterance, url: url)
        print("wrote \(url.path)")
    } else {
        try await speakAloud(utterance)
    }
}

/// Speaks through the default audio output and waits for completion.
private func speakAloud(_ utterance: AVSpeechUtterance) async throws {
    let synthesizer = AVSpeechSynthesizer()
    let delegate = SpeakDelegate()
    synthesizer.delegate = delegate
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        delegate.onFinish = { continuation.resume() }
        synthesizer.speak(utterance)
    }
}

/// Renders the utterance to an audio file instead of the speakers.
private func renderToFile(_ utterance: AVSpeechUtterance, url: URL) async throws {
    let synthesizer = AVSpeechSynthesizer()
    try? FileManager.default.removeItem(at: url)

    var audioFile: AVAudioFile?
    var writeError: Error?
    var finished = false

    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        synthesizer.write(utterance) { buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer, !finished else { return }
            if pcm.frameLength == 0 {
                // Zero-length buffer signals the end of synthesis (may arrive more than once).
                finished = true
                if let writeError {
                    continuation.resume(throwing: writeError)
                } else if audioFile == nil {
                    continuation.resume(throwing: CLIError("speak: synthesizer produced no audio"))
                } else {
                    continuation.resume()
                }
                return
            }
            do {
                if audioFile == nil {
                    audioFile = try AVAudioFile(forWriting: url, settings: pcm.format.settings)
                }
                try audioFile?.write(from: pcm)
            } catch {
                if writeError == nil { writeError = error }
            }
        }
    }
}

private final class SpeakDelegate: NSObject, AVSpeechSynthesizerDelegate {
    var onFinish: (() -> Void)?

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        onFinish?()
        onFinish = nil
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        onFinish?()
        onFinish = nil
    }
}
