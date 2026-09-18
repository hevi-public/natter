import Foundation
import NatterCues
import NatterSupport
import Testing

/// The Swift twin of `scripts/verify-thinking.sh`'s "ladder" half (plan 1.3,
/// verification design §1.9/§2.4): a long unbroken think must sound, at a steady
/// spacing, and must escalate exactly once, after which the rhythm slows and
/// never stops.
///
/// Run at `CueTimings.production` — unscaled. The bash probe could not: the
/// escalation is 45 s into an UNBROKEN think, and no live agent can be asked for
/// one on demand (see the script's header). A `ManualClock` over a pure
/// scheduler can, so the compressed-clock seam is only exercised on purpose, in
/// `CueTimingsScaleTests`.
@Suite("Thinking cue ladder")
struct ThinkingCueLadderTests {
    @Test("a long unbroken think pings, repeats steadily, escalates exactly once, then slows")
    func ladder() throws {
        let timings = CueTimings.production
        let clock = ManualClock()
        let origin = clock.now
        var scheduler = ThinkingCueScheduler(timings: timings)
        var run = CueTickRun()
        // 75 s of quiet thinking: past the 45 s escalation and past the first
        // slow repeat after it.
        driveThinking(&scheduler, clock: clock, origin: origin, ticks: 75 * 4, into: &run) { _ in
            thinking()
        }

        let pings = run.workingPings
        // "cue repeated": the probe wanted >= 3 and could not say more.
        #expect(pings.count >= 3)

        // The ping lands early enough to answer "did it hear me?" — natter#63.
        #expect(abs(pings[0] - timings.thinkingCueFirstPing) <= tickPeriod)
        // And the first REPEAT holds off until its own absolute offset, which is
        // what keeps an ordinary turn down to a single ping. Asserted as a lower
        // bound as well as a tolerance: pulling it earlier is the regression.
        #expect(pings[1] >= timings.thinkingCueFirstRepeatAt)
        #expect(abs(pings[1] - timings.thinkingCueFirstRepeatAt) <= tickPeriod)

        // "steady spacing": every gap, not the median the probe had to settle for.
        let rhythm = CueTickRun.gaps(Array(pings.prefix(7).dropFirst()))
        for gap in rhythm {
            #expect(abs(gap - timings.thinkingCueInterval) <= tickPeriod)
        }

        // "escalated exactly once" — one-shot, and never again in 75 s.
        let late = run.latePings
        #expect(late.count == 1)
        let escalation = try #require(late.first)
        // It can only land on a scheduled cue instant, so on the production
        // ladder (5, 11, 17 … 41) the first opportunity at or after 45 s is 47 s
        // — not 45. Pinned as the exact value AND as the property, so a retune
        // of the interval moves one number here and still has to hold the rule.
        #expect(escalation >= timings.thinkingCueLateAfter)
        #expect(escalation <= timings.thinkingCueLateAfter + timings.thinkingCueInterval)
        #expect(abs(escalation - 47.0) <= tickPeriod)

        // "rhythm slowed after": a hang must stop sounding like ordinary work.
        // #require doubles as the "it does not go quiet" assertion: unlike the
        // approval hold cue there is no window, so a repeat must exist.
        let afterLate = try #require(pings.first { $0 > escalation })
        #expect(afterLate - escalation >= timings.thinkingCueLateInterval)
    }

    @Test("a cue never sounds over the assistant's own voice")
    func neverOverSpeech() {
        let clock = ManualClock()
        let origin = clock.now
        var scheduler = ThinkingCueScheduler()
        var run = CueTickRun()
        driveThinking(&scheduler, clock: clock, origin: origin, ticks: 75 * 4, into: &run) { _ in
            thinking(speaking: true)
        }
        #expect(run.plays.isEmpty)
        #expect(run.logs.isEmpty)
    }

    @Test("a parked approval suppresses the working cue entirely")
    func neverWithAParkedAsk() {
        let clock = ManualClock()
        let origin = clock.now
        var scheduler = ThinkingCueScheduler()
        var run = CueTickRun()
        driveThinking(&scheduler, clock: clock, origin: origin, ticks: 75 * 4, into: &run) { _ in
            thinking(hasPendingApprovals: true)
        }
        // It is also thinking-shaped, but there the user is the one being waited
        // on and `.approval(.waiting)` already says so.
        #expect(run.plays.isEmpty)
    }

    static let notApplicable: [(label: String, inTurn: Bool, running: Bool, cues: Bool)] = [
        ("not in a turn", false, true, true),
        ("not running", true, false, true),
        ("auditory cues off", true, true, false),
    ]

    @Test("nothing sounds outside a turn, on a stopped engine, or with cues switched off",
          arguments: notApplicable)
    func silentWhenNotApplicable(_ row: (label: String, inTurn: Bool, running: Bool, cues: Bool)) {
        let clock = ManualClock()
        let origin = clock.now
        var scheduler = ThinkingCueScheduler()
        var run = CueTickRun()
        driveThinking(&scheduler, clock: clock, origin: origin, ticks: 75 * 4, into: &run) { _ in
            thinking(running: row.running, inTurn: row.inTurn, auditoryCues: row.cues)
        }
        #expect(run.plays.isEmpty, "\(row.label) still played a cue")
    }

    @Test("the user talking defers the ping rather than skipping it")
    func voiceDefersTheCue() throws {
        let timings = CueTimings.production
        let clock = ManualClock()
        let origin = clock.now
        var scheduler = ThinkingCueScheduler(timings: timings)
        var run = CueTickRun()
        // Voice heard half a second ago on every tick up to 8 s, then silence.
        driveThinking(&scheduler, clock: clock, origin: origin, ticks: 15 * 4, into: &run) { elapsed in
            thinking(lastVoiceAt: elapsed < 8.0
                ? origin.addingTimeInterval(elapsed - 0.5)
                : .distantPast)
        }

        let deferrals = run.logs.filter { $0.line == "think cue deferred (voice)" }
        // A deferral, not a skip: the wait is still happening and still needs
        // saying, so one lands every `thinkingCueDeferRetry` while voice is hot.
        #expect(deferrals.count >= 2)
        #expect(abs(deferrals[0].at - timings.thinkingCueFirstPing) <= tickPeriod)
        for gap in CueTickRun.gaps(deferrals.map(\.at)) {
            #expect(abs(gap - timings.thinkingCueDeferRetry) <= tickPeriod)
        }
        // Still bounded the way the probe checked: the hold expires on its own.
        #expect(deferrals.count <= 20)
        // And once the user stops, the cue the deferrals were holding sounds.
        let ping = try #require(run.workingPings.first)
        #expect(ping >= 8.0)
        #expect(ping <= 8.0 + timings.thinkingCueVoiceHold + timings.thinkingCueDeferRetry + tickPeriod)
    }

    @Test("queued-but-unplayed audio defers the ping, bounded by the speech ceiling")
    func speechImminentDefersButIsBounded() throws {
        let timings = CueTimings.production
        let clock = ManualClock()
        let origin = clock.now
        var scheduler = ThinkingCueScheduler(timings: timings)
        var run = CueTickRun()
        // One sentence queued and none played: `speechImminent` for ever, if it
        // were not for the ceiling. This is the counter pair that can fail to
        // converge, which is the silent wedge the ceiling exists to prevent.
        driveThinking(&scheduler, clock: clock, origin: origin, ticks: 20 * 4, into: &run) { _ in
            thinking(turnAudioFinishedCount: 0, turnSentenceCount: 1)
        }

        let deferrals = run.logs.filter { $0.line == "think cue deferred (speech queued)" }
        #expect(!deferrals.isEmpty)
        #expect(deferrals.count <= 20, "the probe's 'deferrals bounded' rule — wedged")
        // It sounds anyway past the ceiling, measured from the start of the
        // stretch, not from the first deferral.
        let ping = try #require(run.workingPings.first)
        #expect(ping >= timings.thinkingCueSpeechCeiling)
        #expect(ping <= timings.thinkingCueSpeechCeiling + timings.thinkingCueDeferRetry + tickPeriod)
        #expect(deferrals.allSatisfy { $0.at < ping })
    }

    @Test("the reply starting always asks the player to cut the working cue")
    func spokenStartCuts() {
        let clock = ManualClock()
        let scheduler = ThinkingCueScheduler()
        // Unconditional by design: only the player can see whether a cue is
        // still sounding, so the scheduler must not decide. The host turns the
        // outcome into `think cue cut` / `think cue clear` / nothing.
        #expect(scheduler.spokenStart(at: clock.now) == [.stopWorking])
    }

    @Test("reset leaves no stretch behind for a restart to find")
    func resetClearsTheStretch() {
        let timings = CueTimings.production
        let clock = ManualClock()
        let origin = clock.now
        var scheduler = ThinkingCueScheduler(timings: timings)
        var run = CueTickRun()
        driveThinking(&scheduler, clock: clock, origin: origin, ticks: 8 * 4, into: &run) { _ in
            thinking()
        }
        #expect(run.workingPings.count == 1)
        scheduler.reset()
        // After a reset the stretch starts over, so the next ping is a first
        // ping again rather than the repeat that was already scheduled.
        let restart = clock.now
        var second = CueTickRun()
        driveThinking(&scheduler, clock: clock, origin: restart, ticks: 8 * 4, into: &second) { _ in
            thinking()
        }
        let ping = second.workingPings.first
        #expect(ping != nil)
        #expect(abs((ping ?? 0) - timings.thinkingCueFirstPing) <= tickPeriod)
        #expect(second.lines.first == "think cue 1")
    }
}
