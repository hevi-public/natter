import AVFoundation
import Foundation
import NatterSpeech
import Testing

struct NullSynthesizerOutputTests {
    @Test("generate writes a WAV that AVAudioFile decodes at the declared length")
    func producesDecodableWAV() async throws {
        let synth = NullSynthesizer(secondsPerWord: 0, silentDuration: 0.1)
        let url = try await synth.generate(text: "Hello there.", voice: nil)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try AVAudioFile(forReading: url)
        #expect(file.fileFormat.sampleRate == Double(NullSynthesizer.sampleRate))
        #expect(file.fileFormat.channelCount == 1)
        #expect(file.length == 1_600)
        #expect(Double(file.length) / file.fileFormat.sampleRate == 0.1)
    }

    @Test("the header's sizes agree with the payload")
    func headerIsConsistent() {
        let data = NullSynthesizer.silentWAV(seconds: 0.5)
        let frames = 8_000
        #expect(data.count == 44 + frames * 2)
        func u32(_ offset: Int) -> UInt32 {
            data[offset..<offset + 4].reversed().reduce(0) { ($0 << 8) | UInt32($1) }
        }
        #expect(u32(4) == UInt32(data.count - 8))     // RIFF chunk size
        #expect(u32(40) == UInt32(frames * 2))        // data chunk size
        #expect(String(decoding: data[8..<12], as: UTF8.self) == "WAVE")
    }

    @Test("generation latency is words times secondsPerWord")
    func delaysPerWord() async throws {
        let synth = NullSynthesizer(secondsPerWord: 0.05, silentDuration: 0.01)
        let started = Date()
        let url = try await synth.generate(text: "one two three four", voice: nil)
        try? FileManager.default.removeItem(at: url)
        #expect(Date().timeIntervalSince(started) >= 0.2)
    }
}
