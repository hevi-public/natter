// Moved from `SpeechChatCore/ApprovalNarrator.swift` in PR 5.1 (plan §3 Phase
// 5), body unchanged; `actor` -> `public actor` and `public` on the two
// methods because the race itself stays in `ChatEngine.narrate` — the
// engine-side comment records why it is unstructured, and hazard R2 in
// `docs/invariants/INDEX.md` is about exactly this shape.

/// Delivers whichever of two racers answers first, exactly once, so the loser
/// can be abandoned rather than awaited.
///
/// `withTaskGroup` cannot do this: a group awaits every child before it
/// returns, so a deadline built from one only bounds anything if the loser
/// honours cancellation promptly. Verified with a standalone repro of that
/// shape — a child ignoring cancellation turned a 0.8s deadline into a 4.0s
/// wait, which is exactly the slow case the deadline exists for.
public actor FirstAnswer {
    /// nil = still racing. .some(x) = settled on x, including .some(nil).
    private var settled: String??
    private var waiter: CheckedContinuation<String?, Never>?

    public init() {}

    /// First caller wins; later ones are dropped.
    public func offer(_ value: String?) {
        guard settled == nil else { return }
        settled = .some(value)
        if let waiter {
            self.waiter = nil
            waiter.resume(returning: value)
        }
    }

    /// Call once. Returns immediately if a racer already answered.
    public func value() async -> String? {
        if let settled { return settled }
        return await withCheckedContinuation { self.waiter = $0 }
    }
}
