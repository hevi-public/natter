import Foundation
import NatterCues
import NatterSupport

// The engine's 0.25 s tick spine, turned by hand.
//
// `scripts/verify-thinking.sh` had to ask a live agent for a long think, run it
// under SPEECHCHAT_THINK_CUE_SCALE=0.1 to make the 45 s escalation reachable,
// and then do awk arithmetic over prose timestamps — and still reported
// INCONCLUSIVE whenever the agent happened to be fast. These helpers replace
// all of that: a `ManualClock` plus a pure scheduler means the ladder is exact
// to the tick and costs no wall time, so the probe's tolerances become
// equalities and its skips become assertions.
//
// Deliberately shaped like the engine's loop rather than as a convenience: one
// `tick` per 0.25 s, inputs re-read every tick, actions collected in order.

/// Everything the host would have done, with the offset from the run's origin
/// it would have done it at.
struct CueTickRun {
    var plays: [(cue: Earcons.Cue, at: TimeInterval)] = []
    var logs: [(line: String, at: TimeInterval)] = []
    var stopWorkings: [TimeInterval] = []

    /// Only the repeating reassurance cue — `.turn(.workingLate)` is the
    /// escalation and is counted separately, exactly as the probe's two greps do.
    var workingPings: [TimeInterval] { plays.filter { $0.cue == .turn(.working) }.map(\.at) }
    var latePings: [TimeInterval] { plays.filter { $0.cue == .turn(.workingLate) }.map(\.at) }
    var holdPings: [TimeInterval] { plays.filter { $0.cue == .approval(.waiting) }.map(\.at) }
    var lines: [String] { logs.map(\.line) }

    /// Gaps between consecutive entries, so a rhythm assertion reads as one.
    static func gaps(_ stamps: [TimeInterval]) -> [TimeInterval] {
        zip(stamps, stamps.dropFirst()).map { $1 - $0 }
    }
}

/// The production tick period (ChatEngine's `ThreadTickSource`). Every timing
/// assertion allows one of these as quantisation, which is what the bash probe's
/// `near … 0.3 0.5` tolerances were standing in for.
let tickPeriod: TimeInterval = 0.25

/// The facts `ChatEngine.tick` hands the thinking scheduler. Defaults describe a
/// running turn that is quiet: the state the ladder exists for.
func thinking(
    running: Bool = true,
    inTurn: Bool = true,
    speaking: Bool = false,
    hasPendingApprovals: Bool = false,
    turnAudioFinishedCount: Int = 0,
    turnSentenceCount: Int = 0,
    lastVoiceAt: Date = .distantPast,
    auditoryCues: Bool = true
) -> ThinkingInputs {
    ThinkingInputs(
        running: running,
        inTurn: inTurn,
        speaking: speaking,
        hasPendingApprovals: hasPendingApprovals,
        turnAudioFinishedCount: turnAudioFinishedCount,
        turnSentenceCount: turnSentenceCount,
        lastVoiceAt: lastVoiceAt,
        auditoryCues: auditoryCues
    )
}

/// The facts `ChatEngine.tick` hands the hold-cue scheduler. Defaults describe
/// an ask parked with nothing being spoken.
func holding(
    hasPendingApprovals: Bool = true,
    auditoryCues: Bool = true,
    speaking: Bool = false
) -> ApprovalHoldInputs {
    ApprovalHoldInputs(
        hasPendingApprovals: hasPendingApprovals,
        auditoryCues: auditoryCues,
        speaking: speaking
    )
}

/// Ticks the thinking scheduler `ticks` times, appending to `run`.
///
/// `origin` is passed in rather than read from the clock so a test can drive
/// several phases of one session (think, then speak, then the turn ending) and
/// still read every stamp against the same t=0.
func driveThinking(
    _ scheduler: inout ThinkingCueScheduler,
    clock: ManualClock,
    origin: Date,
    ticks: Int,
    step: TimeInterval = tickPeriod,
    into run: inout CueTickRun,
    inputs: (TimeInterval) -> ThinkingInputs
) {
    for _ in 0 ..< ticks {
        clock.advance(by: step)
        let now = clock.now
        let elapsed = now.timeIntervalSince(origin)
        for action in scheduler.tick(now: now, inputs: inputs(elapsed)) {
            record(action, at: elapsed, into: &run)
        }
    }
}

/// Ticks the approval-hold scheduler `ticks` times, appending to `run`.
func driveHold(
    _ scheduler: inout ApprovalHoldCueScheduler,
    clock: ManualClock,
    origin: Date,
    ticks: Int,
    step: TimeInterval = tickPeriod,
    into run: inout CueTickRun,
    inputs: (TimeInterval) -> ApprovalHoldInputs
) {
    for _ in 0 ..< ticks {
        clock.advance(by: step)
        let now = clock.now
        let elapsed = now.timeIntervalSince(origin)
        for action in scheduler.tick(now: now, inputs: inputs(elapsed)) {
            record(action, at: elapsed, into: &run)
        }
    }
}

private func record(_ action: CueAction, at elapsed: TimeInterval, into run: inout CueTickRun) {
    switch action {
    case .play(let cue): run.plays.append((cue, elapsed))
    case .stopWorking: run.stopWorkings.append(elapsed)
    case .log(let line): run.logs.append((line, elapsed))
    }
}
