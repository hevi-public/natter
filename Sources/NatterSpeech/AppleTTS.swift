import AVFoundation
import Foundation
import NatterSupport

// Moved from SpeechChatCore/AppleTTS.swift in PR 4.1 (plan §3 Phase 4),
// verbatim. `CLIError` was the SpeechChatCore re-export of
// `NatterSupport.CLIError`; now the real thing, via `import NatterSupport`.

// MARK: - AVSpeechSynthesizer helpers

/// Renders text to a temp audio file with AVSpeechSynthesizer; caller deletes it.
func appleGenerateWav(text: String, voiceID: String?) async throws -> URL {
    let utterance = AVSpeechUtterance(string: text)
    if let voice = appleVoice(for: voiceID) {
        utterance.voice = voice
    }
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("natter-reply-\(UUID().uuidString).caf")
    try await renderToFile(utterance, url: url)
    return url
}

/// The voice `appleGenerateWav` speaks `voiceID` in: that voice when it is
/// installed, else the best female one. One function so the voice a timing
/// record names (`AppleSynthesizer.resolvedVoice`) is the one that was heard.
func appleVoice(for voiceID: String?) -> AVSpeechSynthesisVoice? {
    if let voiceID, let voice = AVSpeechSynthesisVoice(identifier: voiceID) {
        return voice
    }
    return bestFemaleVoice()
}

/// Best installed female voice: premium > enhanced > compact, preferring en-US.
public func bestFemaleVoice(languagePrefix: String = "en") -> AVSpeechSynthesisVoice? {
    bestVoice(gender: .female, languagePrefix: languagePrefix)
}

/// Best installed voice of `gender`: premium > enhanced > compact, preferring
/// en-US. Skips the Eloquence and novelty voice families. Automatically picks
/// up higher-quality voices once they are downloaded in System Settings
/// (Accessibility > Spoken Content > System Voice > Manage Voices…).
/// `excluding` lets a caller ask for a voice that is audibly NOT another one
/// (see SpeechType.announcement).
public func bestVoice(
    gender: AVSpeechSynthesisVoiceGender,
    languagePrefix: String = "en",
    excluding excludedIdentifier: String? = nil
) -> AVSpeechSynthesisVoice? {
    let candidates = AVSpeechSynthesisVoice.speechVoices().filter {
        $0.language.hasPrefix(languagePrefix)
            && $0.gender == gender
            && $0.identifier.hasPrefix("com.apple.voice.")
            && $0.identifier != excludedIdentifier
    }
    func rank(_ v: AVSpeechSynthesisVoice) -> (Int, Int) {
        let quality: Int
        switch v.quality {
        case .premium: quality = 3
        case .enhanced: quality = 2
        default: quality = 1
        }
        return (quality, v.language == "en-US" ? 1 : 0)
    }
    return candidates.max { rank($0) < rank($1) }
}

/// Renders the utterance to an audio file instead of the speakers.
public func renderToFile(_ utterance: AVSpeechUtterance, url: URL) async throws {
    let synthesizer = AVSpeechSynthesizer()
    try? FileManager.default.removeItem(at: url)

    // A throw must leave nothing behind. Callers treat a thrown render as "no
    // file produced": the engine's TTS stage does `try? await appleGenerateWav`
    // and moves on, and the per-sentence `removeItem` cleanup only ever sees
    // URLs that were returned successfully — so anything left at `url` here is
    // orphaned in the temp directory for the life of the process.
    var succeeded = false
    defer { if !succeeded { try? FileManager.default.removeItem(at: url) } }

    var audioFile: AVAudioFile?
    var writeError: Error?
    var finished = false

    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        synthesizer.write(utterance) { buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer, !finished else { return }
            if pcm.frameLength == 0 {
                // Zero-length buffer signals the end of synthesis (may arrive more than once).
                finished = true
                let wroteAudio = audioFile != nil
                // Release the writer before resuming: AVAudioFile finalizes the
                // container in deinit, and a WAV's RIFF/data chunk sizes are only
                // rewritten then. Returning while it is still open yields a file
                // full of samples that every reader sees as zero-length audio.
                audioFile = nil
                if let writeError {
                    continuation.resume(throwing: writeError)
                } else if !wroteAudio {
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

    // The finalized file must read back as real audio: callers that feed it to
    // AVAudioFile drop anything reporting length 0 without a word. The two
    // failures are reported separately — an unreadable file (bad path, full
    // volume, unsupported container) points at the filesystem, while a
    // readable but empty one points back at finalization, and collapsing them
    // sends the next debugger to the wrong place.
    let written: AVAudioFile
    do {
        written = try AVAudioFile(forReading: url)
    } catch {
        throw CLIError("speak: wrote \(url.lastPathComponent) but it cannot be read back: \(error.localizedDescription)")
    }
    guard written.length > 0 else {
        throw CLIError("speak: wrote \(url.lastPathComponent) but it reads back as empty audio")
    }
    succeeded = true
}

// MARK: - Synthesizer conformer (moved from PipelineBackends.swift in PR 4.1)

/// `appleGenerateWav` behind the `Synthesizer` protocol. Nothing to shut down:
/// the system synthesizer is not a process of ours. `public` (and its `init`)
/// since `ClientBackends.live` (NatterClient, since PR 8.1) constructs it by name.
public final class AppleSynthesizer: Synthesizer {
    public init() {}

    public func generate(text: String, voice: String?) async throws -> URL {
        try await appleGenerateWav(text: text, voiceID: voice)
    }

    public func resolvedVoice(_ voice: String?) -> String? {
        appleVoice(for: voice)?.identifier
    }

    public func shutdown() {}
}
