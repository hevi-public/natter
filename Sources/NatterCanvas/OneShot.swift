import Foundation

/// A value delivered once, awaited with a timeout. WebKit's completion
/// handlers arrive on the main queue, so everything here is main-actor.
///
/// Waiting must suspend (`await`), never pump `RunLoop.main`: pumping from
/// inside a main-actor job deadlocks WebKit (spike check 6, 2026-09-29).
/// A completion that never comes (a hung page) is what the timeout is for;
/// `callAsyncJavaScript`'s own async form cannot be timed out.
@MainActor
final class OneShot<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, Never>?
    private var early: Value?
    private var done = false
    private var timer: Task<Void, Never>?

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
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            timer = Task { [weak self] in
                try? await Task.sleep(for: timeout)
                self?.fire(fallback)
            }
        }
    }
}
