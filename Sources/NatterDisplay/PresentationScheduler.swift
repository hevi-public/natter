import Foundation
import NatterProtocol

// MARK: - the presentation scheduler (ADR 0018 decisions 6 and 7, natter#204)
//
// A pure value type, hosted by `VoiceSession` the way `ApprovalQueue` is:
// facts and an input in, `[PresentationEffect]` out, no clock, no I/O, no
// knowledge of approvals beyond one Bool. `NatterDisplay` may not see
// `NatterApprovals` (INV-DISPLAY-no-approval-reach), so the host reads the
// approval queue and hands the scheduler `approvalsPending`.
//
// The rules it implements, all decided for natter#204 on 2026-09-28:
//
// - Step 1 is enqueued at start. Step k+1 is enqueued when step k's audio
//   STARTS, so its synthesis overlaps step k's playback. At most one step is
//   queued and not yet playing at any time.
// - No step is enqueued while an approval is pending. A step already queued
//   plays to its end; the announcement queues behind it, as it does behind
//   reply audio. The next step is enqueued once nothing is pending. There is
//   no mid-step cut and no restart: the speech epoch is the only cancel
//   mechanism, and bumping it mutes the rest of the turn's reply as well.
// - A step's display action fires at that step's own start, never at enqueue,
//   and only when it differs from the last one this presentation fired: a
//   step that would show the same file and lines again fires nothing, so
//   the window is not re-selected, re-scrolled and its diff re-read for
//   every sentence about the same lines (natter#204 QA, 2026-09-28).
// - The presentation finishes exactly once: completed when the last step's
//   audio ends; stopped on a barge-in, a continuation, the turn ending, the
//   session ending, the wall-clock cap, a step the pipeline dropped, or a
//   step whose playback was cancelled.

/// What the host knows right now, read fresh for every input — never cached
/// here, so a stale "no approval pending" cannot outlive the ask that made it
/// false.
public struct PresentationFacts: Sendable, Equatable {
    /// The approval queue has at least one parked ask.
    public var approvalsPending: Bool
    /// The agent's turn is still open (a `present` call is always made inside one).
    public var inTurn: Bool
    /// `ConversationState.turnEpoch`: the speech epoch the current turn began in.
    public var turnEpoch: Int
    /// The client's speech epoch now; a barge-in or continuation bumps it.
    public var speechEpoch: Int
    /// The host's clock, for the wall-clock cap.
    public var now: Date

    public init(approvalsPending: Bool, inTurn: Bool, turnEpoch: Int, speechEpoch: Int, now: Date) {
        self.approvalsPending = approvalsPending
        self.inTurn = inTurn
        self.turnEpoch = turnEpoch
        self.speechEpoch = speechEpoch
        self.now = now
    }
}

public enum PresentationInput: Sendable, Equatable {
    /// A `present` call arrived.
    case start(PresentationScript)
    /// `SpeechPipeline`'s signals, for any utterance; ids that are not this
    /// presentation's steps are ignored.
    case stepStarted(SpeechID)
    case stepEnded(SpeechID, cancelled: Bool)
    case stepDropped(SpeechID)
    /// The facts may have changed: resume a held step if nothing is pending
    /// any more, and apply the wall-clock cap. The host sends it after every
    /// event it handles while a presentation is active.
    case recheck
    /// The host ended it: a barge-in, a continuation, the turn ending, or the
    /// session ending.
    case ended(PresentationStopReason)
}

public enum PresentationStopReason: Sendable, Equatable {
    case bargeIn
    case continuation
    case turnEnded
    case sessionEnded
    case timedOut
    /// The pipeline dropped the step (a stale epoch, or synthesis or
    /// conversion failed).
    case stepNotSpoken
}

public enum PresentationEffect: Sendable, Equatable {
    /// Recorded for the trace.
    case began(stepCount: Int)
    /// Speak `text` as one reply utterance with this id (1-based `step`).
    case enqueue(step: Int, text: String, id: SpeechID)
    /// Step `step`'s audio started. `display` is what to show now — nil when
    /// the step has no file to show or would repeat the last command fired.
    /// The display action travels on the start effect itself, so it cannot
    /// fire at enqueue time by construction.
    case stepStarted(step: Int, of: Int, display: DisplayCommand?)
    /// A step was held back because an approval is pending.
    case paused(beforeStep: Int, of: Int)
    /// The held step is being enqueued now that nothing is pending.
    case resumed(step: Int, of: Int)
    /// The one and only end of this presentation.
    case finish(PresentationResult)
    /// A `start` that was not accepted — the host answers the call with this
    /// message as an error and nothing else changes.
    case refused(String)
}

/// How a presentation ended, and the sentence the agent gets back.
public struct PresentationResult: Sendable, Equatable {
    public enum Outcome: Sendable, Equatable {
        case completed
        /// `duringStep` is 1-based: the first step the user did not hear to
        /// the end — the one playing, or the one about to.
        case stopped(duringStep: Int, reason: PresentationStopReason)
    }

    /// The step a stopped presentation stopped in, as the user met it
    /// (natter#211). The CLI discards the tool result after a barge-in, so
    /// the host tells the agent this with the user's next turn instead.
    public struct Reached: Sendable, Equatable {
        /// 1-based: `Outcome.stopped(duringStep:)`'s step.
        public let step: Int
        /// The step's audio had started playing when it stopped.
        public let started: Bool
        /// The step's `say`: what it said, or would have said.
        public let say: String

        public init(step: Int, started: Bool, say: String) {
            self.step = step
            self.started = started
            self.say = say
        }
    }

    public let outcome: Outcome
    public let stepCount: Int
    /// How many times a step was held back for a pending approval.
    public let pauses: Int
    /// Where a stopped presentation stopped; nil for a completed one.
    public let reached: Reached?

    public init(outcome: Outcome, stepCount: Int, pauses: Int, reached: Reached? = nil) {
        self.outcome = outcome
        self.stepCount = stepCount
        self.pauses = pauses
        self.reached = reached
    }

    public var completed: Bool { outcome == .completed }

    /// The tool result, and the trace's `present.finish` text:
    /// `completed: spoke all N steps` or `stopped during step k of N (reason)`,
    /// plus `, paused once for an approval` when a pause happened.
    ///
    /// After a barge-in the CLI discards whatever the tool returns (verified
    /// 2026-09-28, CLI 2.1.274: the interrupt makes it synthesize its own
    /// error result and end the turn), so the barge-in and continuation
    /// strings reach the trace but not the agent. Since natter#211 the agent
    /// learns how far it got from a note on the user's next turn, built from
    /// `reached` (NatterComposition's `AgentNote`).
    public var text: String {
        var text: String
        switch outcome {
        case .completed:
            text = "completed: spoke all \(stepCount) steps"
        case .stopped(let step, let reason):
            text = "stopped during step \(step) of \(stepCount) (\(Self.phrase(reason, step: step)))"
        }
        switch pauses {
        case 0: break
        case 1: text += ", paused once for an approval"
        default: text += ", paused \(pauses) times for approvals"
        }
        return text
    }

    private static func phrase(_ reason: PresentationStopReason, step: Int) -> String {
        switch reason {
        case .bargeIn: return "barge-in"
        case .continuation: return "continuation"
        case .turnEnded: return "turn ended"
        case .sessionEnded: return "session ended"
        case .timedOut: return "timed out"
        case .stepNotSpoken: return "step \(step) could not be spoken"
        }
    }
}

/// See the top of this file for the rules.
public struct PresentationScheduler: Sendable {
    private struct Active: Sendable {
        let script: PresentationScript
        /// The turn epoch at start; every enqueue re-checks it.
        let epoch: Int
        let deadline: Date
        /// The id of each enqueued step, by 0-based index.
        var ids: [SpeechID] = []
        /// Steps whose audio has started.
        var started = 0
        /// Steps heard to the end.
        var heard = 0
        /// The next step is due but held for a pending approval.
        var holding = false
        var pauses = 0
        /// The last display command this presentation fired.
        var lastDisplay: DisplayCommand?

        var stepCount: Int { script.steps.count }
    }

    private var active: Active?

    public init() {}

    public var isActive: Bool { active != nil }
    /// A step is held for a pending approval: the host's cue to send
    /// `.recheck` once approvals may have changed.
    public var isHolding: Bool { active?.holding ?? false }

    public mutating func handle(_ input: PresentationInput, facts: PresentationFacts) -> [PresentationEffect] {
        switch input {
        case .start(let script):
            guard active == nil else { return [.refused("already presenting")] }
            if let problem = script.validationError { return [.refused(problem.message)] }
            active = Active(
                script: script, epoch: facts.turnEpoch,
                deadline: facts.now.addingTimeInterval(PresentationLimits.wallClockCap))
            return [.began(stepCount: script.steps.count)] + enqueueNextStep(facts)

        case .stepStarted(let id):
            guard var current = active, let index = current.ids.firstIndex(of: id) else { return [] }
            current.started = max(current.started, index + 1)
            let display = Self.newDisplay(
                current.script.displayCommand(forStep: index), after: current.lastDisplay)
            if let display { current.lastDisplay = display }
            active = current
            let started = PresentationEffect.stepStarted(
                step: index + 1, of: current.stepCount, display: display)
            return [started] + enqueueNextStep(facts)

        case .stepEnded(let id, let cancelled):
            guard var current = active, let index = current.ids.firstIndex(of: id) else { return [] }
            // A cancelled end means the epoch moved under the step — a barge-in
            // the host did not report first. It still ends the presentation.
            if cancelled { return finish(.stopped(duringStep: index + 1, reason: .bargeIn)) }
            current.heard = max(current.heard, index + 1)
            active = current
            if index == current.stepCount - 1 { return finish(.completed) }
            return []

        case .stepDropped(let id):
            guard let current = active, let index = current.ids.firstIndex(of: id) else { return [] }
            return finish(.stopped(duringStep: index + 1, reason: .stepNotSpoken))

        case .recheck:
            guard let current = active else { return [] }
            if facts.now >= current.deadline {
                return finish(.stopped(duringStep: current.heard + 1, reason: .timedOut))
            }
            guard current.holding else { return [] }
            return enqueueNextStep(facts)

        case .ended(let reason):
            guard let current = active else { return [] }
            return finish(.stopped(duringStep: current.heard + 1, reason: reason))
        }
    }

    /// Enqueues the next step if it is due — at start, or once the step before
    /// it has started playing — and if the facts allow it.
    private mutating func enqueueNextStep(_ facts: PresentationFacts) -> [PresentationEffect] {
        guard var current = active else { return [] }
        let next = current.ids.count
        guard next < current.stepCount, current.started == next else { return [] }
        // The epoch double-check: the turn this presentation belongs to must
        // still be the live one, and its speech not cancelled. The pipeline
        // would drop a stale step anyway; finishing here says why.
        guard facts.inTurn, facts.turnEpoch == current.epoch, facts.speechEpoch == current.epoch else {
            return finish(.stopped(duringStep: current.heard + 1, reason: .turnEnded))
        }
        // INV-PRESENT-no-step-enqueued-during-approval: see docs/invariants/INV-PRESENT-no-step-enqueued-during-approval.md
        // A due step waits while any ask is pending; it goes out once none is.
        if facts.approvalsPending {
            guard !current.holding else { return [] }
            current.holding = true
            current.pauses += 1
            active = current
            return [.paused(beforeStep: next + 1, of: current.stepCount)]
        }
        var effects: [PresentationEffect] = []
        if current.holding {
            current.holding = false
            effects.append(.resumed(step: next + 1, of: current.stepCount))
        }
        let id = SpeechID()
        current.ids.append(id)
        active = current
        effects.append(.enqueue(step: next + 1, text: current.script.steps[next].say, id: id))
        return effects
    }

    /// The command to fire for a step, or nil when it has none or it repeats
    /// `last` — the same file and the same lines, `nil` lines included.
    static func newDisplay(_ command: DisplayCommand?, after last: DisplayCommand?) -> DisplayCommand? {
        guard let command, command != last else { return nil }
        return command
    }

    private mutating func finish(_ outcome: PresentationResult.Outcome) -> [PresentationEffect] {
        guard let current = active else { return [] }
        active = nil
        var reached: PresentationResult.Reached?
        if case .stopped(let step, _) = outcome, current.script.steps.indices.contains(step - 1) {
            reached = .init(
                step: step, started: current.started >= step, say: current.script.steps[step - 1].say)
        }
        return [.finish(PresentationResult(
            outcome: outcome, stepCount: current.stepCount, pauses: current.pauses, reached: reached))]
    }
}
