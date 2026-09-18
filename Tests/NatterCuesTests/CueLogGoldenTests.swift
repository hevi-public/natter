import Foundation
import NatterCues
import NatterSupport
import Testing

/// The flight-recorder lines, byte for byte.
///
/// These strings are an API, not prose: `scripts/verify-thinking.sh` reads
/// `think cue [0-9]`, `think cue late`, `think cue deferred` and
/// `think cue cut`/`think cue clear`, then does timing arithmetic on the `t`
/// field in front of them, and `scripts/verify-permission.sh` reads
/// `perm hold cue` — both off the JSONL trace via `scripts/lib/trace.sh`
/// since PR 8.5, not off this prose (CONVENTIONS.md §5: an `EventKind`'s
/// rendered text is still part of its contract, since `.raw` carries it
/// verbatim). These goldens pin the lines the code actually emits. A
/// reworded line is a probe that silently stops seeing anything (ADR 0006).
///
/// Not covered here, and deliberately: `think cue cut (reply starting)` and
/// `think cue clear (ended before the reply)` are emitted by the HOST, because
/// only the `CuePlayer` can tell an audible cut from a cue that had already
/// finished. They live at `ChatEngine.apply(_:)`.
@Suite("Cue log goldens")
struct CueLogGoldenTests {
    /// 75 s of unbroken quiet thinking at production timings — the whole ladder.
    private func ladderLines() -> [String] {
        let clock = ManualClock()
        let origin = clock.now
        var scheduler = ThinkingCueScheduler(timings: .production)
        var run = CueTickRun()
        driveThinking(&scheduler, clock: clock, origin: origin, ticks: 75 * 4, into: &run) { _ in
            thinking()
        }
        return run.lines
    }

    @Test("the thinking ladder's lines are exactly these")
    func thinkingLadderLines() {
        // Numbered from one, the escalation reporting its own quiet time with no
        // decimal point (`%.0f`), and the slow rhythm after it saying which
        // rhythm it is on. The escalation lands at 47 s, not 45: it can only
        // sound at a scheduled cue instant, and the ladder's are 5, 11, 17 … 41,
        // 47.
        #expect(ladderLines() == [
            "think cue 1",
            "think cue 2",
            "think cue 3",
            "think cue 4",
            "think cue 5",
            "think cue 6",
            "think cue 7",
            "think cue late (47s quiet)",
            "think cue 8 (late rhythm)",
        ])
    }

    @Test("the two deferral lines name which of the two reasons held the cue off",
          arguments: [
              ("voice", true),
              ("speech queued", false),
          ])
    func deferralLines(_ row: (reason: String, byVoice: Bool)) throws {
        let clock = ManualClock()
        let origin = clock.now
        var scheduler = ThinkingCueScheduler(timings: .production)
        var run = CueTickRun()
        driveThinking(&scheduler, clock: clock, origin: origin, ticks: 7 * 4, into: &run) { elapsed in
            row.byVoice
                ? thinking(lastVoiceAt: origin.addingTimeInterval(elapsed - 0.5))
                : thinking(turnAudioFinishedCount: 0, turnSentenceCount: 1)
        }
        let first = try #require(run.lines.first)
        #expect(first == "think cue deferred (\(row.reason))")
    }

    @Test("the hold cue's lines are numbered, and the last one says the window closed")
    func holdCueLines() {
        let clock = ManualClock()
        let origin = clock.now
        var scheduler = ApprovalHoldCueScheduler(timings: .production)
        scheduler.rearm(now: origin)
        var run = CueTickRun()
        driveHold(&scheduler, clock: clock, origin: origin, ticks: 240 * 4, into: &run) { _ in
            holding()
        }
        #expect(run.lines.prefix(3) == ["perm hold cue 1", "perm hold cue 2", "perm hold cue 3"])
        #expect(run.lines.last == "perm hold cue 48 (last — window closed)")
        // An em dash with single spaces around it, not a hyphen: the probe
        // greps the literal.
        #expect(run.lines.last?.contains(" (last — window closed)") == true)
    }

    @Test("every emitted line starts with one of the two prefixes the probes grep")
    func onlyKnownVocabulary() {
        var lines = ladderLines()
        let clock = ManualClock()
        let origin = clock.now
        var hold = ApprovalHoldCueScheduler(timings: .production)
        hold.rearm(now: origin)
        var run = CueTickRun()
        driveHold(&hold, clock: clock, origin: origin, ticks: 10 * 4, into: &run) { _ in holding() }
        lines += run.lines
        #expect(!lines.isEmpty)
        for line in lines {
            #expect(line.hasPrefix("think cue ") || line.hasPrefix("perm hold cue "),
                    "unknown log vocabulary: \(line)")
        }
    }
}
