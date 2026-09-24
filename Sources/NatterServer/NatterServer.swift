/// Server side. `SessionServer`, a synchronous `final class`: owns
/// `[ConversationID: ConversationState]` and runs the reducer, the
/// `AgentHarness` factory, the subscriber table with per-subscriber cursors, a
/// bounded `ReplayBuffer` per conversation, snapshot generation, `LeaseTable`
/// (audio lease; roles later), routing of `ClientMessage`s, and rejection of
/// `via: .voice` decisions from non-holders or `capturedWhileSpeaking`. No UI,
/// no audio, no AppKit — a future `natterd` is this plus a listener.
///
/// *Corrected 2026-09-24:* this comment used to say `actor SessionServer` and
/// "the persistence hookup". Neither is true (verified in `SessionServer.swift`,
/// 2026-09-24). It is a `final class`; point 1 of that file's header says why
/// (ADR 0003 keeps `handle` await-free). And nothing in this module imports
/// `NatterPersistence`: the app's `ChatStore` persists conversations.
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
