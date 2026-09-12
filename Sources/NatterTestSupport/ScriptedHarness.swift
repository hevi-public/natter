import Foundation
import NatterAgent
import Synchronization

/// An `AgentHarness` that answers every `send` with a scripted list of events
/// and records every control call, so an engine can be driven end to end with
/// no `claude` process. Generic over the event type for the same reason the
/// protocol is: the event vocabulary is still the Claude adapter's until
/// PR 2.2 (`ScriptedAgentHarness` replaying `[HarnessEvent]` replaces this).
///
/// `reply` is called on the sending thread and its events are yielded at
/// once, in order; a test wanting to interleave (an approval ask that parks
/// until `respond`) yields later ones itself with `emit`.
public final class ScriptedHarness<Event: Sendable>: AgentHarness {
    public struct Response: Sendable, Equatable {
        public let requestID: String
        public let allow: Bool
        public let message: String?
    }

    private struct State {
        var sent: [String] = []
        var responses: [Response] = []
        var interrupts = 0
        var shutdowns = 0
    }

    public let events: AsyncStream<Event>
    private let builder: AsyncStream<Event>.Continuation
    private let reply: @Sendable (_ text: String, _ turnIndex: Int) -> [Event]
    private let state = Mutex(State())

    /// `onLaunch` is yielded before anything is sent (an init event arriving
    /// at spawn time); `reply(text, turnIndex)` produces the events for the
    /// n-th `send` (0-based).
    public init(
        onLaunch: [Event] = [],
        reply: @escaping @Sendable (_ text: String, _ turnIndex: Int) -> [Event]
    ) {
        (events, builder) = AsyncStream<Event>.makeStream()
        self.reply = reply
        for event in onLaunch { builder.yield(event) }
    }

    /// Yields one event out of band — for asks that park until answered.
    public func emit(_ event: Event) {
        builder.yield(event)
    }

    /// Everything `send` has been given, in order.
    public var sent: [String] { state.withLock { $0.sent } }
    public var responses: [Response] { state.withLock { $0.responses } }
    public var interruptCount: Int { state.withLock { $0.interrupts } }
    public var shutdownCount: Int { state.withLock { $0.shutdowns } }

    public func send(_ text: String) {
        let index = state.withLock { state -> Int in
            state.sent.append(text)
            return state.sent.count - 1
        }
        for event in reply(text, index) { builder.yield(event) }
    }

    public func respond(permission requestID: String, allow: Bool, message: String?) {
        state.withLock {
            $0.responses.append(Response(requestID: requestID, allow: allow, message: message))
        }
    }

    public func interrupt() {
        state.withLock { $0.interrupts += 1 }
    }

    public func shutdown() {
        state.withLock { $0.shutdowns += 1 }
        builder.finish()
    }
}
