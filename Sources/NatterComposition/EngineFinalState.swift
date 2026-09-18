import Foundation
import NatterProtocol

// What is left of the legacy target's `UIBridge.swift`. `UISnapshot` and
// `EngineViewModel` became `NatterClient.ClientViewState`/`ConversationViewModel` in
// PR 6.2 (plan §1.1; §B.7 is the mapping table) and `TranscriptLog` became
// NatterConversation's in 5.3; the two `public typealias`es that kept the old
// spellings alive went with `SpeechChatCore` in PR 8.1, so every call site names the
// declaring module now.
//
// `EngineFinalState` is not a client type and not a server one: it is the HOST's own
// answer to "what was true when you stopped", which is why it lives here beside
// `VoiceSession`. §B.7 deletes it outright ("the server is the authority on the
// transcript and session id, so nothing needs to be harvested from a dying engine —
// there is no dying engine") and 6.3/7.1 did not, because `AppModel` still swaps a
// session per conversation and still consumes it. What deletes it is the client
// subscribing to a conversation instead of being rebuilt. Since 6.3 its `transcript`
// is the CLIENT's view of the conversation and its `claudeSessionID` the SERVER's —
// see `VoiceSession.stop()` for why those two come from different halves.

// MARK: - EngineFinalState

/// Authoritative last state of a session, returned by `stop()`, computed on
/// the actor BEFORE teardown clears anything. Session swaps and terminal saves
/// MUST consume this rather than the view-model mirror (which is one MainActor
/// drain behind by design).
public struct EngineFinalState: Sendable {
    /// The status at the moment stop() was called (pre-teardown) — the
    /// authoritative "was it running" input for restart decisions.
    public let status: ChatStatus
    public let transcript: [ChatTurn]
    public let claudeSessionID: String?
    public let pendingSpeechText: String?
}
