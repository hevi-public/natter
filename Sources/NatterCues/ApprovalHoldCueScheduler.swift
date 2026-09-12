import Foundation

/// "Still waiting on you" as a pure state machine (plan §1.1, PR 1.3).
///
/// Moved out of `ChatEngine` with its reasoning intact: the three durations now
/// live in `CueTimings`, the schedule in the three properties below, and the
/// decision in `tick(now:inputs:)`. Unlike the thinking ladder this one IS
/// armed by calls (`rearm` / `restartLeadIn` / `reset`) rather than re-derived,
/// and deliberately so — exactly one collection (`pendingApprovals`) feeds it,
/// so it can afford a single-writer helper; see `ThinkingCueScheduler`'s
/// `thinkingQuietSince` for the other half of that argument.
public struct ApprovalHoldCueScheduler: Sendable {
    /// When the "still waiting on you" tick may next sound, and when it gives
    /// up. `.distantFuture` = nothing is parked, so the tick loop's check
    /// costs one comparison.
    ///
    /// The cue is bounded rather than endless on purpose: NSSound bypasses the
    /// engine's audio graph, so AEC does NOT cancel it and the recognizer
    /// hears every tick. A prompt the user walked away from would otherwise
    /// feed the energy calibration forever. Past the window the orange card is
    /// still on screen — only the sound gives up.
    ///
    /// The bound is a DURATION, not a tick count, so that retuning the
    /// interval changes only the rhythm. Expressed as a count, halving the
    /// interval would silently halve how long the app waits on the user —
    /// two unrelated things moving together.
    private var nextApprovalHoldCueAt = Date.distantFuture
    private var approvalHoldCueUntil = Date.distantPast
    private var approvalHoldCuesPlayed = 0
    private let timings: CueTimings

    public init(timings: CueTimings = .production) {
        self.timings = timings
    }

    /// One 0.25 s tick. Note what is NOT an input: whether a turn is open. A
    /// parked ask holds the turn open for the whole time the user is being
    /// waited on, so an `inTurn` guard here would silence the cue exactly when
    /// it is needed — which is why the engine's call sits ABOVE its
    /// `guard !speaking, !inTurn`. Pinned by
    /// `ApprovalHoldCueScheduleTests`.
    public mutating func tick(now: Date, inputs: ApprovalHoldInputs) -> [CueAction] {
        guard inputs.hasPendingApprovals, inputs.auditoryCues, !inputs.speaking,
              now >= nextApprovalHoldCueAt, now < approvalHoldCueUntil else { return [] }
        approvalHoldCuesPlayed += 1
        nextApprovalHoldCueAt = now.addingTimeInterval(timings.approvalHoldCueInterval)
        // Traced, so the spacing and the "never over speech" rule are
        // checkable from a recorder slice instead of by ear. Self
        // rate-limiting at one per interval, and it stops with the
        // window — which the last line says outright, so a trace can
        // be read without timing arithmetic.
        let last = nextApprovalHoldCueAt >= approvalHoldCueUntil
        return [
            .play(.approval(.waiting)),
            .log("perm hold cue \(approvalHoldCuesPlayed)\(last ? " (last — window closed)" : "")"),
        ]
    }

    /// A newly-parked ask: fresh lead-in, fresh window, fresh budget. Each ask
    /// is its own unanswered question, so the count restarts with it.
    ///
    /// The host calls this whenever `pendingApprovals` changes and something is
    /// still parked, and `reset()` when nothing is — that split keeps
    /// `rearmApprovalHoldCue` the single writer it has always been.
    public mutating func rearm(now: Date) {
        approvalHoldCuesPlayed = 0
        nextApprovalHoldCueAt = now.addingTimeInterval(timings.approvalHoldCueLeadIn)
        approvalHoldCueUntil = now.addingTimeInterval(timings.approvalHoldCueWindow)
    }

    /// Anything spoken while an ask is parked pushes the next ping out by one
    /// lead-in — the window and the count are untouched, because the ask is the
    /// same ask. `speaking` flaps per SENTENCE, so the tick's `!speaking` check
    /// alone would let a ping land in an inter-sentence gap of the very
    /// announcement it is meant to be waiting behind; sentences are queued
    /// ~10 ms apart, so the lead-in clears them comfortably.
    public mutating func restartLeadIn(at now: Date) {
        nextApprovalHoldCueAt = now.addingTimeInterval(timings.approvalHoldCueLeadIn)
    }

    /// Nothing is parked any more (or the engine is stopping): disarm. The
    /// sentinels are what make the tick's check one comparison.
    public mutating func reset() {
        approvalHoldCuesPlayed = 0
        nextApprovalHoldCueAt = .distantFuture
        approvalHoldCueUntil = .distantPast
    }
}

/// Exactly the engine facts the hold-cue block read, and nothing else.
public struct ApprovalHoldInputs: Sendable {
    /// `!pendingApprovals.isEmpty`.
    public var hasPendingApprovals: Bool
    /// `ChatEngine.config.auditoryCues`.
    public var auditoryCues: Bool
    /// `ChatEngine.speaking` — never a ping over the app's own voice.
    public var speaking: Bool

    public init(hasPendingApprovals: Bool, auditoryCues: Bool, speaking: Bool) {
        self.hasPendingApprovals = hasPendingApprovals
        self.auditoryCues = auditoryCues
        self.speaking = speaking
    }
}
