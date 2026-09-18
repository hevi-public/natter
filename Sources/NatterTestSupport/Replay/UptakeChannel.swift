import Foundation

/// A one-element-at-a-time channel whose PRODUCER learns when the consumer has
/// finished with the element — the piece that makes a replay deterministic
/// without sleeping (plan §3 PR 3.1).
///
/// The problem it solves. `ChatEngine` consumes its recognizer and agent events
/// through detached forwarding pumps:
///
///     for try await result in speechSource.results {
///         eventBuilder.yield(.transcript(text: result.text, isFinal: result.isFinal))
///     }
///
/// With a buffered `AsyncStream` behind `results`, a fake's `emit` returns
/// immediately and the pump forwards the value whenever it next runs. A
/// replayer that emits a transcript and then fires a tick has no idea which of
/// the two reaches the engine first, and a golden decision trace built on that
/// ordering is a coin flip.
///
/// So: `take()` FIRST acknowledges the previously delivered element, then waits
/// for the next one. Since the consumer only calls `take()` again after the
/// loop body has run, `emit(x)` returns only once `x` has been forwarded into
/// the engine's event stream — after which `ChatEngine.drain()` can order
/// everything else behind it. Feed it to `AsyncStream(unfolding:)` /
/// `AsyncThrowingStream(unfolding:)`, which are pull-based and buffer nothing.
///
/// Lock-guarded rather than an actor so `finish()` can be called from the
/// engine's synchronous teardown (`speechSource.stop()`, `harness.shutdown()`),
/// which has no awaits by contract (hazard G3).
public final class UptakeChannel<Element: Sendable>: @unchecked Sendable {
    private struct Queued {
        let element: Element
        let ack: CheckedContinuation<Void, Never>?
    }

    private let lock = NSLock()
    private var queue: [Queued] = []
    /// A consumer parked in `take()` with nothing to hand it.
    private var taker: CheckedContinuation<Element?, any Error>?
    /// The producer of the element the consumer is working on right now. It is
    /// resumed by the NEXT `take()`, which is the whole point of this type.
    private var inFlightAck: CheckedContinuation<Void, Never>?
    private var finished = false
    private var failure: (any Error)?

    public init() {}

    private func claimPreviousAck() -> CheckedContinuation<Void, Never>? {
        lock.lock()
        defer { lock.unlock() }
        let previous = inFlightAck
        inFlightAck = nil
        return previous
    }

    /// Hands over one element and waits until the consumer has finished with
    /// it. Returns immediately once the channel is finished, so a test can
    /// never be wedged by a teardown that raced it.
    public func emit(_ element: Element) async {
        await withCheckedContinuation { (ack: CheckedContinuation<Void, Never>) in
            lock.lock()
            if finished {
                lock.unlock()
                ack.resume()
                return
            }
            if let waiting = taker {
                taker = nil
                inFlightAck = ack
                lock.unlock()
                waiting.resume(returning: element)
                return
            }
            queue.append(Queued(element: element, ack: ack))
            lock.unlock()
        }
    }

    /// The consumer's pull. nil ends the sequence; a thrown error fails it
    /// (what a dead recognizer looks like to the engine).
    public func take() async throws -> Element? {
        // Acknowledge the previous delivery first: the consumer asking for
        // more is the proof that it finished with the last one. In a
        // synchronous helper because `NSLock.lock()` is unavailable from an
        // async context (it would block a cooperative thread) — nothing here
        // suspends while the lock is held.
        claimPreviousAck()?.resume()

        return try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if !queue.isEmpty {
                let next = queue.removeFirst()
                inFlightAck = next.ack
                lock.unlock()
                continuation.resume(returning: next.element)
                return
            }
            if finished {
                let error = failure
                lock.unlock()
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: nil)
                }
                return
            }
            taker = continuation
            lock.unlock()
        }
    }

    /// Ends the sequence — cleanly, or with the error the recognizer died of.
    /// Idempotent, and resumes every producer still waiting for an uptake that
    /// is never coming.
    public func finish(throwing error: (any Error)? = nil) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        failure = error
        let waiting = taker
        taker = nil
        var stranded = queue.compactMap(\.ack)
        queue.removeAll()
        if let inFlightAck {
            stranded.append(inFlightAck)
            self.inFlightAck = nil
        }
        lock.unlock()
        for ack in stranded { ack.resume() }
        if let waiting {
            if let error {
                waiting.resume(throwing: error)
            } else {
                waiting.resume(returning: nil)
            }
        }
    }

    public var isFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return finished
    }
}
