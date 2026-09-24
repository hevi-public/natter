# NatterApp

> Verified against source: 2026-09-24, commit 452277e, by Claude (natter#166)

## Purpose

The SwiftUI app (macOS), bundled as `dist/Natter.app` by `make-app.sh`. Since
PR 8.1 every type it used to reach through `SpeechChatCore`'s façade is
imported from the module that declares it: `NatterProtocol` (wire types),
`NatterClient` (`ClientViewState`, `ConversationViewModel`,
`ClientAudioConfig`, `EngineLifecycleCoordinator`), `NatterApprovals`
(`PermissionRuleStore`, `ApprovalResolved`), `NatterAgent` (`ChatTitler`),
`NatterComposition` (`VoiceSession`, `ChatConfig`, `EngineFinalState`,
`InProcessComposition`). `AppModel` is the app's own state machine —
776 → 661 lines once `EngineLifecycleCoordinator` (PR 7.1) took the FIFO
lifecycle chain out of it entirely, and it now holds no lifecycle state of
its own. `EventLoopWaker.swift` is issue #31/#32's medicine: a watchdog
thread that can post events onto a frozen main run loop, which is why
warnings are NOT treated as errors for this target alone — three remain
there on purpose, in code that reasons about what may run off the main
actor mid-freeze.

## Public surface

Not a library — nothing here is `public`. The internally-significant types:
`AppModel`, `ChatStore` extension (mapping a persisted record onto
`ChatConfig`, using `ModelCatalog` and `TTSEngine`), `AppPreferences`,
`ModelCatalog`, `EventLoopWaker`, `KeyMonitor`, plus the view hierarchy
(`ChatView`, `TranscriptView` — composing `TranscriptViewKit`'s shared
modifier stack since PR 7.3 — `ApprovalCardView`, `ConversationSidebarView`,
`SettingsSheet`, `ControlsBar`, `QuickConfigBar`, `StatusCapsule`,
`StemControl`, `ChatTitleHeader`, `EmptyConversationView`).

## What it must never depend on

`NatterComposition`, `NatterProtocol`, `NatterClient`, `NatterApprovals`,
`NatterAgent`, `NatterSpeech`, `NatterPersistence`, `TranscriptViewKit`
(`architecture/modules.json`). It is one of only two targets allowed
`unsafeFlags` (the Info.plist embedding for TCC prompts) and the only
non-`Natter*`-named target required to be Swift 6 regardless (the naming
glob catches it anyway).

## Events it emits

None directly; it is the top of the app-layer stack, holding the composed
`VoiceSession` and reading its recorder, not writing to it itself.

## Tests that cover it

`Tests/NatterCompositionTests`: `AppModelApprovalRecordingTests` (the
`AppModel` half of approval recording — this is the one test target allowed
to depend on an executable, `modules.json`'s `testExtra`),
`AppPreferencesAudioTests`, `LegacyRecordMeaningTests` (both in
`AppSnapshotTests.swift`, which has no suite of that name).

## Open hazards

None carded yet against this module specifically; several ledger rows
tagged `(app)` in `docs/invariants/INDEX.md`'s "to be carded" table
(N1, N3, R2, R3, R4, R6, R7, G6/H10, G7) name behaviour that lives here and
has not been carded.
