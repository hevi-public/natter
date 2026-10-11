# NatterPersistence

> Verified against source: 2026-09-22, commit f0c491c, by Claude (natter#103); natter#243/#245 note added and restamped 2026-10-09 over 72a1d02 by Claude (turns carry `origin` and `createdAt`; no source change)

## Purpose

`JSONFileStore<T>`, the one abstraction behind every JSON file this app
writes: debounced saves that coalesce N scheduled writes into one, an atomic
write that leaves no partial or temp file behind, and a missing or corrupt
file both yielding `nil` plus a diagnostic rather than a crash. Since PR 7.4
this module also owns the persisted conversation record — `Conversation`,
`ConversationConfigRecord`, `TitleSource`, `PersistedAudioKeys` — and
`ChatStore`, the wrapper `NatterApp` reads and writes conversations through.
Extracted from `SpeechChatApp` (PR 7.4, plan §1.1) because `NatterApprovals`
needed the same `JSONFileStore<PermissionRuleFile>` machinery for its rule
store and the split plan asked for was "the persistence mechanism in one
place, the rules beside the approval logic that uses them".

*As implemented 2026-10-09 (natter#243, natter#245):* no source in this module changed. `Conversation.turns` is `[ChatTurn]`, and `ChatTurn` gained two optional fields (`origin` on a user turn, `createdAt` on every turn) that are absent from the file when nil, so `conversations.json` as it is today loads with both nil and writes back the same bytes, and a turn that has them writes `"createdAt"` (`.iso8601`, whole seconds, which is the precision a turn's time is kept at) and `"origin"`. An `origin` this build does not know loads as nil: a decode failure inside `[Conversation]` would lose the whole list (`ChatStore.load()` returns `[]`, and the next save overwrites the file), so a newer build's extra value costs the label only. Nothing back-fills the turns saved before; they stay nil.

## Public surface

`JSONFileStore`, `JSONFileLoadDiagnostic`, `ChatStore`, `Conversation`,
`ConversationConfigRecord`, `TitleSource`, `PersistedAudioKeys`.

## What it must never depend on

Only the three shared leaves (`architecture/modules.json`). In particular it
must not depend on `NatterProtocol`'s CLIENT-only or SERVER-only types
beyond what the persisted record needs (`ChatTurn`, `ConversationConfig`) —
it is a leaf both `NatterApprovals` (server-side) and `NatterApp`
(app-layer) depend on, so it cannot take a side either.

## Events it emits

None. Load/save failures surface as `JSONFileLoadDiagnostic` values returned
to the caller, not as recorder lines.

## Tests that cover it

`Tests/NatterPersistenceTests`: `JSONFileStoreAtomicWriteTests`,
`JSONFileStoreDebounceTests` (N scheduled saves cost ONE write),
`JSONFileStoreLoadToleranceTests` (missing/corrupt file behaviour),
`JSONFileStoreEncoderGoldenTests` (byte-level golden pinning the encoder
settings), `ConversationCodableTests`, `ConversationConfigRecordTests`,
`LegacyConversationsFileTests` (pre-ADR-0011 key layout decodes unchanged),
`ConversationTitlingSliceTests` (natter#103: `titlingSlice` joins the first
reply's complete bubbles, skipping notices — which changes the title only for
manual Regenerate Name; the automatic trigger fires on the first sealed
bubble, accepted 2026-09-01, ADR 0014).
`ConversationProvenanceCompatTests` (natter#243, natter#245: the file the owner
has today loads with both fields nil on every turn; a conversation mixing old
rows and new loads each as written and re-encodes to the same bytes, through
`ChatStore` too; a turn's second survives a save and load; an origin from a newer
build costs the label, not the list).

## Open hazards

None carded yet against this module.
