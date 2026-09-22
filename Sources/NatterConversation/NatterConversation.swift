/// Server side. `ConversationState` plus the pure
/// `ConversationReducer.reduce(&state, event, now) -> [Effect]`: the turn state
/// machine, `TranscriptLog`, approval hosting, notices and tool activity.
/// Hosted by `SessionServer` (no separate actor in v1 — ADR 0009).
///
/// Since PR 5.3 (plan §3 Phase 5.3):
///   - `TranscriptLog.swift` — moved from `SpeechChatCore/UIBridge.swift` with
///     the H7 no-observer rule and its reasoning.
///   - `ConversationState.swift` — the transcript, the turn in flight
///     (`inTurn`, `turnEpoch`, the two sentence counters, `replyStarted`, the
///     two current turn ids, `replyTurnIDs`, `pendingInterruptAcks`), the hosted
///     `ApprovalQueue`, and the harness's own facts (`claudeSessionID`,
///     `activeModel`); plus the transcript operations `markReplyStarted`,
///     `appendReplyText`, `markAssistantTurnComplete`, `appendNotice`,
///     `withdrawExchange` (one assistant row per content block since natter#103).
///   - `ConversationReducer.swift` — `ConversationEvent`, `ConversationEffect`
///     and the reduce: every claude case of the engine's event loop, the server
///     halves of send / barge-in / continuation, and the approval delegations.
///
/// Still owed here (plan §1.1, §D.2): the exchange queue (`[Exchange]`, `phase`
/// replacing `inTurn`, `ExchangeID` replacing the epoch comparison), harness
/// lifecycle and relaunch-with-resume, artifacts, auto-title, and
/// `ConversationConfig`. They arrive with `SessionServer` in 6.1, where there is
/// something plural for them to be about.
public enum NatterConversationModule {
    public static let version = 1
}
