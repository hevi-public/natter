import AVFoundation
import Foundation
import NatterAudio
import NatterSpeech
import Testing

/// Pins `convertWavToBuffer` (moved verbatim into AVAudioBackend.swift in
/// PR 0.6, then into NatterAudio in PR 1.4) against the one input the
/// headless pipeline feeds it: a NullSynthesizer WAV, resampled to the
/// 48 kHz mono playback format.
struct ConvertWavToBufferTests {
    @Test("a 0.1 s silent 16 kHz WAV becomes ~4800 frames of 48 kHz mono")
    func resamplesToPlaybackFormat() async throws {
        let url = try await NullSynthesizer(secondsPerWord: 0, silentDuration: 0.1)
            .generate(text: "x", voice: nil)
        defer { try? FileManager.default.removeItem(at: url) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let buffer = try #require(convertWavToBuffer(at: url, format: format))
        #expect(buffer.format.sampleRate == 48_000)
        #expect(buffer.format.channelCount == 1)
        // The rate converter may trim or pad a few frames at the edges.
        let seconds = Double(buffer.frameLength) / buffer.format.sampleRate
        #expect(abs(seconds - 0.1) < 0.005, "got \(seconds) s")
    }

    @Test("a missing file yields nil rather than an empty buffer")
    func missingFileIsNil() {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("natter-missing-\(UUID().uuidString).wav")
        #expect(convertWavToBuffer(at: url, format: format) == nil)
    }
}
