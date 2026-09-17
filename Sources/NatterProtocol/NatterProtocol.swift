/// The wire. Foundation-only, `Codable & Sendable` value types: IDs,
/// `ClientEnvelope`/`ServerEnvelope`, `ClientMessage`/`ServerMessage`,
/// `ConversationConfig`, `TranscriptEntry`,
/// `ApprovalRequest`/`ApprovalResolved`, `LeaseGrant`,
/// `ConversationSnapshot`; and `SynchronousInProcessLink`/`WireCodec` (the
/// codec is the point — a non-wire-safe type fails today). An iOS client
/// imports only this plus the client leaves.
///
/// *As implemented 2026-09-17:* the async `ClientTransport`/`ServerConnection`/
/// `ServerListener` protocols and their `InProcessLink` conformer were removed
/// as unreachable — see the note at the top of `Transport.swift` and ADR
/// 0003's "As implemented" entry.
///
/// Empty on purpose: the target exists so the dependency graph is enforced
/// before any code moves in (plan Phase 0.2).
public enum NatterProtocolModule {
    public static let version = 1
}
