import Foundation

/// The engine's text-to-speech edge: one sentence in, one audio file out, the
/// caller deletes the file (plan §3 PR 0.6). Shaped by the synthesis stage of
/// `ChatEngine.startPipeline`, which today picks between `TTSWorker.generate`
/// and `appleGenerateWav`. The real conformers (`TTSWorker`, `AppleSynthesizer`)
/// live in this module (TTSWorker.swift, AppleTTS.swift) since PR 4.1 (plan
/// §3 Phase 4).
public protocol Synthesizer: AnyObject, Sendable {
    /// Synthesizes `text` in `voice` (nil = the engine's default) and returns
    /// the rendered file. Errors are swallowed by the pipeline: a sentence
    /// that fails to render is skipped, not fatal.
    func generate(text: String, voice: String?) async throws -> URL

    /// The voice `generate` will speak in when asked for `voice`: that id, or
    /// what nil resolves to on this engine. Recorded with each sentence's
    /// timing (natter#191), because a bare nil does not say which voice was
    /// heard, and on the Apple engine it changes as voices are installed.
    /// Nil only when the synthesizer cannot name one.
    func resolvedVoice(_ voice: String?) -> String?

    /// Releases whatever the synthesizer holds (a subprocess, today). Called
    /// once at teardown; a no-op for engines with nothing to release.
    func shutdown()
}

extension Synthesizer {
    /// For a synthesizer with no voices of its own (the null and scripted
    /// fakes): the request, as it was.
    public func resolvedVoice(_ voice: String?) -> String? { voice }
}

/// A synthesizer for machines without speakers: returns a short silent WAV
/// after a delay proportional to the text's length, so the pipeline's timing
/// (synth overlaps playback of the previous sentence, epoch checks after
/// generation) keeps its shape without a model or a subprocess.
public final class NullSynthesizer: Synthesizer {
    /// Synthetic generation latency per whitespace-separated word.
    public let secondsPerWord: Double
    /// Length of the silent file; short by default so `play` is brief.
    public let silentDuration: Double
    /// 16 kHz mono 16-bit: small, and decodable by `AVAudioFile`.
    public static let sampleRate = 16_000

    public init(secondsPerWord: Double = 0.3, silentDuration: Double = 0.1) {
        self.secondsPerWord = secondsPerWord
        self.silentDuration = silentDuration
    }

    public func generate(text: String, voice: String?) async throws -> URL {
        let words = text.split(whereSeparator: \.isWhitespace).count
        let delay = Double(words) * secondsPerWord
        if delay > 0 {
            try await Task.sleep(for: .seconds(delay))
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("natter-null-\(UUID().uuidString).wav")
        try Self.silentWAV(seconds: silentDuration).write(to: url)
        return url
    }

    public func shutdown() {}

    /// A canonical 44-byte RIFF/WAVE header over `seconds` of PCM zeros.
    /// Hand-built rather than rendered through `AVAudioFile` so the fake
    /// depends on nothing that needs an audio device.
    public static func silentWAV(seconds: Double) -> Data {
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let frames = max(1, Int(seconds * Double(sampleRate)))
        let blockAlign = UInt16(channels * bitsPerSample / 8)
        let dataSize = UInt32(frames) * UInt32(blockAlign)
        let byteRate = UInt32(sampleRate) * UInt32(blockAlign)

        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36) + dataSize)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        append(UInt32(16))                  // fmt chunk size
        append(UInt16(1))                   // PCM
        append(channels)
        append(UInt32(sampleRate))
        append(byteRate)
        append(blockAlign)
        append(bitsPerSample)
        data.append(contentsOf: Array("data".utf8))
        append(dataSize)
        data.append(Data(count: Int(dataSize)))
        return data
    }
}
