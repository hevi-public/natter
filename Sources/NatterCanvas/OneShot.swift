import Foundation

/// A value delivered once, awaited with a timeout. WebKit's completion
/// handlers arrive on the main queue, so everything here is main-actor.
///
/// Waiting must suspend (`await`), never pump `RunLoop.main`: pumping from
/// inside a main-actor job deadlocks WebKit (spike check 6, 2026-09-29).
/// A completion that never comes (a hung page) is what the timeout is for;
/// `callAsyncJavaScript`'s own async form cannot be timed out. Cancelling
/// the waiting task also ends the wait, with the fallback (since 2026-10-09,
/// natter#220: a test's `.timeLimit` only cancels, `OneShotTests`).
/// `fire` is the one place a continuation is resumed, so the value, the
/// timer and a cancellation race safely: the first one wins.
@MainActor
final class OneShot<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, Never>?
    private var early: Value?
    private var done = false
    private var timer: Task<Void, Never>?

    /// True while a `wait` is suspended, for tests.
    var isWaiting: Bool { continuation != nil }

    func fire(_ value: Value) {
        guard !done else { return }
        if let continuation {
            done = true
            self.continuation = nil
            timer?.cancel()
            continuation.resume(returning: value)
        } else if early == nil {
            early = value
        }
    }

    func wait(timeout: Duration, fallback: Value) async -> Value {
        if let early {
            done = true
            return early
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                // Cancelled before this point, the handler's hop may have
                // found no continuation yet; don't rely on its ordering.
                if Task.isCancelled { return fire(fallback) }
                timer = Task { [weak self] in
                    try? await Task.sleep(for: timeout)
                    self?.fire(fallback)
                }
            }
        } onCancel: {
            // Runs on the cancelling thread, so it hops to the main actor.
            Task { @MainActor [weak self] in self?.fire(fallback) }
        }
    }
}
