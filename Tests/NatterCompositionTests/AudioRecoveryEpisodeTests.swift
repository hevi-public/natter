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

    private func makeRig() -> Rig {
        let clock = ManualClock()
        let backend = ScriptedAudioBackend()
        let backends = PipelineBackends(
            microphoneAuthorization: {},
            provisionsLocalVoices: false,
            speechSource: { _ in NullSpeechSource() },
            audio: { backend },
            harness: { _ in ScriptedHarness { _, _ in [] } },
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
}
