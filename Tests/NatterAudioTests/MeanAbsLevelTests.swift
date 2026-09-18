import Testing

@testable import NatterAudio

/// Pins `AVAudioBackend.meanAbsLevel`, extracted out of the mic tap closure
/// in PR 1.4 (it was an inline stride-16 mean-|sample| loop): same stride,
/// same `abs`, same "mean over the samples actually visited" behaviour.
struct MeanAbsLevelTests {
    @Test("silence reads as zero level")
    func silenceIsZero() {
        let samples = [Float](repeating: 0, count: 64)
        let level = samples.withUnsafeBufferPointer {
            AVAudioBackend.meanAbsLevel($0.baseAddress!, count: $0.count, stride: 16)
        }
        #expect(level == 0)
    }

    @Test("a constant signal reads back its own magnitude regardless of sign")
    func constantSignalReadsItsMagnitude() {
        let samples = [Float](repeating: -0.5, count: 64)
        let level = samples.withUnsafeBufferPointer {
            AVAudioBackend.meanAbsLevel($0.baseAddress!, count: $0.count, stride: 16)
        }
        #expect(level == 0.5)
    }

    @Test("only every stride-th sample is visited")
    func onlyStridedSamplesCount() {
        // Non-zero everywhere EXCEPT the stride-16 offsets (0, 16, 32, 48),
        // which are left at zero: a loop that visited every sample would
        // read back a large mean; one that visits only the strided offsets
        // reads back exactly zero.
        var samples = [Float](repeating: 9, count: 64)
        for i in stride(from: 0, to: 64, by: 16) { samples[i] = 0 }
        let level = samples.withUnsafeBufferPointer {
            AVAudioBackend.meanAbsLevel($0.baseAddress!, count: $0.count, stride: 16)
        }
        #expect(level == 0)
    }

    @Test("an empty buffer does not divide by zero")
    func emptyBufferIsZero() {
        // `baseAddress` is nil for an empty array; feed a dummy non-null
        // pointer since `count` is what actually bounds the loop.
        var dummy: Float = 0
        let level = withUnsafePointer(to: &dummy) {
            AVAudioBackend.meanAbsLevel($0, count: 0, stride: 16)
        }
        #expect(level == 0)
    }
}
