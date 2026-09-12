/// Server side. `ConversationState` plus the pure
/// `ConversationReducer.reduce(&state, event, now) -> [Effect]`: the exchange
/// queue (input → output pairs), turn state machine, `TranscriptLog`, harness
/// lifecycle and relaunch-with-resume, approval hosting, notices, tool
/// activity, artifacts, auto-title. Hosted by `SessionServer` (no separate
/// actor in v1).
///
/// Empty on purpose: the target exists so the dependency graph is enforced
/// before any code moves in (plan Phase 0.2).
public enum NatterConversationModule {
    public static let version = 1
}
