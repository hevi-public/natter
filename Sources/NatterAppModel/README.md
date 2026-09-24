# NatterAppModel

> Verified against source: 2026-09-24, branch `claude/natter-app-model` (ADR 0016), by Claude

## Purpose

The app's own state machine, with no UI framework in it. `AppModel` owns:

- the conversation list and the one live `VoiceSession` for the selected
  conversation;
- the per-device preferences (ADR 0011);
- the standing permission rules;
- titling;
- the engine lifecycle, delegated to `NatterClient.EngineLifecycleCoordinator`.

Also here: `ChatStore.swift`'s mapping between a persisted record and a
`ChatConfig`, `AppPreferences`/`PreferencesStore`, and `ModelCatalog`.

It was part of the `NatterApp` executable until ADR 0016 moved it, verbatim
apart from access levels, so that `NatterHost` (ADR 0015) can host the same
model the SwiftUI app does.

**Hooks** (`AppModelHooks.swift`). The two pieces of AppKit/MediaPlayer
machinery `AppModel` drives are handed in:

- `StemControlling`: the AirPods stem.
- `EventLoopWaking`: the freeze family's rescue path.

Both default to no-ops, which is what a process without an AppKit event loop
wants. `backends` chooses the devices every engine is built over: `.live`, or
`.headless` for `NatterHost --headless`.

## Public surface

- `AppModel`:
  - its `@Published` state (`conversations`, `selectedConversationID`,
    `engine`, `viewModel`, `config`, `preferences`, `titlingInFlight`,
    `isRenamingChat`) and `permissions`;
  - lifecycle: `start`, `stop`, `shutdownForTermination`, `flushStoreNow`,
    `stopAncillary`, `noteWakerReceived`;
  - config: `apply`, `setBargeIn`, `toggleBargeIn`, `setMicMode`,
    `applyToSelectedChat`, `effectiveConfig`, `currentBargeIn`;
  - approvals: `decide`, `revokeAlwaysAllow`;
  - conversations: `newConversation`, `select`, `rename`, `delete`,
    `regenerateTitle`, `isTitling`, `selectedConversation`,
    `sortedConversations`.
- `StemControlling`, `EventLoopWaking`.
- `AppPreferences`, `ModelCatalog`.
- The `Conversation`/`TitleSource`/`ConversationConfigSnapshot` typealiases.

## What it must never depend on

Its edges (`architecture/modules.json`): `NatterSupport`, `NatterProtocol`,
`NatterComposition`, `NatterClient`, `NatterApprovals`, `NatterAgent`,
`NatterSpeech`, `NatterPersistence`. These are exactly what its files imported
inside `NatterApp`, plus `NatterSupport`.

No SwiftUI, AppKit or MediaPlayer: that is the point of the hooks. Like
`NatterComposition`, only executables and `NatterAppModelTests` may depend on
it (ADR 0016 amends ADR 0012 to say so).

## Events it emits

None directly. The waker's stats reach the engine's flight recorder through
`noteExternal`, as before.

## Tests that cover it

`Tests/NatterAppModelTests`, moved from `NatterCompositionTests` with the code:

- `AppModelApprovalRecordingTests`: every settled ask reaches the real
  `PermissionRuleStore` whichever channel answered it, and `decide` never
  writes the store itself.
- `AppSnapshotTests.swift`: `ModelCatalogTests`, `ConfigSplitTests`,
  `LegacyRecordMeaningTests`, `AppPreferencesAudioTests`.

## Open hazards

None carded against this module. The `(app)` rows of
`docs/invariants/INDEX.md`'s "to be carded" table (N1, N3, R2, R3, R4, R6, R7,
G6/H10, G7) describe behaviour that now lives here rather than in `NatterApp`.
