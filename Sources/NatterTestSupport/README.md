# NatterTestSupport

> Verified against source: 2026-09-26, commit 112a19e, by Claude (natter#182); natter#211 note added 2026-10-03 over 99ca1f0 by Claude (`sentNotes`)

## Purpose

Fakes and replay machinery shared by more than one test target — the one
library `architecture/modules.json`'s check lets a test target depend on
freely (`testSupport`) but that NO product target may import. Holds the
scripted stand-ins for every backend protocol (`ScriptedHarness`,
`ScriptedSpeechSource`, `ScriptedAudioBackend`, `ScriptedSynthesizer`),
`RecordingCuePlayer`, `Fixtures` (loads a test target's own `Fixtures/`
resource directory), `GoldenFile` (the golden-comparison helper every
replay/wire-golden test uses, with `NATTER_UPDATE_GOLDENS=1` to regenerate),
and the replay machinery: `ReplayScript`/`ReplayInput`/`ReplayHarness`,
`LegacyTraceParser` (the FULL legacy-log converter — reconstructs a whole
`ReplayScript`, unlike `NatterTrace.LegacyConverter`'s minimal
prose-to-JSONL-only converter), `DecisionTrace` (the decision vocabulary
`scripts/diff-decisions.sh` mirrors), `TraceInvariants`, and `UptakeChannel`.

*As implemented 2026-09-26 (natter#182):* `TraceInvariants` has four rules:
`sendHasACause`, `noThinkCueAfterTurnDone`, `playStartEndAlternate` and
`everyAskResolvedOnce`. The last one is the rule security checklist question 5
had cited before it existed: every `perm ASK` closed exactly once, by an
auto-allow, a person's answer, a withdrawal or a deny-all with the right count.
Its tests are in `ReplayMachineryTests` (the violations one is `.security`).
`StopRefusesParkedAskTests` runs it over a real stopped session.

*Added 2026-10-03 (natter#211):* `ScriptedHarness` and `ReplayHarness`
implement `send(_:notes:)` and record natter's notes in `sentNotes`,
parallel to `sent`, which stays the user's words alone.

## Public surface

`ScriptedHarness`, `ScriptedSpeechSource`, `ScriptedAudioBackend`,
`ScriptedSynthesizer`, `RecordingCuePlayer`, `Fixtures`, `GoldenFile`,
`ReplayScript`, `ReplayInput`, `ReplayHarnessEvent`, `ReplayControl`,
`ReplayPermissionAsk`, `ReplayHarness`, `LegacyTraceParser`, `DecisionTrace`,
`TraceInvariants`, `UptakeChannel`.

## What it must never depend on

The three shared leaves plus `NatterAgent`, `NatterSpeech`, `NatterCues`,
`NatterAudio` (`architecture/modules.json`) — needed so its fakes can conform
to the protocols they stand in for. `NatterAudio` (for `ScriptedAudioBackend`'s
`AudioBackend` conformance) was imported from PR 3.1 on but declared only on
2026-09-22, after Swift Build, which links each test target on its own, failed
to link `NatterUtteranceTests` over it; `scripts/check-architecture.py` has
checked every package import against the declared dependencies since the same
change. No PRODUCT target may depend on it at all; only test targets may, and
`<Module>Tests` may depend only on `<Module>`, this module, and its own
`testExtra` entry in `modules.json`.

## Events it emits

None; `TraceInvariants` reads events rather than producing them.

## Tests that cover it

No dedicated `NatterTestSupportTests` target — it is exercised indirectly
by every test target that uses its fakes (all of `NatterCompositionTests`,
`NatterReplayTests`, and most module test targets' scripted-backend tests).

## Open hazards

None carded; this module is test infrastructure, not production behaviour.
