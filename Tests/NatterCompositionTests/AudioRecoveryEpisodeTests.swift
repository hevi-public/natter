import Foundation
import NatterAgent
import NatterAudio
import NatterCues
import NatterProtocol
import NatterSpeech
import NatterSupport
import NatterTestSupport
import NatterTrace
import Testing
@testable import NatterComposition

/// A whole `VoiceSession` through one audio-recovery episode, over
/// `ScriptedAudioBackend` + `ManualClock` + `ManualTickSource` — the wiring
/// half of natter#49, where `NatterAudioTests/AudioRecoveryPolicyTests` is the
/// policy half.
///
/// The property under test is ADR 0014's: a restart that returns without
/// throwing is NOT recovery. Until #49 the `.session(.recovered)` cue and the
/// calibration reset fired on every un-thrown restart, which on the reported
/// hardware meant they fired on every dead transition. Here the graph only
/// comes back when `pulseRender()` moves both counters, and everything that
/// claims recovery is asserted against that.
///
/// No wall-clock waiting anywhere: the episode is driven by ticks the test
/// fires by hand, which is the reason ADR 0014 put it on the tick rather than
/// on `Task.sleep`.
struct AudioRecoveryEpisodeTests {
    // MARK: the rig

    private struct Rig {
        let clock: ManualClock
        let ticks: ManualTickSource
        let sink: InMemorySink
        let cues: RecordingCuePlayer
        let backend: ScriptedAudioBackend
        let engine: VoiceSession

        /// Every recorded event's discriminator, in order.
        var kinds: [String] { sink.events.map(\.kind.name) }

        /// The prose lines still carried as `.raw`.
        var rawLines: [String] {
            sink.events.compactMap { if case .raw(let line) = $0.kind { line } else { nil } }
        }

        func count(_ name: String) -> Int { kinds.filter { $0 == name }.count }

        /// The `replay` flag of every recorded drop, in order.
        var dropReplayFlags: [Bool] {
            sink.events.compactMap {
                if case .audioPlaybackDropped(let replay) = $0.kind { replay } else { nil }
            }
        }

        /// What every recorded rung-threw event said AVFoundation said.
        var attemptFailureTexts: [String] {
            sink.events.compactMap {
                if case .audioRecoveryAttemptFailed(_, _, let error) = $0.kind { error } else { nil }
            }
        }

        /// Moves the clock and delivers one tick, then waits for it to be
        /// handled. `drain()` is what makes "advance, then assert" honest.
        func tick(after seconds: TimeInterval) async {
            clock.advance(by: seconds)
            ticks.fire(at: clock.now)
            await engine.drain()
        }
    }

    /// `reply` is what the scripted harness says back when the test sends
    /// text, one `.delta` per element so the sentence count is the script's
    /// and not `SentenceChunker`'s to decide. Empty is the parked harness the
    /// recovery tests use, which never speaks at all.
    private func makeRig(reply: [String] = []) -> Rig {
        let clock = ManualClock()
        let backend = ScriptedAudioBackend()
        let backends = PipelineBackends(
            microphoneAuthorization: {},
            provisionsLocalVoices: false,
            speechSource: { _ in NullSpeechSource() },
            audio: { backend },
            harness: { _ in
                ScriptedHarness { _, _ in
                    guard !reply.isEmpty else { return [] }
                    return reply.map { .delta($0) }
                        + [.blockDone, .turnDone(isError: false, message: nil)]
                }
            },
            synthesizer: { _ in NullSynthesizer(secondsPerWord: 0, silentDuration: 0.05) }
        )
        var config = ChatConfig()
        // Left ON, unlike the other composition tests: whether the "recovered"
        // cue sounds is half of what this suite is about, and
        // `RecordingCuePlayer` makes no sound.
        config.auditoryCues = true
        let cues = RecordingCuePlayer(now: { clock.now })
        let sink = InMemorySink()
        let ticks = ManualTickSource()
        return Rig(
            clock: clock, ticks: ticks, sink: sink, cues: cues, backend: backend,
            engine: VoiceSession(
                config: config, clock: clock, tickSource: ticks,
                backends: backends, traceSinks: [sink], cues: cues))
    }

    private func playedRecoveredCue(_ rig: Rig) -> Bool {
        rig.cues.played.contains { $0.cue == .session(.recovered) }
    }

    /// Polls until `predicate` holds or `seconds` pass. The TTS pipeline's two
    /// stages are real detached tasks, so a test that drives a sentence through
    /// them cannot avoid wall time; the bound is generous.
    private func waitUntil(_ seconds: Double, _ predicate: () -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !predicate(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: the episode

    @Test("a route change settles, is attempted once, and counts as recovered only when both render counters move")
    func restartVerifiedByTheCounters() async throws {
        let rig = makeRig()
        await rig.engine.start()
        #expect(await rig.engine.status == .listening)

        rig.backend.fireConfigurationChange()
        await rig.engine.drain()
        #expect(rig.kinds.contains("audio.configChanged"))
        // Settling first is the anti-storm property: noting the change attempts
        // nothing at all.
        #expect(rig.backend.restartCalls == 0)

        await rig.tick(after: 0.25)              // still inside the 0.5 s settle
        #expect(rig.backend.restartCalls == 0)

        await rig.tick(after: 0.3)               // 0.55 s since the change
        #expect(rig.backend.restartCalls == 1)
        #expect(rig.count("audio.recoveryAttempt") == 1)
        // The restart returned a sample rate and did not throw — and that is
        // still not recovery. Nothing has been claimed yet.
        #expect(!rig.kinds.contains("audio.recovered"))
        #expect(!playedRecoveredCue(rig))

        rig.backend.pulseRender()
        await rig.tick(after: 0.25)
        #expect(rig.kinds.contains("audio.recovered"))
        #expect(rig.backend.restartCalls == 1)
        #expect(rig.backend.rebuildCalls == 0)
        #expect(playedRecoveredCue(rig))
        #expect(rig.rawLines.contains("calibration reset (input device changed)"))
        #expect(await rig.engine.status == .listening)

        _ = await rig.engine.stop()
    }

    @Test("a restart that returns normally and passes no audio escalates to a rebuild, which recovers")
    func silentRestartEscalatesToRebuild() async throws {
        let rig = makeRig()
        rig.backend.restartOutcome = .silent     // natter#49 itself
        await rig.engine.start()

        rig.backend.fireConfigurationChange()
        await rig.engine.drain()
        await rig.tick(after: 0.55)
        #expect(rig.backend.restartCalls == 1)

        // The verify window passes with the counters frozen — a pulse on a dead
        // graph moves nothing, which is the whole point of the signal.
        rig.backend.pulseRender()
        #expect(rig.backend.inputRenderCount == 0)
        await rig.tick(after: 1.6)
        #expect(rig.backend.rebuildCalls == 1)
        #expect(rig.count("audio.recoveryAttempt") == 2)
        #expect(!rig.kinds.contains("audio.recovered"))

        rig.backend.pulseRender()
        await rig.tick(after: 0.25)
        #expect(rig.kinds.contains("audio.recovered"))
        #expect(rig.backend.restartCalls == 1)
        #expect(rig.backend.rebuildCalls == 1)
        #expect(playedRecoveredCue(rig))
        #expect(await rig.engine.status == .listening)

        _ = await rig.engine.stop()
    }

    @Test("a rung that throws escalates in the same tick and records what AVFoundation said")
    func thrownRungRecordsItsError() async throws {
        let rig = makeRig()
        // The other half of ADR 0014's "the design must handle both": the owner
        // could not recall whether the capsule went red, so a thrown restart and
        // a silent one are both first rungs, and the thrown one is the only
        // occasion the system says WHY.
        rig.backend.restartOutcome = .throwsError("AirPods went away mid-restart")
        await rig.engine.start()

        rig.backend.fireConfigurationChange()
        await rig.engine.drain()
        await rig.tick(after: 0.55)

        #expect(rig.attemptFailureTexts == ["AirPods went away mid-restart"])
        // No verification window is spent on a rung that never ran: the rebuild
        // happens inside the same tick.
        #expect(rig.backend.restartCalls == 1)
        #expect(rig.backend.rebuildCalls == 1)
        #expect(rig.count("audio.recoveryAttempt") == 2)

        rig.backend.pulseRender()
        await rig.tick(after: 0.25)
        #expect(rig.kinds.contains("audio.recovered"))
        #expect(await rig.engine.status == .listening)

        _ = await rig.engine.stop()
    }

    @Test("three silent rungs fail the session once, with a transcript row telling the user what to do")
    func exhaustedLadderFailsTheSession() async throws {
        let rig = makeRig()
        rig.backend.restartOutcome = .silent
        rig.backend.rebuildOutcome = .silent
        await rig.engine.start()

        rig.backend.fireConfigurationChange()
        await rig.engine.drain()
        await rig.tick(after: 0.55)              // rung 1: restart
        await rig.tick(after: 1.6)               // rung 2: rebuild
        await rig.tick(after: 1.6)               // rung 3: rebuild
        #expect(rig.backend.restartCalls == 1)
        #expect(rig.backend.rebuildCalls == 2)
        #expect(!rig.kinds.contains("audio.recoveryFailed"))

        await rig.tick(after: 1.6)               // the ladder is out
        #expect(rig.count("audio.recoveryFailed") == 1)
        #expect(rig.count("audio.recoveryAttempt") == 3)
        #expect(!playedRecoveredCue(rig))
        if case .failed(let failure) = await rig.engine.status {
            #expect(failure.kind == .audio)
        } else {
            Issue.record("status is \(await rig.engine.status), expected .failed")
        }

        let notices = rig.engine.latestSnapshot.get()?.transcript.filter { $0.role == .notice } ?? []
        #expect(notices.count == 1)
        #expect(notices.first?.text.contains("Stop the session") == true)

        // The episode is over: further ticks do not start a fresh ladder.
        await rig.tick(after: 5)
        #expect(rig.count("audio.recoveryFailed") == 1)
        #expect(rig.backend.rebuildCalls == 2)
    }

    @Test("stopping the session during verification spends no further rung")
    func stopDuringVerificationEndsTheEpisode() async throws {
        let rig = makeRig()
        rig.backend.restartOutcome = .silent
        await rig.engine.start()

        rig.backend.fireConfigurationChange()
        await rig.engine.drain()
        await rig.tick(after: 0.55)
        #expect(rig.backend.restartCalls == 1)
        #expect(rig.backend.rebuildCalls == 0)

        _ = await rig.engine.stop()

        // Past the verify deadline, and past the whole ladder: a torn-down graph
        // is not something to keep rebuilding.
        await rig.tick(after: 2)
        await rig.tick(after: 2)
        #expect(rig.backend.rebuildCalls == 0)
        #expect(rig.backend.restartCalls == 1)
        #expect(!rig.kinds.contains("audio.recovered"))
    }

    // MARK: the sentence that went silent (natter#49's real repro, 2026-09-18)

    @Test("a sentence the graph dropped opens a recovery episode of its own, and is replayed rather than counted as heard")
    func droppedSentenceOpensAnEpisodeAndIsReplayed() async throws {
        // The owner's repro, 2026-09-18: AirPods connect while the assistant is
        // mid-reply, the rest of the reply is silent, and the NEXT message
        // plays fine. Nothing here fires a configuration change — the point is
        // that the render counters keep moving throughout (the graph is alive
        // again by the time anyone looks) and the only evidence that the user
        // heard nothing is the playback itself.
        let rig = makeRig(reply: ["Hello there."])
        // The graph renders all the way through, which before this commit was
        // the whole of the recovery verdict.
        let pulser = Task.detached {
            while !Task.isCancelled {
                rig.backend.pulseRender()
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        defer { pulser.cancel() }

        await rig.engine.start()
        #expect(await rig.engine.status == .listening)

        rig.backend.dropNextPlayback()
        rig.engine.sendText("hi")

        await waitUntil(5) { rig.kinds.contains("audio.playbackDropped") }
        #expect(rig.count("audio.playbackDropped") == 1)
        #expect(!rig.kinds.contains("audio.configChanged"),
                "no notification was posted — the drop is the only thing that noticed")

        // The replay: the same buffer, a second `play`, released by the script.
        await waitUntil(5) { rig.backend.isPlaying }
        rig.backend.finishPlayback()
        await waitUntil(5) { rig.rawLines.contains { $0.hasPrefix("play end") } }
        #expect(rig.backend.playCount == 2, "one replay, and only one")
        #expect(rig.backend.releases == [.dropped, .finished])
        #expect(rig.rawLines.contains("play end reply"),
                "the replay was heard, so the sentence is credited — without it the line reads (cancelled)")

        // And the drop opened an episode: it settles like any other, and the
        // cheap rung is attempted on the tick after the settle window.
        #expect(rig.backend.restartCalls == 0, "settling first, even for a drop")
        await rig.tick(after: AudioRecoveryPolicy.settleSeconds + 0.05)
        #expect(rig.backend.restartCalls == 1)
        #expect(rig.count("audio.recoveryAttempt") == 1)

        _ = await rig.engine.stop()
    }

    // MARK: the trust gate behind the replay breaker (commit 4, 2026-09-18)

    /// Drives one session to the point where the playback stage's replay
    /// circuit breaker has opened: three sentences lost in a row, each of them
    /// dropping on its first play AND on its replay. Returns once
    /// `audio.replayDisabled` has been recorded.
    private func tripTheBreaker(_ rig: Rig) async {
        // Two scripted drops per sentence — the play and the replay — for each
        // of the three sentences the reply is chunked into by the script.
        rig.backend.dropNextPlayback(count: 6)
        rig.engine.sendText("hi")
        await waitUntil(5) { rig.kinds.contains("audio.replayDisabled") }
    }

    @Test("once the replay breaker has opened, a further drop is still written down but no longer drives recovery")
    func aDistrustedDropIsRecordedButSpendsNoRung() async {
        let rig = makeRig(reply: ["One. ", "Two. ", "Three. "])
        let pulser = Task.detached {
            while !Task.isCancelled {
                rig.backend.pulseRender()
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        defer { pulser.cancel() }

        await rig.engine.start()
        await tripTheBreaker(rig)

        #expect(rig.count("audio.replayDisabled") == 1)
        #expect(rig.count("audio.playbackDropped") == 6, "three sentences, each dropped twice")
        #expect(rig.dropReplayFlags == [false, true, false, true, false, true])
        #expect(rig.backend.playCount == 6, "the first three sentences were each still replayed once")

        // Those six drops WERE trusted, so they opened an episode. Let it run
        // its course — the counters are moving, so the cheap rung verifies —
        // and then cool all the way back to idle, so what follows is measured
        // against a policy with nothing in flight.
        await rig.tick(after: AudioRecoveryPolicy.settleSeconds + 0.05)
        #expect(rig.backend.restartCalls == 1)
        // The verify baseline was taken on that tick, and the pulser runs in
        // real time while the policy runs on the `ManualClock` — so give it
        // actual wall time to move both counters past it before the tick that
        // reads the verdict.
        let baseline = rig.backend.outputRenderCount
        await waitUntil(2) { rig.backend.outputRenderCount > baseline + 1 }
        await rig.tick(after: 0.1)
        #expect(rig.kinds.contains("audio.recovered"))
        await rig.tick(after: AudioRecoveryPolicy.coolingSeconds + 0.1)

        let attemptsBefore = rig.count("audio.recoveryAttempt")
        let restartsBefore = rig.backend.restartCalls
        let dropsBefore = rig.count("audio.playbackDropped")

        // A fourth sentence drops, after the breaker. It is reported — the
        // trace has to stay truthful about what the user did not hear — and it
        // is NOT replayed and NOT handed to the policy.
        rig.backend.dropNextPlayback(count: 1)
        rig.engine.sendText("again")
        await waitUntil(5) { rig.count("audio.playbackDropped") > dropsBefore }
        #expect(rig.count("audio.playbackDropped") == dropsBefore + 1)
        #expect(rig.dropReplayFlags.last == false, "not replayed, so no second drop for this sentence")

        // The whole point: no episode opened, so no rung is spent, so no
        // ladder runs to `.failed` and no red capsule lands in front of a user
        // whose audio is fine.
        await rig.tick(after: AudioRecoveryPolicy.settleSeconds + 0.05)
        #expect(rig.count("audio.recoveryAttempt") == attemptsBefore)
        #expect(rig.backend.restartCalls == restartsBefore)
        #expect(!rig.kinds.contains("audio.recoveryFailed"))
        #expect(rig.count("audio.replayDisabled") == 1, "still announced exactly once")

        _ = await rig.engine.stop()
    }

    @Test("a new session trusts the drop signal again — the breaker's distrust does not outlive the graph it was about")
    func restartRestoresTrustInTheDropSignal() async {
        let rig = makeRig(reply: ["One. ", "Two. ", "Three. "])
        let pulser = Task.detached {
            while !Task.isCancelled {
                rig.backend.pulseRender()
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        defer { pulser.cancel() }

        await rig.engine.start()
        await tripTheBreaker(rig)
        _ = await rig.engine.stop()

        // `VoiceClient.reset()` puts back both a fresh `AudioRecoveryPolicy`
        // and `dropSignalTrusted`, and `start()` builds a fresh
        // `SpeechPipeline` whose breaker count is zero again. A new session
        // gets a new graph, and whatever was wrong with the last one says
        // nothing about this one.
        let restartsBefore = rig.backend.restartCalls
        let dropsBefore = rig.count("audio.playbackDropped")
        await rig.engine.start()
        #expect(await rig.engine.status == .listening)

        rig.backend.dropNextPlayback(count: 1)
        rig.engine.sendText("hi")
        await waitUntil(5) { rig.count("audio.playbackDropped") > dropsBefore }

        await rig.tick(after: AudioRecoveryPolicy.settleSeconds + 0.05)
        #expect(rig.backend.restartCalls == restartsBefore + 1,
                "the drop is acted on again: a rung is spent, which is what the first session stopped doing")

        _ = await rig.engine.stop()
    }
}
