import Foundation
import NatterProtocol

// Moved from `SpeechChatCore/ApprovalNarrator.swift` in PR 5.1 (plan §3 Phase
// 5), body unchanged. The race that uses it moved in beside it in PR 6.3
// (`NarrationRace` below) — plan §1.1 puts "the 0.8 s deadline race" in this
// module, and it is the narrator's own contract rather than anything the host
// decides. Hazard R2 in `docs/invariants/INDEX.md` is about exactly this shape.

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

/// The announcement's bounded wait on the narrator (PR 6.3; `ChatEngine.narrate`
/// before that, and `ChatEngine.swift:2669–2689` before PR 5.1).
///
/// Whatever the narrator has by the deadline — possibly nothing — is what gets
/// spoken. Losing the race is a normal outcome, not a failure: the deterministic
/// template line is a complete announcement on its own (ADR 0010 §1), which is why
/// this returns `String?` and never throws.
public enum NarrationRace {
    /// How long the announcement waits before speaking the deterministic line
    /// instead. Measured warm latency is ~0.3–0.75 s, and the `approvalNeeded` cue
    /// has already sounded at t=0, so this is a pause after a signal rather than
    /// silence. It is a ceiling, not a delay: a phrase that arrives in 300 ms is
    /// spoken at 300 ms.
    public static let deadline: TimeInterval = 0.8

    /// The narrator's phrase, or nil if it did not have one in time.
    public static func phrase(
        for ask: PermissionAsk, with narrator: ApprovalNarrator,
        deadline: TimeInterval = NarrationRace.deadline
    ) async -> String? {
        let race = FirstAnswer()
        // Unstructured on purpose. A task group awaits every child before it
        // returns, so the deadline would only bound anything if the narrator
        // honoured cancellation promptly — measured, a child that does not turns a
        // 0.8 s deadline into a 4.0 s wait. These two are abandoned instead of
        // awaited, so the deadline is the deadline.
        let work = Task { await race.offer(await narrator.phrase(for: ask)) }
        let timer = Task {
            try? await Task.sleep(nanoseconds: UInt64(deadline * 1_000_000_000))
            await race.offer(nil)
        }
        let answer = await race.value()
        // The loser is dropped, not waited on. A narration still generating finishes
        // into a settled race and is discarded; it holds its own session (see
        // `ApprovalNarrator.makeSession`), so it cannot block or pollute the next
        // ask's.
        work.cancel()
        timer.cancel()
        return answer
    }
}
