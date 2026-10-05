import Foundation
import NatterAgent
import Synchronization

/// An `AgentHarness` whose every event comes from the script, not from a reply
/// table — the replay counterpart of `ScriptedHarness` (plan §3 PR 3.1).
///
/// Two differences, both in service of a reproducible decision trace:
///
/// - `send` answers with nothing. `ScriptedHarness` yields a turn's events from
///   inside `send`, which is convenient for a one-turn test but makes the
///   agent's timing a function of the engine's; a replay needs `clde ready` at
///   11.98 s because that is when it happened.
/// - `emit` is `async` and returns once the engine's harness pump has turned
///   the event into an engine event, so "the agent said X, then the tick fired"
///   is an ordering and not a race. See `UptakeChannel`.
public final class ReplayHarness: AgentHarness {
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
    private let channel = UptakeChannel<HarnessEvent>()
    private let state = Mutex(State())

    public init() {
        let channel = self.channel
        events = AsyncStream<HarnessEvent>(unfolding: {
            // The channel only throws what `finish(throwing:)` was given, and
            // this one is never given anything: a dead agent is the `.died`
            // event, not a broken stream.
            try? await channel.take()
        })
    }

    /// One scripted event. Returns once the engine has taken it off the stream.
    public func emit(_ event: HarnessEvent) async {
        await channel.emit(event)
    }

    public var sent: [String] { state.withLock { $0.sent } }
    /// natter's notes on each `send`, parallel to `sent` (natter#211).
    public var sentNotes: [[String]] { state.withLock { $0.sentNotes } }
    public var responses: [Response] { state.withLock { $0.responses } }
    public var interruptCount: Int { state.withLock { $0.interrupts } }
    public var shutdownCount: Int { state.withLock { $0.shutdowns } }

    public func send(_ text: String, notes: [String]) {
        state.withLock {
            $0.sent.append(text)
            $0.sentNotes.append(notes)
        }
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
        channel.finish()
    }
}
