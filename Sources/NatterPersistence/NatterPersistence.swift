/// Server side. `ConversationStore` (per-conversation JSON + index, debounced
/// atomic writes, one-time migration from `conversations.json`),
/// `PermissionRuleStore` (the disk half of `ToolPermissionStore.swift`),
/// `PreferencesStore`; the shared `JSONFileStore<T>` helper; in-memory
/// conformers. Records are built from NatterProtocol types, which deletes
/// `ConversationConfigSnapshot`.
///
/// Empty on purpose: the target exists so the dependency graph is enforced
/// before any code moves in (plan Phase 0.2).
public enum NatterPersistenceModule {
    public static let version = 1
}
