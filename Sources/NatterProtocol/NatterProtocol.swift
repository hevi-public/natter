/// The wire. Foundation-only, `Codable & Sendable` value types: IDs,
/// `ClientEnvelope`/`ServerEnvelope`, `ClientMessage`/`ServerMessage`,
/// `ConversationConfig`, `TranscriptEntry`,
/// `ApprovalRequest`/`ApprovalResolved`, `Artifact`, `LeaseGrant`,
/// `ConversationSnapshot`; the
/// `ClientTransport`/`ServerConnection`/`ServerListener` protocols and
/// `InProcessLink` (two `AsyncStream`s through the JSON codec, so a non-wire-
/// safe type fails today). An iOS client imports only this plus the client
/// leaves.
///
/// Empty on purpose: the target exists so the dependency graph is enforced
/// before any code moves in (plan Phase 0.2).
public enum NatterProtocolModule {
    public static let version = 1
}
