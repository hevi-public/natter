import Foundation
import NatterAgent
import Synchronization

/// An `AgentHarness` that answers every `send` with a scripted list of
/// `HarnessEvent`s and records every control call, so an engine can be driven
/// end to end with no `claude` process. Concrete since PR 2.2, when the
/// protocol's event type became `HarnessEvent` (it was generic only because
/// `PermissionAsk` lived in SpeechChatCore).
///
/// `reply` is called on the sending thread and its events are yielded at
/// once, in order; a test wanting to interleave (an approval ask that parks
/// until `respond`) yields later ones itself with `emit`.
public final class ScriptedHarness: AgentHarness {
    public struct Response: Sendable, Equatable {
        public let requestID: String
        public let allow: Bool
        public let message: String?
    }

    private struct State {
        var sent: [String] = []
        var sentNotes: [[String]] = []
        var responses: [Response] = []
        var interrupts = 0
        var shutdowns = 0
    }

    public let events: AsyncStream<HarnessEvent>
    private let builder: AsyncStream<HarnessEvent>.Continuation
    private let reply: @Sendable (_ text: String, _ turnIndex: Int) -> [HarnessEvent]
    private let state = Mutex(State())

    /// `onLaunch` is yielded before anything is sent (an init event arriving
    /// at spawn time); `reply(text, turnIndex)` produces the events for the
    /// n-th `send` (0-based).
    public init(
        onLaunch: [HarnessEvent] = [],
        reply: @escaping @Sendable (_ text: String, _ turnIndex: Int) -> [HarnessEvent]
    ) {
        (events, builder) = AsyncStream<HarnessEvent>.makeStream()
        self.reply = reply
        for event in onLaunch { builder.yield(event) }
    }

    /// Yields one event out of band — for asks that park until answered.
    public func emit(_ event: HarnessEvent) {
        builder.yield(event)
    }

    /// Everything `send` has been given, in order.
    public var sent: [String] { state.withLock { $0.sent } }
    /// natter's notes on each `send`, parallel to `sent`: `sentNotes[i]` went
    /// ahead of `sent[i]` (natter#211). `sent` stays the user's words alone.
    public var sentNotes: [[String]] { state.withLock { $0.sentNotes } }
    public var responses: [Response] { state.withLock { $0.responses } }
    public var interruptCount: Int { state.withLock { $0.interrupts } }
    public var shutdownCount: Int { state.withLock { $0.shutdowns } }

    public func send(_ text: String, notes: [String]) {
        let index = state.withLock { state -> Int in
            state.sent.append(text)
            state.sentNotes.append(notes)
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
