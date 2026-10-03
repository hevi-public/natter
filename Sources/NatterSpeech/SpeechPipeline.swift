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
    /// `onTiming` is the same kind of hook for what each sentence cost
    /// (natter#191), measured on `clock` so a `ManualClock` makes it exact.
    ///
    /// Since natter#204 (2026-09-28) each signal carries the request's
    /// `SpeechID`, and `onSpeechDropped` fires at every place a request used to
    /// vanish silently — a stale epoch at any of the four checks, a synthesis
    /// failure, a conversion failure — so a caller waiting for one particular
    /// line's start or end hears that it is never coming instead of waiting
    /// forever. Every request that reaches a stage ends in exactly one of
    /// `onSpokenEnd` or `onSpeechDropped`. The exception is teardown: requests
    /// still buffered when the caller cancels the two tasks are not reported,
    /// because the caller is the one tearing down. A drop is not a timing
    /// event: a request dropped before synthesis has no `tts.synth`, and one
    /// that fails or is superseded during synthesis reports its `tts.synth`
    /// first, then its drop.
    public static func start(
        synthesizer: any Synthesizer,
        epoch: Epoch,
        clock: any EngineClock,
        playbackFormat: AVAudioFormat,
        convert: @escaping @Sendable (_ wav: URL, _ format: AVAudioFormat) -> AVAudioPCMBuffer?,
        play: @escaping @Sendable (_ buffer: AVAudioPCMBuffer, _ isCurrent: @escaping @Sendable () -> Bool) async -> Void,
        onSpokenStart: @escaping @Sendable (_ id: SpeechID) -> Void,
        onSpokenEnd: @escaping @Sendable (_ id: SpeechID, _ cancelled: Bool, _ type: SpeechType) -> Void,
        onSpeechDropped: @escaping @Sendable (_ id: SpeechID) -> Void,
        onTiming: @escaping @Sendable (SpeechTiming) -> Void
    ) -> (pipeline: SpeechPipeline, tasks: [Task<Void, Never>]) {
        let (sentences, sentenceBuilder) = AsyncStream<SpeechRequest>.makeStream()
        let (wavs, wavBuilder) = AsyncStream<Rendered>.makeStream()
        let stages = Stages(
            synthesizer: synthesizer, epoch: epoch, clock: clock,
            playbackFormat: playbackFormat, convert: convert, play: play,
            onSpokenStart: onSpokenStart, onSpokenEnd: onSpokenEnd,
            onSpeechDropped: onSpeechDropped, onTiming: onTiming)

        let synthTask = Task.detached(priority: .userInitiated) {
            await stages.synthesize(sentences, into: wavBuilder)
        }
        let playbackTask = Task.detached(priority: .userInitiated) {
            await stages.playBack(wavs)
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

    /// A rendered sentence on its way from the first stage to the second.
    /// `id` is the request's own (natter#204), handed back on every signal.
    private struct Rendered: Sendable {
        let wav: URL
        let epoch: Int
        let type: SpeechType
        let sentence: Int
        let id: SpeechID
    }

    /// Everything the two stages close over. Split out of `start` when
    /// natter#191 added timing to both loops, so each stage reads as one
    /// function rather than as a closure inside another.
    private struct Stages: Sendable {
        let synthesizer: any Synthesizer
        let epoch: Epoch
        let clock: any EngineClock
        let playbackFormat: AVAudioFormat
        let convert: @Sendable (URL, AVAudioFormat) -> AVAudioPCMBuffer?
        let play: @Sendable (AVAudioPCMBuffer, @escaping @Sendable () -> Bool) async -> Void
        let onSpokenStart: @Sendable (SpeechID) -> Void
        let onSpokenEnd: @Sendable (SpeechID, Bool, SpeechType) -> Void
        let onSpeechDropped: @Sendable (SpeechID) -> Void
        let onTiming: @Sendable (SpeechTiming) -> Void

        /// Stage one: render each still-current sentence to a wav.
        func synthesize(
            _ sentences: AsyncStream<SpeechRequest>, into wavs: AsyncStream<Rendered>.Continuation
        ) async {
            var sentence = 0
            for await request in sentences {
                guard request.epoch == epoch.current() else {
                    onSpeechDropped(request.id)
                    continue
                }
                sentence += 1
                // Resolved before the clock starts, so it is not counted as
                // generation time.
                let voice = synthesizer.resolvedVoice(request.voice)
                let began = clock.now
                let generated = try? await synthesizer.generate(text: request.text, voice: request.voice)
                let seconds = clock.now.timeIntervalSince(began)
                let current = request.epoch == epoch.current()
                // Reported before the wav is handed on, so a sentence's
                // `tts.synth` lands in the trace ahead of its `play start`.
                onTiming(.synthesized(SpeechTiming.Synthesis(
                    request: request, voice: voice, sentence: sentence, seconds: seconds,
                    outcome: generated == nil ? .failed : current ? .rendered : .superseded)))
                guard let wav = generated else {
                    onSpeechDropped(request.id)
                    continue
                }
                if current {
                    wavs.yield(Rendered(
                        wav: wav, epoch: request.epoch, type: request.type, sentence: sentence,
                        id: request.id))
                } else {
                    try? FileManager.default.removeItem(at: wav)
                    onSpeechDropped(request.id)
                }
            }
            wavs.finish()
        }

        /// Stage two: play each wav whose epoch still holds.
        func playBack(_ wavs: AsyncStream<Rendered>) async {
            for await rendered in wavs {
                defer { try? FileManager.default.removeItem(at: rendered.wav) }
                let wavEpoch = rendered.epoch
                guard wavEpoch == epoch.current() else {
                    onSpeechDropped(rendered.id)
                    continue
                }
                guard let buffer = convert(rendered.wav, playbackFormat) else {
                    onSpeechDropped(rendered.id)
                    continue
                }
                // INV-EPOCH-double-check: see docs/invariants/INV-EPOCH-double-check.md
                // Re-check after the conversion (file read + resample took
                // real time): a barge-in landing in that window has already
                // stopped the player, and play() here would audibly restart
                // the very sentence the user just cancelled (audited race).
                guard wavEpoch == epoch.current() else {
                    onSpeechDropped(rendered.id)
                    continue
                }
                onSpokenStart(rendered.id)
                let began = clock.now
                // Schedules, plays, and waits out the buffer's duration in
                // 100 ms steps while the epoch holds (AVAudioBackend.play).
                await play(buffer) { wavEpoch == epoch.current() }
                let playedSeconds = clock.now.timeIntervalSince(began)
                // cancelled = the epoch bumped mid-sentence; the user did NOT
                // hear this sentence to completion and it must not count as a
                // heard reply (that wrongly disabled continuations, audited).
                let cancelled = wavEpoch != epoch.current()
                onTiming(.played(SpeechTiming.Playback(
                    sentence: rendered.sentence, type: rendered.type,
                    audioSeconds: Double(buffer.frameLength) / buffer.format.sampleRate,
                    playedSeconds: playedSeconds, cancelled: cancelled)))
                onSpokenEnd(rendered.id, cancelled, rendered.type)
            }
        }
    }
}
