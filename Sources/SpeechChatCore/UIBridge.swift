import Foundation
import NatterClient

// `UISnapshot` and `EngineViewModel` moved to NatterClient in PR 6.2 as
// `ClientViewState` and `ConversationViewModel` (plan §1.1; §B.7 is the mapping
// table). Both names survive as `public typealias`es in ClientReexports.swift,
// so `SpeechChatApp`, `speechtest` and the characterization tests are unchanged.
//
// `TranscriptLog` moved to NatterConversation in PR 5.3 (plan §1.1 puts it on
// the server: the transcript is the conversation's, and §1.3 has the client
// reducing its own copy from sequenced events while keeping the revision
// counters, H7).
//
// What is left here is `EngineFinalState`, which is not a client type: it is the
// engine's own answer to "what was true when you stopped". §B.7 deletes it outright
// ("the server is the authority on the transcript and session id, so nothing needs to
// be harvested from a dying engine — there is no dying engine") and PR 6.3 did not,
// because AppModel still swaps engines per conversation and still consumes it: what
// deletes it is 7.1's lifecycle coordinator, once there are no swaps. Since 6.3 its
// `transcript` is the CLIENT's view of the conversation and its `claudeSessionID` the
// server's — see `ChatEngine.stop()` for why those two come from different halves.

// MARK: - EngineFinalState


/// Authoritative last state of an engine, returned by `stop()`, computed on
/// the actor BEFORE teardown clears anything. Engine swaps and terminal saves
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

// TranscriptLog moved to NatterConversation in PR 5.3 (plan §1.1 puts it on the
// server: the transcript is the conversation's, and §1.3 has the client reducing
// its own copy from sequenced events while keeping the revision counters, H7).
// `UISnapshot` above still carries `[ChatTurn]` plus both revisions, unchanged.
