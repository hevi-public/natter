import Foundation
import Synchronization

/// Cancels a running tick stream. Idempotent.
public struct TickHandle: Sendable {
    private let onCancel: @Sendable () -> Void

    public init(onCancel: @escaping @Sendable () -> Void) {
        self.onCancel = onCancel
    }

    public func cancel() {
        onCancel()
    }
}

/// Produces the engine's periodic tick. `onTick` receives the instant the
/// tick was produced so the consumer can measure producer-to-consumer
/// latency; it may be called from any thread.
public protocol TickSource: Sendable {
    func start(interval: TimeInterval, onTick: @escaping @Sendable (Date) -> Void) -> TickHandle
}

/// The production tick source. Moved verbatim from `ChatEngine.startPipeline`
/// (ChatEngine.swift:1291–1306 at commit 856405a) in PR 0.4, comment included:
///
/// The tick is the engine's spine (endpointing, gated flush, watchdog,
/// heartbeat). Every hosted form of it froze in the field: a
/// cooperative-pool Task starved under load, and a main-queue GCD
/// timer went silent 12-54s in an unbundled GUI app whose runloop
/// wakeups get SUPPRESSED until real user input arrives (the freezes
/// ended exactly at the user's keypresses). So: a dedicated raw
/// thread — immune to task scheduling, GCD, and timer coalescing —
/// that emits the tick AND force-wakes the main runloop, delivering
/// the same wake a keypress would. The produced timestamp lets the
/// handler measure producer-to-consumer latency directly.
///
/// The check-sleep-emit order is kept: cancelling mid-sleep lets at most one
/// more tick out, which the engine's generation guard drops as it always did.
public struct ThreadTickSource: TickSource {
    public init() {}

    public func start(interval: TimeInterval, onTick: @escaping @Sendable (Date) -> Void) -> TickHandle {
        let alive = Mutex(true)
        let thread = Thread {
            while alive.withLock({ $0 }) {
                Thread.sleep(forTimeInterval: interval)
                onTick(Date())
                // (A CFRunLoopWakeUp(main) poke lived here briefly — proven
                // ineffective against unbundled event-wakeup suppression;
                // the app parks on the EVENT port, which only a real or
                // posted NSEvent wakes. That waker lives in the app layer.
                // This raw ticker thread stays regardless: it is the tick
                // SOURCE, immune to pool and timer starvation.)
            }
        }
        thread.name = "ChatEngine.ticker"
        thread.qualityOfService = .userInteractive
        thread.start()
        return TickHandle { alive.withLock { $0 = false } }
    }
}

/// A tick source a test fires by hand, usually with `clock.now` from a
/// `ManualClock` so the produced stamp and the consumer's clock agree.
public final class ManualTickSource: TickSource {
    private struct Listener {
        let id: UUID
        let onTick: @Sendable (Date) -> Void
    }
    private let listeners = Mutex<[Listener]>([])

    public init() {}

    /// Interval is recorded for inspection but never waited on.
    public func start(interval: TimeInterval, onTick: @escaping @Sendable (Date) -> Void) -> TickHandle {
        let id = UUID()
        listeners.withLock { $0.append(Listener(id: id, onTick: onTick)) }
        return TickHandle { [weak self] in
            self?.listeners.withLock { $0.removeAll { $0.id == id } }
        }
    }

    /// Delivers one tick, stamped `at`, to every live listener.
    public func fire(at date: Date) {
        let current = listeners.withLock { $0 }
        for listener in current { listener.onTick(date) }
    }

    public var listenerCount: Int {
        listeners.withLock { $0.count }
    }
}
