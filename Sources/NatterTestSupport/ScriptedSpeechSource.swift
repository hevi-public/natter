import AVFoundation
import Foundation
import NatterSpeech
import Synchronization

/// A `SpeechSource` a test speaks through: `emit` delivers a recognizer
/// result, `fail` ends the results with an error, `finish` ends them cleanly
/// (the engine reads that as "transcription died"). Counts the buffers it is
/// fed so a test can assert the tap is, or is not, delivering. The plan's
/// `FakeSTT`.
public final class ScriptedSpeechSource: SpeechSource {
    private let stream: AsyncThrowingStream<SpeechResult, any Error>
    private let builder: AsyncThrowingStream<SpeechResult, any Error>.Continuation
    private let fedBuffers = Mutex(0)
    private let started = Mutex(false)

    public init() {
        (stream, builder) = AsyncThrowingStream<SpeechResult, any Error>.makeStream()
    }

    public var analyzerFormat: AVAudioFormat {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    }

    public func preheat() async throws {}

    public func start() async throws {
        started.withLock { $0 = true }
    }

    public var isStarted: Bool { started.withLock { $0 } }

    public func feed(_ buffer: AVAudioPCMBuffer) {
        fedBuffers.withLock { $0 += 1 }
    }

    public var fedBufferCount: Int { fedBuffers.withLock { $0 } }

    public var results: any AsyncSequence<SpeechResult, any Error> { stream }

    /// One recognizer result, as the live transcriber would deliver it
    /// (already trimmed).
    public func emit(_ text: String, isFinal: Bool) {
        builder.yield((text: text, isFinal: isFinal))
    }

    public func fail(_ error: any Error) {
        builder.finish(throwing: error)
    }

    /// Ends the results without an error — the "stream ended unexpectedly" case.
    public func finish() {
        builder.finish()
    }

    public func stop() {
        builder.finish()
    }
}
