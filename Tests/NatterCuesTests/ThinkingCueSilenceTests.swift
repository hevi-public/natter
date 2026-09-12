import Foundation
import NatterCues
import NatterSupport
import Testing

/// The Swift twin of `scripts/verify-thinking.sh`'s "silence" half, and the
/// contract that pulls against the ladder: an ordinary quick turn gets AT MOST
/// ONE ping and never a repeat. A metronome on every turn is the regression that
/// would make the app unbearable to live with (natter#54 asked for total silence
/// here; natter#63 traded exactly one early ping for it).
///
/// Run unscaled on purpose — this contract is about the real numbers being
/// right, which is also why the bash probe ran this half without
/// `SPEECHCHAT_THINK_CUE_SCALE`. Unlike the probe it cannot report
/// INCONCLUSIVE: the reply's arrival is a fact the test sets, not agent latency.
@Suite("Thinking cue silence")
struct ThinkingCueSilenceTests {
    @Test("a turn whose reply starts at 7s gets one ping, cut by the reply, and nothing after")
    func oneSentenceTurn() throws {
        let timings = CueTimings.production
        let clock = ManualClock()
        let origin = clock.now
        var scheduler = ThinkingCueScheduler(timings: timings)
        var run = CueTickRun()

        // 0 → 7 s: sent, thinking, nothing spoken yet.
        driveThinking(&scheduler, clock: clock, origin: origin, ticks: 28, into: &run) { _ in
            thinking()
        }
        // The reply's first sentence starts playing.
        #expect(scheduler.spokenStart(at: clock.now) == [.stopWorking])
        run.stopWorkings.append(clock.now.timeIntervalSince(origin))
        // 7 → 10 s: speaking. 10 → 30 s: the turn is done.
        driveThinking(&scheduler, clock: clock, origin: origin, ticks: 12, into: &run) { _ in
            thinking(speaking: true, turnSentenceCount: 1)
        }
        driveThinking(&scheduler, clock: clock, origin: origin, ticks: 80, into: &run) { _ in
            thinking(inTurn: false, turnAudioFinishedCount: 1, turnSentenceCount: 1)
        }

        // Exactly one ping, in the whole 30 s, and it is the early one #63 wants.
        #expect(run.plays.count == 1)
        let ping = try #require(run.workingPings.first)
        #expect(abs(ping - timings.thinkingCueFirstPing) <= tickPeriod)
        #expect(run.lines == ["think cue 1"])
        // The reply cut it — one request, at the moment speech started.
        #expect(run.stopWorkings.count == 1)
        #expect(abs((run.stopWorkings.first ?? 0) - 7.0) <= 0.001)
        // "silent after the turn": that state is `listening` and has its own cue.
        #expect(run.plays.allSatisfy { $0.at < 7.0 })
    }

    @Test("a reply that beats the first ping makes no sound at all")
    func fastReply() {
        let clock = ManualClock()
        let origin = clock.now
        var scheduler = ThinkingCueScheduler()
        var run = CueTickRun()
        // Speech arrives at 3 s, inside the first ping's 5 s.
        driveThinking(&scheduler, clock: clock, origin: origin, ticks: 12, into: &run) { _ in
            thinking()
        }
        driveThinking(&scheduler, clock: clock, origin: origin, ticks: 40, into: &run) { _ in
            thinking(speaking: true, turnSentenceCount: 1)
        }
        #expect(run.plays.isEmpty)
        #expect(run.logs.isEmpty)
    }

    @Test("a later quiet stretch waits the grace period, not the first ping")
    func laterStretchUsesGrace() throws {
        let timings = CueTimings.production
        let clock = ManualClock()
        let origin = clock.now
        var scheduler = ThinkingCueScheduler(timings: timings)
        var run = CueTickRun()
        // The agent has already said something (tool call, then more thinking):
        // the last thing the user heard was speech, which reads as "done, your
        // turn" — the exact mistake natter#54 is about — so the cue comes
        // sooner than a first ping, after `thinkingCueGrace`.
        driveThinking(&scheduler, clock: clock, origin: origin, ticks: 20 * 4, into: &run) { _ in
            thinking(turnAudioFinishedCount: 1, turnSentenceCount: 1)
        }
        let ping = try #require(run.workingPings.first)
        #expect(abs(ping - timings.thinkingCueGrace) <= tickPeriod)
        // And this stretch is not pre-speech, so the second ping comes at the
        // ordinary interval — the first-repeat hold-off is only for the wait
        // before the turn has said anything.
        let gaps = CueTickRun.gaps(run.workingPings)
        #expect(!gaps.isEmpty)
        for gap in gaps {
            #expect(abs(gap - timings.thinkingCueInterval) <= tickPeriod)
        }
    }
}
