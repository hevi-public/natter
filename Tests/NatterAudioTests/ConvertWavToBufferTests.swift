import AVFoundation
import Foundation
import NatterAudio
import Testing

/// Pins `convertWavToBuffer` (moved into NatterAudio in PR 1.4) against a
/// freshly generated WAV, independent of the NatterCharacterizationTests
/// fixture (which pins it against the exact NullSynthesizer output the
/// headless pipeline feeds it — see `ConvertWavTests.swift`).
struct ConvertWavToBufferTests {
    /// A canonical 44-byte RIFF/WAVE header over `seconds` of 16 kHz mono
    /// 16-bit PCM silence — hand-built so the test needs no audio device and
    /// no dependency on NatterSpeech's NullSynthesizer.
    private static func silentWAV(seconds: Double, sampleRate: Int = 16_000) -> Data {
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
        append(UInt32(16))
        append(UInt16(1))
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

    @Test("a generated 1 s 16 kHz WAV resamples to ~48000 frames at the playback format")
    func resamplesOneSecondWavToPlaybackFormat() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("natter-convert-\(UUID().uuidString).wav")
        try Self.silentWAV(seconds: 1.0).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let buffer = try #require(convertWavToBuffer(at: url, format: format))
        #expect(buffer.format.sampleRate == 48_000)
        #expect(buffer.format.channelCount == 1)
        // The rate converter may trim or pad a few frames at the edges.
        #expect(abs(Int(buffer.frameLength) - 48_000) < 200, "got \(buffer.frameLength) frames")
    }

    @Test("a missing file yields nil rather than an empty buffer")
    func missingFileIsNil() {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("natter-missing-\(UUID().uuidString).wav")
        #expect(convertWavToBuffer(at: url, format: format) == nil)
    }
}
