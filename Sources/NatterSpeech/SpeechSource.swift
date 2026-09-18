import AVFoundation
import Foundation

/// One recognizer result: the text so far and whether it is final.
public typealias SpeechResult = (text: String, isFinal: Bool)

/// The engine's speech-to-text edge, shaped by what `ChatEngine.startPipeline`
/// does with a `SpeechAnalyzer` + `SpeechTranscriber` pair (plan §3 PR 0.6).
/// A source is built already prepared — model downloaded, analyzer created,
/// format negotiated — by its factory, so the engine's generation re-check
/// runs once after the (long) preparation and the remaining calls are short.
/// The real implementation, `SpeechAnalyzerSource`, lives in this module next
/// to `makeTranscriber` (STT.swift) since PR 4.1 (plan §3 Phase 4).
public protocol SpeechSource: AnyObject, Sendable {
    /// The audio format the recognizer wants to be fed; the mic tap resamples to it.
    var analyzerFormat: AVAudioFormat { get }

    /// Best-effort warm-up (model load, ANE) so the first utterance does not
    /// pay the cold-start penalty. Callers `try?` it.
    func preheat() async throws

    /// Begins consuming what `feed` delivers.
    func start() async throws

    /// One converted mic buffer, from the audio render thread.
    func feed(_ buffer: AVAudioPCMBuffer)

    /// Results until the recognizer stops. Ending without an error mid-session
    /// means transcription is dead; the engine reports both endings.
    var results: any AsyncSequence<SpeechResult, any Error> { get }

    /// Ends the input; the analyzer finishes on its own.
    func stop()
}

/// A source that is never fed and never speaks: the headless recognizer.
/// `results` stays open until `stop()`, exactly like a live analyzer whose
/// mic delivers nothing, so the engine's "stream ended unexpectedly" path
/// is not tripped by the mere absence of a microphone.
public final class NullSpeechSource: SpeechSource {
    private let stream: AsyncThrowingStream<SpeechResult, any Error>
    private let builder: AsyncThrowingStream<SpeechResult, any Error>.Continuation

    public init() {
        (stream, builder) = AsyncThrowingStream<SpeechResult, any Error>.makeStream()
    }

    /// 16 kHz mono float — what `SpeechAnalyzer.bestAvailableAudioFormat`
    /// returns for the on-device English model on current hardware, so a
    /// headless run resembles the live one where it is cheap to.
    public var analyzerFormat: AVAudioFormat {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    }

    public func preheat() async throws {}

    public func start() async throws {}

    public func feed(_ buffer: AVAudioPCMBuffer) {}

    public var results: any AsyncSequence<SpeechResult, any Error> { stream }

    public func stop() {
        builder.finish()
    }
}
