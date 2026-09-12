import Foundation
import NatterCues
import NatterSupport
import Testing

/// "Still waiting on you": the lead-in, the rhythm, and the two-minute window
/// that ends it. Hand-verified until now by `SPEECHCHAT_HOLD=30
/// scripts/verify-permission.sh y`, which can only hold an ask open for as long
/// as a person is willing to wait — the window's far end (120 s, and the line
/// that announces it) was never exercised by anything.
@Suite("Approval hold cue schedule")
struct ApprovalHoldCueScheduleTests {
    @Test("the lead-in is shorter than the rhythm, and the rhythm is steady")
    func leadInThenRhythm() throws {
        let timings = CueTimings.production
        let clock = ManualClock()
        let origin = clock.now
        var scheduler = ApprovalHoldCueScheduler(timings: timings)
        scheduler.rearm(now: origin)
        var run = CueTickRun()
        driveHold(&scheduler, clock: clock, origin: origin, ticks: 20 * 4, into: &run) { _ in
            holding()
        }

        let pings = run.holdPings
        #expect(pings.count >= 3)
        // The reminder has to catch the end of the question: a full interval of
        // silence after it reads as nothing-is-happening.
        #expect(abs(pings[0] - timings.approvalHoldCueLeadIn) <= tickPeriod)
        #expect(timings.approvalHoldCueLeadIn < timings.approvalHoldCueInterval)
        for gap in CueTickRun.gaps(pings) {
            #expect(abs(gap - timings.approvalHoldCueInterval) <= tickPeriod)
        }
        // Slower than the thinking cue's is wrong the other way round: this one
        // is a question being repeated, so it presses harder.
        #expect(timings.approvalHoldCueInterval < timings.thinkingCueInterval)
    }

    @Test("the cue gives up at the end of the window, and the last line says so")
    func windowCloses() throws {
        let timings = CueTimings.production
        let clock = ManualClock()
        let origin = clock.now
        var scheduler = ApprovalHoldCueScheduler(timings: timings)
        scheduler.rearm(now: origin)
        var run = CueTickRun()
        // Twice the window, with the ask never answered: the orange card stays
        // on screen, only the sound gives up. Nothing the bash probe could run.
        driveHold(&scheduler, clock: clock, origin: origin, ticks: 240 * 4, into: &run) { _ in
            holding()
        }

        let pings = run.holdPings
        // Lead-in 1.5 then every 2.5 up to the last one whose own next ping
        // would fall outside the 120 s window: 1.5 + 2.5 × 47 = 119.0.
        #expect(pings.count == 48)
        #expect(abs((pings.last ?? 0) - 119.0) <= tickPeriod)
        #expect(pings.allSatisfy { $0 < timings.approvalHoldCueWindow })

        // The last line says outright that it was the last, so a trace can be
        // read without timing arithmetic.
        let closed = run.lines.filter { $0.contains("(last — window closed)") }
        #expect(closed == ["perm hold cue 48 (last — window closed)"])
        #expect(run.lines.last == closed.first)
    }

    @Test("nothing sounds while the app is speaking, and the schedule is not consumed")
    func neverOverSpeech() throws {
        let timings = CueTimings.production
        let clock = ManualClock()
        let origin = clock.now
        var scheduler = ApprovalHoldCueScheduler(timings: timings)
        scheduler.rearm(now: origin)
        var run = CueTickRun()
        // Speaking across the whole lead-in and the first two intervals.
        driveHold(&scheduler, clock: clock, origin: origin, ticks: 8 * 4, into: &run) { elapsed in
            holding(speaking: elapsed < 6.0)
        }
        let ping = try #require(run.holdPings.first)
        // Held, not lost: the ping the speech covered sounds on the first tick
        // after it, because `nextApprovalHoldCueAt` is only advanced by a cue
        // actually sounding.
        #expect(ping >= 6.0)
        #expect(ping <= 6.0 + tickPeriod)
    }

    @Test("no ask parked, or cues switched off, means no ping at all",
          arguments: [true, false])
    func silentWhenNotApplicable(_ parked: Bool) {
        let clock = ManualClock()
        let origin = clock.now
        var scheduler = ApprovalHoldCueScheduler()
        scheduler.rearm(now: origin)
        var run = CueTickRun()
        driveHold(&scheduler, clock: clock, origin: origin, ticks: 20 * 4, into: &run) { _ in
            // One of the two guards off at a time: nothing parked, or the user
            // has auditory cues switched off.
            holding(hasPendingApprovals: parked, auditoryCues: !parked)
        }
        #expect(run.plays.isEmpty)
    }

    @Test("re-arming gives the new ask its own budget and its own window")
    func rearmRestartsEverything() throws {
        let timings = CueTimings.production
        let clock = ManualClock()
        let origin = clock.now
        var scheduler = ApprovalHoldCueScheduler(timings: timings)
        scheduler.rearm(now: origin)
        var first = CueTickRun()
        driveHold(&scheduler, clock: clock, origin: origin, ticks: 10 * 4, into: &first) { _ in
            holding()
        }
        #expect(first.holdPings.count >= 3)

        // A second ask parks (the next of a parallel batch, say): each is its
        // own unanswered question, so the count restarts at 1.
        let second = clock.now
        scheduler.rearm(now: second)
        var run = CueTickRun()
        driveHold(&scheduler, clock: clock, origin: second, ticks: 10 * 4, into: &run) { _ in
            holding()
        }
        #expect(run.lines.first == "perm hold cue 1")
        #expect(abs((run.holdPings.first ?? 0) - timings.approvalHoldCueLeadIn) <= tickPeriod)
    }

    @Test("reset disarms: nothing is parked any more")
    func resetDisarms() {
        let clock = ManualClock()
        let origin = clock.now
        var scheduler = ApprovalHoldCueScheduler()
        scheduler.rearm(now: origin)
        scheduler.reset()
        var run = CueTickRun()
        // `hasPendingApprovals` is deliberately still true: the engine's
        // `rearmApprovalHoldCue` is the single writer, and a reset schedule must
        // stay silent even if a later tick disagrees about the queue.
        driveHold(&scheduler, clock: clock, origin: origin, ticks: 200 * 4, into: &run) { _ in
            holding()
        }
        #expect(run.plays.isEmpty)
    }

    @Test("anything spoken pushes the next ping out by one lead-in, keeping the window")
    func restartLeadInAfterSpeech() throws {
        let timings = CueTimings.production
        let clock = ManualClock()
        let origin = clock.now
        var scheduler = ApprovalHoldCueScheduler(timings: timings)
        scheduler.rearm(now: origin)
        var run = CueTickRun()
        driveHold(&scheduler, clock: clock, origin: origin, ticks: 4 * 4, into: &run) { _ in
            holding()
        }
        let before = run.holdPings.count
        #expect(before >= 1)

        // The announcement's last sentence has just ended. `speaking` flaps per
        // SENTENCE, so without this a tick could drop a ping into an
        // inter-sentence gap of the very question it is waiting behind.
        let spokenEnd = clock.now
        scheduler.restartLeadIn(at: spokenEnd)
        var after = CueTickRun()
        driveHold(&scheduler, clock: clock, origin: spokenEnd, ticks: 4 * 4, into: &after) { _ in
            holding()
        }
        let next = try #require(after.holdPings.first)
        #expect(abs(next - timings.approvalHoldCueLeadIn) <= tickPeriod)
        // The count continued — same ask, same budget, same window.
        #expect(after.lines.first == "perm hold cue \(before + 1)")
    }

    @Test("a parked ask is pinged for the whole time its turn stays open")
    func pingsThroughTheOpenTurn() {
        // Pinned because it is the easiest thing to "tidy" away: a parked ask
        // holds the turn open, so `inTurn` is true for every one of these ticks,
        // and an `inTurn` guard — which every other tick consumer below it in
        // ChatEngine has — would silence the cue exactly when it is needed.
        // `ApprovalHoldInputs` therefore has no turn field at all; that absence
        // is the enforcement, and this test is its witness.
        let clock = ManualClock()
        let origin = clock.now
        var scheduler = ApprovalHoldCueScheduler()
        scheduler.rearm(now: origin)
        var run = CueTickRun()
        driveHold(&scheduler, clock: clock, origin: origin, ticks: 30 * 4, into: &run) { _ in
            holding()
        }
        #expect(run.holdPings.count >= 10)
    }
}
