/// Server side. `actor SessionServer`: owns `[ConversationID:
/// ConversationState]` and runs the reducer, the `AgentHarness` factory, the
/// subscriber table with per-subscriber cursors, a bounded `ReplayBuffer` per
/// conversation, snapshot generation, `LeaseTable` (audio lease; roles later),
/// routing of `ClientMessage`s, rejection of `via: .voice` decisions from
/// non-holders or `capturedWhileSpeaking`, and the persistence hookup. No UI,
/// no audio, no AppKit — a future `natterd` is this plus a listener.
///
/// *As implemented 2026-09-17:* the idempotency cache (`MessageID → Ack`) was
/// removed as unreachable — see `SessionServer.swift`'s header and
/// `README.md`.
///
/// Empty on purpose: the target exists so the dependency graph is enforced
/// before any code moves in (plan Phase 0.2).
public enum NatterServerModule {
    public static let version = 1
}
