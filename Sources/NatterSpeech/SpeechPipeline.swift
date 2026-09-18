import AVFoundation
import Foundation
import NatterProtocol
import NatterSupport

/// The two-stage TTS pipeline: sentences → (generate wav) → wavs → (play).
/// Two stages so the next sentence is synthesized while the current one
/// plays. Moved from `ChatEngine.startPipeline` in PR 4.2 (plan §3 Phase 4),
/// verbatim apart from parameterising what used to reach `self` directly:
/// the synthesizer, the audio backend's play entry point, the epoch, and the
/// `.spokenStart`/`.spokenEnd(cancelled:type:)` emission. This module has no
/// `AudioBackend` — NatterAudio is a sibling client leaf, not a dependency
/// (architecture/modules.json) — so playback and wav→buffer conversion are
/// caller-supplied closures rather than imports.
///
/// `ChatEngine.speak()` keeps its `turnSentenceCount` accounting and the
/// `SpeechRequest` construction (voice resolution,
/// `SentenceChunker.cleanForSpeech`); it only hands the request to
/// `enqueue(_:)`. What `.spokenStart`/`.spokenEnd` DO once received —
/// cutting the working cue, the mic-gate mute tail, `turnAudioFinishedCount`,
/// the echo cooldown — is conversation state, not pipeline mechanics, and
/// stays in `ChatEngine.handle(_:)`.
public final class SpeechPipeline: Sendable {
    private let sentenceBuilder: AsyncStream<SpeechRequest>.Continuation

    private init(sentenceBuilder: AsyncStream<SpeechRequest>.Continuation) {
        self.sentenceBuilder = sentenceBuilder
    }

    /// Builds the pipeline and starts its two stages, returning both the
    /// pipeline (for `enqueue`/`finish`) and the two detached tasks so the
    /// caller can fold them into its own task-cancellation sweep — the same
    /// blanket `for task in tasks { task.cancel() }` `ChatEngine.stopInternal`
    /// always used to tear down every pipeline pump together, unchanged.
    ///
    /// `play` is the audio backend's play entry point
    /// (`AudioBackend.play(_:whileCurrent:)`); `convert` is
    /// `NatterAudio.convertWavToBuffer`. `onSpokenStart`/`onSpokenEnd` are
    /// what used to be `eventBuilder.yield(.spokenStart)`/
    /// `.spokenEnd(cancelled:type:)` — the caller still owns that event.
    public static func start(
        synthesizer: any Synthesizer,
        epoch: Epoch,
        playbackFormat: AVAudioFormat,
        convert: @escaping @Sendable (_ wav: URL, _ format: AVAudioFormat) -> AVAudioPCMBuffer?,
        play: @escaping @Sendable (_ buffer: AVAudioPCMBuffer, _ isCurrent: @escaping @Sendable () -> Bool) async -> Void,
        onSpokenStart: @escaping @Sendable () -> Void,
        onSpokenEnd: @escaping @Sendable (_ cancelled: Bool, _ type: SpeechType) -> Void
    ) -> (pipeline: SpeechPipeline, tasks: [Task<Void, Never>]) {
        let (sentences, sentenceBuilder) = AsyncStream<SpeechRequest>.makeStream()
        let (wavs, wavBuilder) = AsyncStream<(URL, Int, SpeechType)>.makeStream()

        let synthTask = Task.detached(priority: .userInitiated) {
            for await request in sentences {
                guard request.epoch == epoch.current() else { continue }
                let generated = try? await synthesizer.generate(text: request.text, voice: request.voice)
                guard let wav = generated else { continue }
                if request.epoch == epoch.current() {
                    wavBuilder.yield((wav, request.epoch, request.type))
                } else {
                    try? FileManager.default.removeItem(at: wav)
                }
            }
            wavBuilder.finish()
        }

        let playbackTask = Task.detached(priority: .userInitiated) {
            for await (wav, wavEpoch, type) in wavs {
                defer { try? FileManager.default.removeItem(at: wav) }
                guard wavEpoch == epoch.current() else { continue }
                guard let buffer = convert(wav, playbackFormat) else { continue }
                // INV-EPOCH-double-check: see docs/invariants/INV-EPOCH-double-check.md
                // Re-check after the conversion (file read + resample took
                // real time): a barge-in landing in that window has already
                // stopped the player, and play() here would audibly restart
                // the very sentence the user just cancelled (audited race).
                guard wavEpoch == epoch.current() else { continue }
                onSpokenStart()
                // Schedules, plays, and waits out the buffer's duration in
                // 100 ms steps while the epoch holds (AVAudioBackend.play).
                await play(buffer) { wavEpoch == epoch.current() }
                // cancelled = the epoch bumped mid-sentence; the user did NOT
                // hear this sentence to completion and it must not count as a
                // heard reply (that wrongly disabled continuations, audited).
                onSpokenEnd(wavEpoch != epoch.current(), type)
            }
        }

        return (SpeechPipeline(sentenceBuilder: sentenceBuilder), [synthTask, playbackTask])
    }

    /// Queues one utterance for synthesis.
    public func enqueue(_ request: SpeechRequest) {
        sentenceBuilder.yield(request)
    }

    /// Signals no more sentences are coming — matches `sentenceBuilder?.finish()`
    /// at the same call site in `stopInternal()`. The two stage tasks
    /// themselves are torn down by the caller's own task-cancellation sweep,
    /// not by this.
    public func finish() {
        sentenceBuilder.finish()
    }
}
