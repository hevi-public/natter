import Foundation
import NatterAudio
import NatterSupport
import NatterTestSupport
import Synchronization
import Testing

/// The recovery state machine for natter#49 (AirPods handover kills both audio
/// directions). Every transition is driven by a caller-supplied `now`, so the
/// whole ladder — settle, verify, cool — runs under `ManualClock` in no wall
/// time, and liveness is read only from the two render counters.
struct AudioRecoveryPolicyTests {
    typealias Counters = AudioRecoveryPolicy.Counters
    typealias Action = AudioRecoveryPolicy.Action

    private static let dead = Counters(input: 0, output: 0)

    // MARK: settling

    @Test("a burst of five configuration changes inside 300 ms yields exactly one attempt")
    func burstCoalescesToOneAttempt() {
        var policy = AudioRecoveryPolicy()
        let clock = ManualClock()
        var actions: [Action] = []

        for _ in 0..<5 {
            policy.noteConfigChange(now: clock.now, counters: Self.dead)
            clock.advance(by: 0.075)
            actions += policy.tick(now: clock.now, counters: Self.dead)
        }
        #expect(actions.isEmpty, "nothing may be attempted while the burst is still arriving")

        // The settle window is measured from the LAST change, not the first.
        clock.advance(by: AudioRecoveryPolicy.settleSeconds)
        actions += policy.tick(now: clock.now, counters: Self.dead)
        clock.advance(by: 0.1)
        actions += policy.tick(now: clock.now, counters: Self.dead)

        #expect(actions == [.attempt(.restart, attempt: 0)])
    }

    @Test("the first rung of the ladder is the cheap restart")
    func firstRungIsRestart() {
        var policy = AudioRecoveryPolicy()
        let clock = ManualClock()
        policy.noteConfigChange(now: clock.now, counters: Self.dead)
        clock.advance(by: AudioRecoveryPolicy.settleSeconds)
        #expect(policy.tick(now: clock.now, counters: Self.dead) == [.attempt(.restart, attempt: 0)])
    }

    // MARK: verifying

    @Test("a configuration change during verification re-baselines and does not consume an attempt")
    func changeDuringVerificationDoesNotConsumeAnAttempt() {
        var policy = AudioRecoveryPolicy()
        let clock = ManualClock()
        policy.noteConfigChange(now: clock.now, counters: Self.dead)
        clock.advance(by: AudioRecoveryPolicy.settleSeconds)
        #expect(policy.tick(now: clock.now, counters: Self.dead) == [.attempt(.restart, attempt: 0)])

        // Two renders land, then a second change arrives: the counters we were
        // comparing against are stale, so the window restarts from here.
        clock.advance(by: 0.2)
        let moved = Counters(input: 2, output: 2)
        policy.noteConfigChange(now: clock.now, counters: moved)

        // Past the ORIGINAL deadline: nothing, because the deadline moved too.
        clock.advance(by: AudioRecoveryPolicy.verifySeconds - 0.1)
        #expect(policy.tick(now: clock.now, counters: moved).isEmpty)

        // Past the NEW one, still with frozen counters: only now does the
        // budget advance, and only by one rung.
        clock.advance(by: 0.2)
        #expect(policy.tick(now: clock.now, counters: moved) == [.attempt(.rebuild, attempt: 1)])
    }

    @Test("both render counters advancing ends the episode as recovered by the strategy that was tried")
    func bothCountersAdvancingIsRecovery() {
        var policy = AudioRecoveryPolicy()
        let clock = ManualClock()
        policy.noteConfigChange(now: clock.now, counters: Counters(input: 10, output: 10))
        clock.advance(by: AudioRecoveryPolicy.settleSeconds)
        #expect(
            policy.tick(now: clock.now, counters: Counters(input: 10, output: 10))
                == [.attempt(.restart, attempt: 0)]
        )
        #expect(policy.noteAttemptResult(.succeeded, now: clock.now, counters: Counters(input: 10, output: 10)).isEmpty)

        clock.advance(by: 0.2)
        #expect(
            policy.tick(now: clock.now, counters: Counters(input: 11, output: 11))
                == [.recovered(.restart, attempt: 0)]
        )
    }

    @Test("one counter moving alone is not recovery — the two halves die together")
    func oneCounterAloneIsNotRecovery() {
        var policy = AudioRecoveryPolicy()
        let clock = ManualClock()
        policy.noteConfigChange(now: clock.now, counters: Self.dead)
        clock.advance(by: AudioRecoveryPolicy.settleSeconds)
        #expect(policy.tick(now: clock.now, counters: Self.dead) == [.attempt(.restart, attempt: 0)])

        // Mic buffers arrive, the output renders nothing: half a graph.
        clock.advance(by: 0.2)
        #expect(policy.tick(now: clock.now, counters: Counters(input: 9, output: 0)).isEmpty)
        clock.advance(by: AudioRecoveryPolicy.verifySeconds)
        #expect(
            policy.tick(now: clock.now, counters: Counters(input: 9, output: 0))
                == [.attempt(.rebuild, attempt: 1)]
        )
    }

    @Test("a restart that throws escalates to a rebuild without waiting out the verify window")
    func thrownAttemptEscalatesAtOnce() {
        var policy = AudioRecoveryPolicy()
        let clock = ManualClock()
        policy.noteConfigChange(now: clock.now, counters: Self.dead)
        clock.advance(by: AudioRecoveryPolicy.settleSeconds)
        #expect(policy.tick(now: clock.now, counters: Self.dead) == [.attempt(.restart, attempt: 0)])

        clock.advance(by: 0.01)
        #expect(
            policy.noteAttemptResult(.threw, now: clock.now, counters: Self.dead)
                == [.attempt(.rebuild, attempt: 1)]
        )
    }

    @Test("three dead rungs report failure exactly once")
    func exhaustedLadderFailsOnce() {
        var policy = AudioRecoveryPolicy()
        let clock = ManualClock()
        var actions: [Action] = []
        policy.noteConfigChange(now: clock.now, counters: Self.dead)
        clock.advance(by: AudioRecoveryPolicy.settleSeconds)
        actions += policy.tick(now: clock.now, counters: Self.dead)

        for _ in 0..<4 {
            clock.advance(by: AudioRecoveryPolicy.verifySeconds)
            actions += policy.tick(now: clock.now, counters: Self.dead)
        }

        #expect(actions == [
            .attempt(.restart, attempt: 0),
            .attempt(.rebuild, attempt: 1),
            .attempt(.rebuild, attempt: 2),
            .failed(attempts: 3),
        ])

        // A change that arrives while the failure is cooling off re-settles but
        // finds the budget spent: no second `.failed`, no fourth attempt.
        policy.noteConfigChange(now: clock.now, counters: Self.dead)
        clock.advance(by: AudioRecoveryPolicy.settleSeconds)
        #expect(policy.tick(now: clock.now, counters: Self.dead).isEmpty)
    }

    // MARK: cooling

    @Test("a configuration change during cooling does not reset the attempt budget")
    func changeDuringCoolingKeepsTheBudget() {
        var policy = AudioRecoveryPolicy()
        let clock = ManualClock()
        policy.noteConfigChange(now: clock.now, counters: Self.dead)
        clock.advance(by: AudioRecoveryPolicy.settleSeconds)
        #expect(policy.tick(now: clock.now, counters: Self.dead) == [.attempt(.restart, attempt: 0)])
        #expect(
            policy.noteAttemptResult(.threw, now: clock.now, counters: Self.dead)
                == [.attempt(.rebuild, attempt: 1)]
        )
        clock.advance(by: 0.2)
        #expect(
            policy.tick(now: clock.now, counters: Counters(input: 1, output: 1))
                == [.recovered(.rebuild, attempt: 1)]
        )

        // The rebuild itself provokes a change. It must not buy a fresh ladder.
        clock.advance(by: 0.3)
        policy.noteConfigChange(now: clock.now, counters: Counters(input: 1, output: 1))
        clock.advance(by: AudioRecoveryPolicy.settleSeconds)
        #expect(
            policy.tick(now: clock.now, counters: Counters(input: 1, output: 1))
                == [.attempt(.rebuild, attempt: 1)]
        )
    }

    @Test("once the cooling period has passed the ladder starts again at the cheap restart")
    func coolingEndsTheEpisode() {
        var policy = AudioRecoveryPolicy()
        let clock = ManualClock()
        policy.noteConfigChange(now: clock.now, counters: Self.dead)
        clock.advance(by: AudioRecoveryPolicy.settleSeconds)
        #expect(policy.tick(now: clock.now, counters: Self.dead) == [.attempt(.restart, attempt: 0)])
        clock.advance(by: 0.2)
        #expect(
            policy.tick(now: clock.now, counters: Counters(input: 1, output: 1))
                == [.recovered(.restart, attempt: 0)]
        )

        clock.advance(by: AudioRecoveryPolicy.coolingSeconds)
        #expect(policy.tick(now: clock.now, counters: Counters(input: 1, output: 1)).isEmpty)

        policy.noteConfigChange(now: clock.now, counters: Counters(input: 1, output: 1))
        clock.advance(by: AudioRecoveryPolicy.settleSeconds)
        #expect(
            policy.tick(now: clock.now, counters: Counters(input: 1, output: 1))
                == [.attempt(.restart, attempt: 0)]
        )
    }

    @Test("an idle policy attempts nothing, however long it is ticked")
    func idlePolicyNeverAttempts() {
        var policy = AudioRecoveryPolicy()
        let clock = ManualClock()
        for _ in 0..<20 {
            clock.advance(by: 1)
            #expect(policy.tick(now: clock.now, counters: Self.dead).isEmpty)
        }
    }

    // MARK: against a backend

    /// One caller's loop: advance, let the graph render, tick, perform whatever
    /// the policy asked for, feed the outcome back.
    private func run(
        policy: inout AudioRecoveryPolicy,
        backend: ScriptedAudioBackend,
        clock: ManualClock,
        steps: Int,
        step: TimeInterval = 0.25
    ) -> [Action] {
        var actions: [Action] = []
        for _ in 0..<steps {
            clock.advance(by: step)
            backend.pulseRender()
            let produced = policy.tick(now: clock.now, counters: Counters(reading: backend))
            actions += produced
            for action in produced {
                guard case .attempt(let strategy, _) = action else { continue }
                do {
                    switch strategy {
                    case .restart: _ = try backend.restartAfterConfigChange()
                    case .rebuild: _ = try backend.rebuildAfterConfigChange()
                    }
                    actions += policy.noteAttemptResult(
                        .succeeded, now: clock.now, counters: Counters(reading: backend)
                    )
                } catch {
                    actions += policy.noteAttemptResult(
                        .threw, now: clock.now, counters: Counters(reading: backend)
                    )
                }
            }
        }
        return actions
    }

    @Test("a restart that returns normally and passes no audio is escalated to a rebuild")
    func silentRestartIsNotRecovery() {
        let backend = ScriptedAudioBackend()
        let clock = ManualClock()
        var policy = AudioRecoveryPolicy()
        // natter#49 exactly: the restart succeeds and the graph stays dead.
        backend.restartOutcome = .silent
        backend.rebuildOutcome = .alive
        backend.observeConfigurationChanges { }

        for _ in 0..<4 { backend.pulseRender() }
        backend.fireConfigurationChange()
        policy.noteConfigChange(now: clock.now, counters: Counters(reading: backend))

        let actions = run(policy: &policy, backend: backend, clock: clock, steps: 16)

        #expect(actions == [
            .attempt(.restart, attempt: 0),
            .attempt(.rebuild, attempt: 1),
            .recovered(.rebuild, attempt: 1),
        ])
        #expect(backend.restartCalls == 1)
        #expect(backend.rebuildCalls == 1)
    }

    @Test("a fired configuration change reaches the handler synchronously and leaves the graph rendering nothing")
    func firedChangeStopsTheGraph() {
        let backend = ScriptedAudioBackend()
        let fired = Mutex(0)
        backend.observeConfigurationChanges { fired.withLock { $0 += 1 } }
        #expect(backend.observerRegistrations == 1)

        backend.pulseRender()
        #expect(backend.inputRenderCount == 1)
        #expect(backend.outputRenderCount == 1)

        backend.fireConfigurationChange()
        #expect(fired.withLock { $0 } == 1, "the handler runs on the caller's thread, as NotificationCenter's does")

        backend.pulseRender()
        #expect(backend.inputRenderCount == 1, "a graph stopped by a route change renders nothing")
        #expect(backend.outputRenderCount == 1)

        // A rebuild re-registers on the new engine; the fake counts it.
        backend.observeConfigurationChanges { }
        #expect(backend.observerRegistrations == 2)
    }

    // MARK: a dropped sentence as evidence (natter#49, 2026-09-18)

    @Test("a dropped sentence opens an episode nothing else noticed")
    func dropOpensAnEpisode() {
        var policy = AudioRecoveryPolicy()
        let clock = ManualClock()
        // No configuration change at all: the owner's repro is a reply that
        // goes silent, and the counters are moving happily throughout because
        // the mic tap and the mixer come back the moment the graph does.
        let alive = Counters(input: 40, output: 40)
        #expect(policy.tick(now: clock.now, counters: alive).isEmpty)

        policy.notePlaybackDropped(now: clock.now, counters: alive)
        #expect(policy.tick(now: clock.now, counters: alive).isEmpty, "a drop settles like any other episode")

        clock.advance(by: AudioRecoveryPolicy.settleSeconds)
        #expect(policy.tick(now: clock.now, counters: alive) == [.attempt(.restart, attempt: 0)])
    }

    @Test("a drop during settling does not postpone the attempt it is already waiting for")
    func dropDoesNotRestartTheSettleClock() {
        var policy = AudioRecoveryPolicy()
        let clock = ManualClock()
        policy.noteConfigChange(now: clock.now, counters: Self.dead)

        // Unlike a configuration change, a drop is not part of the notification
        // burst the settle window exists to coalesce — it is the consequence of
        // it — so the clock keeps running.
        clock.advance(by: AudioRecoveryPolicy.settleSeconds - 0.1)
        policy.notePlaybackDropped(now: clock.now, counters: Self.dead)
        clock.advance(by: 0.1)

        #expect(policy.tick(now: clock.now, counters: Self.dead) == [.attempt(.restart, attempt: 0)])
    }

    @Test("a drop during verification withdraws the counters that were about to be called recovery")
    func dropDuringVerificationRebaselines() {
        var policy = AudioRecoveryPolicy()
        let clock = ManualClock()
        policy.noteConfigChange(now: clock.now, counters: Self.dead)
        clock.advance(by: AudioRecoveryPolicy.settleSeconds)
        #expect(policy.tick(now: clock.now, counters: Self.dead) == [.attempt(.restart, attempt: 0)])

        // The counters move — which, before this commit, was the whole of the
        // verdict — but a sentence in flight was purged at the same moment, so
        // the user heard nothing. The drop is the only evidence about SOUND;
        // it wins, and the graph proves itself again from here.
        clock.advance(by: 0.2)
        let moved = Counters(input: 9, output: 9)
        policy.notePlaybackDropped(now: clock.now, counters: moved)
        #expect(policy.tick(now: clock.now, counters: moved).isEmpty, "the baseline moved with the drop")

        // Still the SAME attempt: a drop is evidence, not a spent rung.
        clock.advance(by: 0.1)
        #expect(policy.tick(now: clock.now, counters: Counters(input: 12, output: 12))
            == [.recovered(.restart, attempt: 0)])
    }

    @Test("a drop while cooling reopens the episode without buying a fresh ladder")
    func dropDuringCoolingReopensTheEpisode() {
        var policy = AudioRecoveryPolicy()
        let clock = ManualClock()
        policy.noteConfigChange(now: clock.now, counters: Self.dead)
        clock.advance(by: AudioRecoveryPolicy.settleSeconds)
        #expect(policy.tick(now: clock.now, counters: Self.dead) == [.attempt(.restart, attempt: 0)])
        clock.advance(by: 0.2)
        #expect(policy.tick(now: clock.now, counters: Counters(input: 3, output: 3))
            == [.recovered(.restart, attempt: 0)])

        // The verdict was wrong: the next sentence is silent. Reopen, on the
        // SAME budget the episode already had — exactly what a configuration
        // change during cooling does, so our own rebuild cannot buy a fresh
        // ladder by provoking one. The rung believed to have worked is the one
        // retried, and the ladder still ends after three.
        clock.advance(by: 0.3)
        policy.notePlaybackDropped(now: clock.now, counters: Counters(input: 4, output: 4))
        clock.advance(by: AudioRecoveryPolicy.settleSeconds)
        let alive = Counters(input: 4, output: 4)
        #expect(policy.tick(now: clock.now, counters: alive) == [.attempt(.restart, attempt: 0)])

        // And that retry is still judged by the counters: frozen ones escalate.
        clock.advance(by: AudioRecoveryPolicy.verifySeconds)
        #expect(policy.tick(now: clock.now, counters: alive) == [.attempt(.rebuild, attempt: 1)])
    }

    @Test("an injected mic level never moves the render counters")
    func injectedLevelsAreNotRenders() {
        let backend = ScriptedAudioBackend()
        backend.injectLevel(0.4)
        #expect(backend.inputRenderCount == 0)
        #expect(backend.outputRenderCount == 0)
    }
}
