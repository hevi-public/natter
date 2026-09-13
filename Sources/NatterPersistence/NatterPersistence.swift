/// Server side. `ConversationStore` (per-conversation JSON + index, debounced
/// atomic writes, one-time migration from `conversations.json`),
/// `PermissionRuleStore` (the disk half of `ToolPermissionStore.swift`),
/// `PreferencesStore`; the shared `JSONFileStore<T>` helper; in-memory
/// conformers. Records are built from NatterProtocol types, which deletes
/// `ConversationConfigSnapshot`.
///
/// What is here since PR 7.4: `JSONFileStore<T>` (`JSONFileStore.swift`) — the
/// load/debounce/atomic-write behaviour `ChatStore`, `PreferencesStore` and
/// `PermissionRuleStore` each carried a copy of, with the encoder settings pinned
/// by a byte-level golden — and the persisted conversation record
/// (`ConversationRecord.swift`). `ConversationStore`'s per-conversation files and
/// the one-time migration off `conversations.json` are still owed, at PR 8.3; the
/// path this type's callers use comes from `NatterSupport.AppSupportLocator`,
/// which is the single owner of the folder and of the three file overrides.
public enum NatterPersistenceModule {
    public static let version = 1
}
