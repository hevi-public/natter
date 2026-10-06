# NatterPersistence

> Verified against source: 2026-09-22, commit f0c491c, by Claude (natter#103); natter#233 notes added and restamped 2026-10-06 over 3b4d506 by Claude (`CanvasArchive.swift`, and `swift test --filter NatterPersistenceTests` passing; the full `scripts/swift-test-checked.sh` run is in natter#233's PR body)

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

*Added 2026-10-06 (natter#233, ADR 0019 item 5):* `CanvasArchiveStore`,
`CanvasArchiveRecord`, `ArchivedCanvasPanel`, `CanvasArchiveScope` and
`CanvasArchiveLimits` (`CanvasArchive.swift`): the Display window's archived
panels, one `<conversation id>.json` per conversation under
`AppSupportLocator.canvasArchiveDirectory`, written whole and atomically
through `JSONFileStore` and never debounced. A panel is its id, template, title,
`shownAt`, last data and last step. `ArchivedCanvasPanel.persistenceProblem` is
the one rule for what may be kept, used before a write and after a read: a
canvas panel name, a known template that is not `diff`, a title and data and
step within the limits a live panel is held to, and for a `code` panel (natter's
own read of a workspace file) file text, the workspace it was read under, and a
path `ReadScope.DenyList` does not cover under the conversation's CURRENT
private folders (INV-DISPLAY-read-never-wider-than-agent). Each entry decodes
alone, so one bad panel costs one panel. At most 32 panels and 8 MiB per
conversation. The module imports only NatterProtocol (`PanelID`,
`CanvasTemplateName`, `JSONValue`, `ReadScope`, `DisplayLimits`), so no edge
was added. `CanvasArchiveLimits.maxDataBytes(for:)` restates NatterCanvas's
per-template limits because this module may not import it;
`CanvasArchiveLimitsAgreeTests` (in `NatterCompositionTests`) fails if they
drift.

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

*Added 2026-10-06 (natter#233):* `CanvasArchiveStoreRoundTripTests`
(fields and order survive a save and load, one file per conversation, delete,
a missing or corrupt file, one undecodable entry costing only itself),
`CanvasArchiveKeptPanelsTests` (a `diff` template, an unknown template and a bad
panel name, titles, data and step limits, a repeated id, the count cap and the
byte cap) and `CanvasArchiveFileReadsTests` (`.security`: a `code` panel is kept
only while its path is outside the private folders and its workspace is the
conversation's; notices and absolute paths). Each was mutation-checked on
2026-10-06; the table is in the PR body.

## Open hazards

None carded yet against this module.

*Added 2026-10-06 (natter#233):* the archive holds a `show_file` panel's text
as a snapshot, outside the workspace (see `Sources/NatterApp/README.md`'s
natter#233 note and ADR 0019). No file is written for a conversation that has
no archived panel, and nothing sweeps the files of conversations that no longer
exist.
