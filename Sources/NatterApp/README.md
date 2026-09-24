# NatterApp

> Verified against source: 2026-09-24, branch `claude/natter-app-model`, by Claude (ADR 0016)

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

*Since ADR 0016 (2026-09-24):* `AppModel`, the `ChatStore` mapping,
`AppPreferences`/`PreferencesStore` and `ModelCatalog` live in the
`NatterAppModel` library, so `NatterHost` can host the same model. What is
left here is SwiftUI and the two pieces of AppKit/MediaPlayer machinery the
model drives but may not import: `StemControl` (`StemControlling`) and
`EventLoopWaker` (`EventLoopWaking`), handed to `AppModel` at its one
construction site in `NatterApp.swift`.

## Public surface

Not a library — nothing here is `public`. The internally-significant types:
`EventLoopWaker`, `StemControl`, `KeyMonitor`, plus the view hierarchy
(`ChatView`, `TranscriptView` — composing `TranscriptViewKit`'s shared
modifier stack since PR 7.3 — `ApprovalCardView`, `ConversationSidebarView`,
`SettingsSheet`, `ControlsBar`, `QuickConfigBar`, `StatusCapsule`,
`ChatTitleHeader`, `EmptyConversationView`). `AppModel` and the rest of the
app's state machine are `NatterAppModel`'s since ADR 0016.

## What it must never depend on

`NatterComposition`, `NatterProtocol`, `NatterClient`, `NatterApprovals`,
`NatterAgent`, `NatterSpeech`, `NatterPersistence`, `TranscriptViewKit`,
`NatterAppModel` (`architecture/modules.json`). It is one of only two targets allowed
`unsafeFlags` (the Info.plist embedding for TCC prompts) and the only
non-`Natter*`-named target required to be Swift 6 regardless (the naming
glob catches it anyway).

## Events it emits

None directly; it is the top of the app-layer stack, holding the composed
`VoiceSession` and reading its recorder, not writing to it itself.

## Tests that cover it

Nothing tests the views directly. What used to be tested here through
`@testable import NatterApp` — `AppModelApprovalRecordingTests`,
`AppPreferencesAudioTests`, `LegacyRecordMeaningTests`, `ModelCatalogTests`,
`ConfigSplitTests` — moved to `Tests/NatterAppModelTests` with `AppModel`
(ADR 0016), and no test target depends on this executable any more.
`scripts/verify-layout-loop.sh` still covers `TranscriptViewKit`'s shared
modifier stack through `LayoutLoopProbe`.

## Open hazards

None carded yet against this module specifically; several ledger rows
tagged `(app)` in `docs/invariants/INDEX.md`'s "to be carded" table
(N1, N3, R2, R3, R4, R6, R7, G6/H10, G7) name behaviour that lives here and
has not been carded.
