# NatterPersistence

> Verified against source: 2026-09-22, commit f0c491c, by Claude (natter#103)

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

## Open hazards

None carded yet against this module.
