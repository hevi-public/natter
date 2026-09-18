import Foundation

/// How hard a recovery attempt tries: reinstall the tap and restart the
/// existing engine, or throw the graph away and build a new one.
public enum AudioRecoveryStrategy: Sendable, Equatable {
    case restart
    case rebuild
}

// INV-AUDIORECOVERY-single-writer: see
// docs/invariants/INV-AUDIORECOVERY-single-writer.md — one state machine
// decides every recovery attempt, and liveness is judged only by the render
// counters.
/// What to do about audio configuration changes, as a pure state machine:
/// inputs in (`now`, the backend's two render counters), typed actions out,
/// all state private, the caller performs the actions and feeds the outcome
/// back. Same shape as `MicGatePolicy`, and for the same reason — the decision
/// is testable on its own, and nothing here can touch an engine.
///
/// No AVFoundation, no I/O and no clock of its own: every transition is driven
/// by a caller-supplied `now`, so a whole recovery episode runs under a
/// `ManualClock` in no wall time.
///
/// Why this shape rather than attempting from the notification handler: ADR
/// 0014.
public struct AudioRecoveryPolicy: Sendable {
    /// The backend's render counters, read at one instant.
    public struct Counters: Sendable, Equatable {
        public var input: UInt64
        public var output: UInt64

        public init(input: UInt64, output: UInt64) {
            self.input = input
            self.output = output
        }

        /// The two counters as the backend reports them right now.
        public init(reading backend: any AudioBackend) {
            self.init(input: backend.inputRenderCount, output: backend.outputRenderCount)
        }
    }

    public enum Action: Sendable, Equatable {
        /// Perform this strategy now, then report back with `noteAttemptResult`.
        case attempt(AudioRecoveryStrategy, attempt: Int)
        /// Both counters moved after `strategy`: the graph is passing audio again.
        case recovered(AudioRecoveryStrategy, attempt: Int)
        /// The ladder is exhausted. Emitted once per episode.
        case failed(attempts: Int)
    }

    /// What came back from performing an `.attempt`. A normal return proves
    /// nothing (natter#49: the restart returned cleanly and the graph was
    /// dead), so `.succeeded` only means "keep watching the counters".
    public enum AttemptResult: Sendable, Equatable {
        case succeeded
        case threw
    }

    /// Estimates, to be tuned from a real hardware trace.
    public static let settleSeconds: TimeInterval = 0.5
    /// Estimate, to be tuned from a real hardware trace.
    public static let verifySeconds: TimeInterval = 1.5
    /// Estimate, to be tuned from a real hardware trace.
    public static let coolingSeconds: TimeInterval = 3

    /// Cheap rung first, then two full rebuilds: the second rebuild is there
    /// because a handover can land a device that is still settling when the
    /// first one runs.
    public static let ladder: [AudioRecoveryStrategy] = [.restart, .rebuild, .rebuild]

    private enum Phase: Sendable {
        case idle
        /// Waiting out the burst before attempting anything.
        case settling(since: Date, attempt: Int)
        /// An attempt has been made; the counters have to prove it worked.
        case verifying(strategy: AudioRecoveryStrategy, attempt: Int, baseline: Counters, deadline: Date)
        /// Quiet period after the episode ended, keeping the attempt budget.
        case cooling(until: Date, attempt: Int)
    }

    private var phase: Phase = .idle

    public init() {}

    /// The backend reported a configuration change. Never yields an action:
    /// settling first is the whole point, and the attempt is `tick`'s to make.
    public mutating func noteConfigChange(now: Date, counters: Counters) {
        switch phase {
        case .idle:
            phase = .settling(since: now, attempt: 0)
        case .settling(_, let attempt):
            // Burst coalescing: the clock restarts, the budget does not.
            phase = .settling(since: now, attempt: attempt)
        case .verifying(let strategy, let attempt, _, _):
            // A change arriving mid-verification invalidates the counters we
            // were comparing against, not the attempt: re-baseline, wait again.
            phase = .verifying(
                strategy: strategy,
                attempt: attempt,
                baseline: counters,
                deadline: now.addingTimeInterval(Self.verifySeconds)
            )
        case .cooling(_, let attempt):
            phase = .settling(since: now, attempt: attempt)
        }
    }

    /// A sentence was scheduled, the epoch never moved, and no frame of it was
    /// rendered (`PlaybackOutcome.dropped`). Never yields an action, for the
    /// same reason `noteConfigChange` does not: the attempt is `tick`'s.
    ///
    /// This is the hole natter#49's first three commits left open. The render
    /// counters are moved by the mic tap and by the mixer, and both start
    /// moving again the instant the graph is back — so the policy could declare
    /// `.recovered` while the user heard nothing for the rest of the reply. A
    /// drop is the one piece of evidence that is about the sound actually
    /// reaching the user, so it is allowed to contradict the counters:
    ///
    /// - idle: open an episode. Nothing else noticed, and something is wrong.
    /// - verifying: re-baseline, exactly as a configuration change does. The
    ///   counters we were about to accept as proof have just been contradicted,
    ///   so the graph has to prove itself again from HERE.
    /// - cooling: the episode was declared recovered and the verdict was
    ///   wrong — reopen it, keeping the attempt budget, so our own rebuild
    ///   cannot buy a fresh ladder.
    /// - settling: left alone. Unlike a configuration change a drop is not part
    ///   of the notification burst the settle window exists to coalesce, so
    ///   restarting the settle clock here would only postpone the attempt that
    ///   is already coming.
    public mutating func notePlaybackDropped(now: Date, counters: Counters) {
        switch phase {
        case .idle:
            phase = .settling(since: now, attempt: 0)
        case .settling:
            break
        case .verifying(let strategy, let attempt, _, _):
            phase = .verifying(
                strategy: strategy,
                attempt: attempt,
                baseline: counters,
                deadline: now.addingTimeInterval(Self.verifySeconds)
            )
        case .cooling(_, let attempt):
            phase = .settling(since: now, attempt: attempt)
        }
    }

    /// The caller's heartbeat: the only place attempts are decided.
    public mutating func tick(now: Date, counters: Counters) -> [Action] {
        switch phase {
        case .idle:
            return []
        case .settling(let since, let attempt):
            guard now.timeIntervalSince(since) >= Self.settleSeconds else { return [] }
            return begin(attempt: attempt, now: now, counters: counters)
        case .verifying(let strategy, let attempt, let baseline, let deadline):
            if counters.input > baseline.input, counters.output > baseline.output {
                phase = .cooling(until: now.addingTimeInterval(Self.coolingSeconds), attempt: attempt)
                return [.recovered(strategy, attempt: attempt)]
            }
            guard now >= deadline else { return [] }
            return escalate(from: attempt, now: now, counters: counters)
        case .cooling(let until, _):
            if now >= until { phase = .idle }
            return []
        }
    }

    /// The outcome of the `.attempt` the caller just performed. A throw skips
    /// the verification window — there is nothing to verify.
    public mutating func noteAttemptResult(
        _ result: AttemptResult,
        now: Date,
        counters: Counters
    ) -> [Action] {
        guard case .verifying(_, let attempt, _, _) = phase else { return [] }
        switch result {
        case .succeeded:
            return []
        case .threw:
            return escalate(from: attempt, now: now, counters: counters)
        }
    }

    /// Starts `attempt`, or ends the episode when the ladder has run out. A
    /// spent budget produces no second `.failed`: the failure was reported
    /// when the ladder ran out, and the cooling period is what holds the line
    /// afterwards.
    private mutating func begin(attempt: Int, now: Date, counters: Counters) -> [Action] {
        guard attempt < Self.ladder.count else {
            phase = .cooling(until: now.addingTimeInterval(Self.coolingSeconds), attempt: attempt)
            return []
        }
        let strategy = Self.ladder[attempt]
        phase = .verifying(
            strategy: strategy,
            attempt: attempt,
            baseline: counters,
            deadline: now.addingTimeInterval(Self.verifySeconds)
        )
        return [.attempt(strategy, attempt: attempt)]
    }

    /// The rung at `attempt` did not bring the audio back.
    private mutating func escalate(from attempt: Int, now: Date, counters: Counters) -> [Action] {
        let next = attempt + 1
        guard next < Self.ladder.count else {
            phase = .cooling(until: now.addingTimeInterval(Self.coolingSeconds), attempt: next)
            return [.failed(attempts: next)]
        }
        return begin(attempt: next, now: now, counters: counters)
    }
}
