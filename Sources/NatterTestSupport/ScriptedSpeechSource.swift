import AVFoundation
import Foundation
import NatterSpeech
import Synchronization

/// A `SpeechSource` a test speaks through: `emit` delivers a recognizer
/// result, `fail` ends the results with an error, `finish` ends them cleanly
/// (the engine reads that as "transcription died"). Counts the buffers it is
/// fed so a test can assert the tap is, or is not, delivering. The plan's
/// `FakeSTT`.
///
/// `emit` is `async` and returns only once the engine's forwarding pump has
/// turned the result into a `.transcript` event (PR 3.1): a buffered stream
/// made "emit a final, then fire a tick" a race, and a replay golden built on
/// that ordering would be a coin flip. See `UptakeChannel`, and
/// `ChatEngine.drain()` for the other half of the ordering guarantee.
public final class ScriptedSpeechSource: SpeechSource {
    private let channel = UptakeChannel<SpeechResult>()
    private let stream: AsyncThrowingStream<SpeechResult, any Error>
    private let fedBuffers = Mutex(0)
    private let started = Mutex(false)

    public init() {
        let channel = self.channel
        // Pull-based and unbuffered: the pump asks for the next result only
        // after it has forwarded the previous one, which is what lets `emit`
        // know when its result has landed.
        stream = AsyncThrowingStream<SpeechResult, any Error>(unfolding: {
            try await channel.take()
        })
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
    /// (already trimmed). Returns once the engine has taken it off the stream.
    public func emit(_ text: String, isFinal: Bool) async {
        await channel.emit((text: text, isFinal: isFinal))
    }

    public func fail(_ error: any Error) {
        channel.finish(throwing: error)
    }

    /// Ends the results without an error — the "stream ended unexpectedly" case.
    public func finish() {
        channel.finish()
    }

    public func stop() {
        channel.finish()
    }
}
