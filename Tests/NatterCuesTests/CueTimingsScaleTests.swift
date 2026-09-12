import Foundation
import NatterCues
import NatterSupport
import Testing

/// `SPEECHCHAT_THINK_CUE_SCALE`, which `scripts/verify-thinking.sh` runs at 0.1,
/// mapped onto one value read at composition time.
///
/// The point of these rows is that the split between scaled and unscaled is a
/// decision with reasons, not an accident: the ladder's own rhythm compresses so
/// a probe can reach the 45 s escalation, while the voice hold measures a human
/// talking and the approval-hold ladder runs in real time under
/// `SPEECHCHAT_HOLD`. Asserted field by field because the engine used to spell
/// `N * thinkingCueScale` twelve times by hand, and a missed one was invisible.
@Suite("Cue timings scale")
struct CueTimingsScaleTests {
    @Test("production is the documented numbers")
    func production() {
        let t = CueTimings.production
        #expect(t.approvalHoldCueLeadIn == 1.5)
        #expect(t.approvalHoldCueInterval == 2.5)
        #expect(t.approvalHoldCueWindow == 120.0)
        #expect(t.thinkingCueGrace == 4.0)
        #expect(t.thinkingCueFirstPing == 5.0)
        #expect(t.thinkingCueFirstRepeatAt == 11.0)
        #expect(t.thinkingCueInterval == 6.0)
        #expect(t.thinkingCueLateAfter == 45.0)
        #expect(t.thinkingCueLateInterval == 20.0)
        #expect(t.thinkingCueVoiceHold == 2.0)
        #expect(t.thinkingCueDeferRetry == 1.0)
        #expect(t.thinkingCueSpeechCeiling == 10.0)
    }

    @Test("scaling compresses the eight ladder durations and nothing else")
    func scaledByATenth() {
        let t = CueTimings.production.scaled(by: 0.1)
        // Scaled: the engine spelled `N * thinkingCueScale` on exactly these.
        // Compared to within 1e-12 rather than exactly — `6.0 * 0.1` is a tie
        // between two neighbouring Doubles, and a rounding-mode argument is not
        // what this test is about.
        #expect(abs(t.thinkingCueGrace - 0.4) < 1e-12)
        #expect(abs(t.thinkingCueFirstPing - 0.5) < 1e-12)
        #expect(abs(t.thinkingCueFirstRepeatAt - 1.1) < 1e-12)
        #expect(abs(t.thinkingCueInterval - 0.6) < 1e-12)
        #expect(abs(t.thinkingCueLateAfter - 4.5) < 1e-12)
        #expect(abs(t.thinkingCueLateInterval - 2.0) < 1e-12)
        #expect(abs(t.thinkingCueDeferRetry - 0.1) < 1e-12)
        #expect(abs(t.thinkingCueSpeechCeiling - 1.0) < 1e-12)
        // Unscaled: a `static let` with no factor applied, each for its own
        // reason (see `CueTimings.scaled(by:)`).
        #expect(t.thinkingCueVoiceHold == 2.0)
        #expect(t.approvalHoldCueLeadIn == 1.5)
        #expect(t.approvalHoldCueInterval == 2.5)
        #expect(t.approvalHoldCueWindow == 120.0)
    }

    @Test("scaling by 1.0 changes nothing — every real session's path")
    func scaledByOne() {
        let t = CueTimings.production.scaled(by: 1.0)
        let p = CueTimings.production
        #expect(t.thinkingCueGrace == p.thinkingCueGrace)
        #expect(t.thinkingCueFirstPing == p.thinkingCueFirstPing)
        #expect(t.thinkingCueFirstRepeatAt == p.thinkingCueFirstRepeatAt)
        #expect(t.thinkingCueInterval == p.thinkingCueInterval)
        #expect(t.thinkingCueLateAfter == p.thinkingCueLateAfter)
        #expect(t.thinkingCueLateInterval == p.thinkingCueLateInterval)
        #expect(t.thinkingCueDeferRetry == p.thinkingCueDeferRetry)
        #expect(t.thinkingCueSpeechCeiling == p.thinkingCueSpeechCeiling)
    }

    @Test("the compressed ladder has the same shape the probe measures at x0.1")
    func compressedLadderKeepsItsShape() throws {
        let timings = CueTimings.production.scaled(by: 0.1)
        let step = tickPeriod * 0.1          // the probe's clock, compressed with it
        // One compressed tick, plus a hair: 0.025 is not exactly representable,
        // so 300 `advance(by:)` calls accumulate ~1e-13 of drift. The shape is
        // what is under test, not Double's rounding.
        let tol = step + 1e-9
        let clock = ManualClock()
        let origin = clock.now
        var scheduler = ThinkingCueScheduler(timings: timings)
        var run = CueTickRun()
        driveThinking(&scheduler, clock: clock, origin: origin, ticks: 75 * 4, step: step, into: &run) { _ in
            thinking()
        }

        let pings = run.workingPings
        #expect(pings.count >= 3)
        #expect(abs(pings[0] - timings.thinkingCueFirstPing) <= tol)
        #expect(pings[1] >= timings.thinkingCueFirstRepeatAt)
        for gap in CueTickRun.gaps(Array(pings.prefix(7).dropFirst())) {
            #expect(abs(gap - timings.thinkingCueInterval) <= tol)
        }
        let late = run.latePings
        #expect(late.count == 1)
        let escalation = try #require(late.first)
        #expect(escalation >= timings.thinkingCueLateAfter)
        #expect(escalation <= timings.thinkingCueLateAfter + timings.thinkingCueInterval)
        let afterLate = try #require(pings.first { $0 > escalation })
        #expect(afterLate - escalation >= timings.thinkingCueLateInterval - tol)
    }

    @Test("the voice hold is not compressed, so a compressed probe still waits 2s on a human")
    func voiceHoldSurvivesCompression() throws {
        let timings = CueTimings.production.scaled(by: 0.1)
        let clock = ManualClock()
        let origin = clock.now
        var scheduler = ThinkingCueScheduler(timings: timings)
        var run = CueTickRun()
        // Voice at t=0 and never again. The compressed first ping is due at
        // 0.5 s, the deferrals retry every 0.1 s, and the hold is still the full
        // unscaled 2 s — a scaled hold would have shrunk to 0.2 s and let the
        // cue sound straight into the user's sentence.
        driveThinking(&scheduler, clock: clock, origin: origin, ticks: 4 * 4, into: &run) { _ in
            thinking(lastVoiceAt: origin)
        }
        let ping = try #require(run.workingPings.first)
        #expect(ping >= timings.thinkingCueVoiceHold)
        #expect(run.logs.filter { $0.line == "think cue deferred (voice)" }.allSatisfy { $0.at < ping })
    }
}
