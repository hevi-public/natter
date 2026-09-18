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
    ///
    /// How many sentences may be lost in a row before this pipeline stops
    /// replaying them for the rest of the session.
    ///
    /// A guess about a hypothesis, not a tuned value: one route change cannot
    /// plausibly eat three consecutive sentences, so three in a row is more
    /// likely to mean the DETECTOR is wrong than that the audio is.
    public static let consecutiveDropsBeforeReplayDisabled = 3

    /// `onPlaybackDropped` and `awaitPlaybackReady` are natter#49's: a buffer
    /// the audio graph purged mid-reply (`PlaybackOutcome.dropped`) is replayed
    /// once rather than reported as spoken, and both the report and the
    /// readiness answer arrive as caller-supplied closures because this module
    /// may not import `NatterAudio` (README, `architecture/modules.json`) and
    /// therefore cannot ask an engine anything itself. Both default to the
    /// conservative answer — report nowhere, never ready — so a caller that has
    /// no liveness signal behaves exactly as it did before.
    public static func start(
        synthesizer: any Synthesizer,
        epoch: Epoch,
        playbackFormat: AVAudioFormat,
        convert: @escaping @Sendable (_ wav: URL, _ format: AVAudioFormat) -> AVAudioPCMBuffer?,
        play: @escaping @Sendable (_ buffer: AVAudioPCMBuffer, _ isCurrent: @escaping @Sendable () -> Bool) async -> PlaybackOutcome,
        onSpokenStart: @escaping @Sendable () -> Void,
        onSpokenEnd: @escaping @Sendable (_ cancelled: Bool, _ type: SpeechType) -> Void,
        onPlaybackDropped: @escaping @Sendable (_ wasReplay: Bool) -> Void = { _ in },
        awaitPlaybackReady: @escaping @Sendable () async -> Bool = { false },
        onReplayDisabled: @escaping @Sendable (_ afterDrops: Int) -> Void = { _ in }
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
            // The replay circuit breaker. Both live here, local to the one task
            // that consumes `wavs` sequentially, so they need no
            // synchronization and the whole stage stays deterministic.
            var consecutiveDrops = 0
            var replayDisabled = false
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
                var outcome = await play(buffer) { wavEpoch == epoch.current() }
                if outcome == .dropped {
                    // natter#49: the buffer was purged — by an
                    // `AVAudioEngineConfigurationChange`, on the owner's repro
                    // by AirPods connecting mid-reply — and NOBODY asked for
                    // this sentence to stop. Until this commit `play` returned
                    // after sleeping the duration out and the sentence was
                    // reported spoken, so the rest of the reply was silent and
                    // the transcript said it had been heard.
                    //
                    // `.interrupted` deliberately does not come down this path.
                    // A replay there would audibly restart the very sentence
                    // the user just cancelled — the audited race
                    // `INV-EPOCH-double-check` exists for.
                    outcome = await handleDrop(
                        buffer, wavEpoch: wavEpoch, epoch: epoch,
                        play: play, onPlaybackDropped: onPlaybackDropped,
                        awaitPlaybackReady: awaitPlaybackReady,
                        replayDisabled: replayDisabled)
                }
                switch outcome {
                case .dropped:
                    consecutiveDrops += 1
                    if !replayDisabled,
                       consecutiveDrops >= Self.consecutiveDropsBeforeReplayDisabled {
                        // The breaker. If `.dataPlayedBack` never arrives on
                        // this machine — the one thing about the drop detector
                        // that no headless test can establish
                        // (`RenderCountersLivenessTests.aRealBufferPlaysThrough`)
                        // — then EVERY sentence reads as dropped and every
                        // sentence is spoken twice, which is worse than the bug
                        // this replaces. Past this many losses in a row the
                        // suspicion is the detector, not the audio, and a
                        // detector that has lost confidence must not keep
                        // acting on its own readings. So the replay stops for
                        // the rest of the session and playback falls back to
                        // exactly what it did before natter#49: report the
                        // sentence honestly, replay nothing. Announced once, and
                        // never silently — a breaker that disables itself
                        // quietly is the same class of bug as a restart that
                        // reports success on a dead graph (ADR 0014).
                        replayDisabled = true
                        onReplayDisabled(consecutiveDrops)
                    }
                case .playedThrough:
                    // The detector was right at least once: whatever was wrong
                    // is over, and the budget is whole again.
                    consecutiveDrops = 0
                case .interrupted:
                    // A barge-in is neither evidence against the detector nor
                    // an all-clear for it. The count is left exactly as it was.
                    break
                }
                // cancelled = the epoch bumped mid-sentence, OR the sentence
                // was dropped and the one replay did not rescue it. Either way
                // the user did NOT hear this sentence to completion and it must
                // not count as a heard reply (crediting it wrongly disabled
                // continuations, audited) — and since natter#49 it must not be
                // fed to the agent as something it said out loud either.
                onSpokenEnd(outcome == .dropped || wavEpoch != epoch.current(), type)
            }
        }

        return (SpeechPipeline(sentenceBuilder: sentenceBuilder), [synthTask, playbackTask])
    }

    /// What to do about a sentence the audio graph dropped: report it, and —
    /// unless the circuit breaker has opened — replay it once
    /// (natter#49, 2026-09-18).
    ///
    /// The whole buffer is replayed rather than resumed from where the purge
    /// landed: the buffer is still in hand, a sentence is the unit this stage
    /// already works in, and re-speaking a sentence the user heard the first
    /// half of is a smaller lie than dropping it. Resuming mid-buffer needs the
    /// frame position the purge destroyed, and belongs with natter#17's "tell
    /// the agent what was actually heard", not here.
    ///
    /// Three guards, in this order:
    /// 1. the epoch must still hold — a barge-in that lands while the graph is
    ///    being rebuilt wins, and the sentence is simply gone;
    /// 2. `awaitPlaybackReady()` must say the graph is alive again — replaying
    ///    into a dead graph would just drop a second time and cost the user
    ///    another sentence's worth of silence;
    /// 3. the epoch is re-checked after that wait, which is real time, for
    ///    exactly the reason the conversion is followed by a re-check
    ///    (`INV-EPOCH-double-check`).
    ///
    /// `replayDisabled` short-circuits all of that once the breaker has
    /// tripped. The drop is still REPORTED — the trace has to stay truthful
    /// about what the user did and did not hear, and the recovery policy is
    /// still entitled to the evidence — only the replay stops.
    ///
    /// Returns what the sentence is finally worth: `.playedThrough` if the
    /// replay was heard, `.interrupted` if a barge-in overtook it, `.dropped`
    /// if it is lost.
    private static func handleDrop(
        _ buffer: AVAudioPCMBuffer,
        wavEpoch: Int,
        epoch: Epoch,
        play: @escaping @Sendable (_ buffer: AVAudioPCMBuffer, _ isCurrent: @escaping @Sendable () -> Bool) async -> PlaybackOutcome,
        onPlaybackDropped: @escaping @Sendable (_ wasReplay: Bool) -> Void,
        awaitPlaybackReady: @escaping @Sendable () async -> Bool,
        replayDisabled: Bool
    ) async -> PlaybackOutcome {
        // The epoch check comes FIRST, ahead of even reporting the drop. A
        // barge-in stops the player, which purges the scheduled buffer, which
        // looks exactly like the route-change purge from inside `play` — and
        // calling that a drop would feed the recovery policy false evidence
        // about a graph that is perfectly healthy.
        guard wavEpoch == epoch.current() else { return .interrupted }
        // Reported before the wait, not after: the recovery policy's verdict is
        // the thing this evidence has to contradict, and it is being decided on
        // its own tick while we wait here.
        onPlaybackDropped(false)
        guard !replayDisabled else { return .dropped }
        guard await awaitPlaybackReady() else { return .dropped }
        guard wavEpoch == epoch.current() else { return .interrupted }
        let outcome = await play(buffer) { wavEpoch == epoch.current() }
        if outcome == .dropped { onPlaybackDropped(true) }
        return outcome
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
