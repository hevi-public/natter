import Foundation
import Synchronization

/// Where recorded events go. Sinks are parameters, never globals (ADR 0006):
/// a test passes an `InMemorySink`, the engine passes what `TraceConfig`
/// resolved. `write` may be called from any thread; `close` is called once.
public protocol TraceSink: Sendable {
    func write(_ event: RecordedEvent)
    func close()
}

/// Collects events for assertions. Order is the order `write` was called in.
public final class InMemorySink: TraceSink {
    private struct State {
        var events: [RecordedEvent] = []
        var closed = false
    }
    private let state = Mutex(State())

    public init() {}

    public var events: [RecordedEvent] {
        state.withLock { $0.events }
    }

    public var isClosed: Bool {
        state.withLock { $0.closed }
    }

    public func write(_ event: RecordedEvent) {
        state.withLock { $0.events.append(event) }
    }

    public func close() {
        state.withLock { $0.closed = true }
    }
}

/// Fan-out: every event to every sink, in the order given.
public struct MultiSink: TraceSink {
    public let sinks: [any TraceSink]

    public init(_ sinks: [any TraceSink]) {
        self.sinks = sinks
    }

    public func write(_ event: RecordedEvent) {
        for sink in sinks { sink.write(event) }
    }

    public func close() {
        for sink in sinks { sink.close() }
    }
}
