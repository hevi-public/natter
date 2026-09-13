import AVFoundation
import Foundation
import NatterSpeech
import SpeechChatCore

// MARK: - voices
// `LocalTTS`, `bestFemaleVoice` and `renderToFile` live in NatterSpeech
// (moved from SpeechChatCore in PR 4.1, plan §3 Phase 4).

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

    // Default engine: Kokoro (local MLX model) — the user's current favorite.
    // Use --engine apple for AVSpeechSynthesizer, --engine qwen for Qwen3-TTS.
    // PR 4.4: validated against `TTSEngine` rather than compared as a bare
    // string; `LocalTTS.speak` keeps taking the raw name (its own CLI-facing
    // surface), now known-good by construction.
    let engineName = opts.named["engine"] ?? TTSEngine.kokoro.rawValue
    guard let engine = TTSEngine(rawValue: engineName) else {
        throw CLIError("speak: unknown --engine '\(engineName)' (kokoro | qwen | apple)")
    }
    if engine != .apple {
        try await LocalTTS.speak(
            engineName: engineName,
            text: text,
            voice: opts.named["voice"],
            instruct: opts.named["instruct"],
            outPath: opts.named["out"]
        )
        return
    }

    let utterance = AVSpeechUtterance(string: text)
    if let voiceID = opts.named["voice"] {
        guard let voice = AVSpeechSynthesisVoice(identifier: voiceID) else {
            throw CLIError("speak: unknown voice identifier '\(voiceID)' (see: speechtest voices)")
        }
        utterance.voice = voice
    } else if let voice = bestFemaleVoice() {
        utterance.voice = voice
        let quality = ["", "default", "enhanced", "premium"][voice.quality.rawValue]
        print("voice: \(voice.name) (\(voice.language), \(quality)) — override with --voice")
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
