import Foundation

/// PROVISIONAL (plan §3 PR 0.6; finalised in PR 2.2 as `AgentHarness` +
/// `HarnessSession` with a harness-neutral `HarnessEvent`). For now it is the
/// surface `ClaudeStream` already has, lifted into a protocol so the engine
/// can be built over a scripted harness: the event vocabulary is a primary
/// associated type because today's events still carry Claude-specific
/// payloads (`PermissionAsk`) that live in SpeechChatCore and move to
/// NatterProtocol in PR 2.1. Control methods are synchronous and
/// non-throwing so the engine's `handle(_:)` and `stopInternal()` keep their
/// zero awaits (G2/G3, docs/actor-refactor-spec.md Part C).
public protocol AgentHarness<Event>: AnyObject, Sendable {
    associatedtype Event: Sendable

    /// Everything the agent says, in order; finishes when the agent dies.
    var events: AsyncStream<Event> { get }

    /// One user turn.
    func send(_ text: String)

    /// Answers a parked tool-permission request. `message` is the denial text
    /// the model sees; ignored when `allow` is true.
    func respond(permission requestID: String, allow: Bool, message: String?)

    /// Asks the agent to stop generating the current turn.
    func interrupt()

    /// Ends the session; `events` finishes some time after.
    func shutdown()
}

extension AgentHarness {
    /// `ClaudeStream.respond`'s `message: String? = nil` default, which a
    /// protocol requirement cannot carry; the engine's allow sites call this.
    public func respond(permission requestID: String, allow: Bool) {
        respond(permission: requestID, allow: allow, message: nil)
    }
}
