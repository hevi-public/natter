# NatterTestSupport

> Verified against source: 2026-09-18, by Claude (natter#49, commit 4 of the
> AirPods route-change fix — branch
> `claude/issue-49-audio-dies-on-airpods-route-change`)

## Purpose

Fakes and replay machinery shared by more than one test target — the one
library `architecture/modules.json`'s check lets a test target depend on
freely (`testSupport`) but that NO product target may import. Holds the
scripted stand-ins for every backend protocol (`ScriptedHarness`,
`ScriptedSpeechSource`, `ScriptedAudioBackend` — whose `dropNextPlayback()`
scripts natter#49's purged sentence, so the replay path is testable without
hardware, while an unscripted playback still returns `.playedThrough` and
every golden replay stays byte-identical — `ScriptedSynthesizer`),
`RecordingCuePlayer`, `Fixtures` (loads a test target's own `Fixtures/`
resource directory), `GoldenFile` (the golden-comparison helper every
replay/wire-golden test uses, with `NATTER_UPDATE_GOLDENS=1` to regenerate),
and the replay machinery: `ReplayScript`/`ReplayInput`/`ReplayHarness`,
`LegacyTraceParser` (the FULL legacy-log converter — reconstructs a whole
`ReplayScript`, unlike `NatterTrace.LegacyConverter`'s minimal
prose-to-JSONL-only converter), `DecisionTrace` (the decision vocabulary
`scripts/diff-decisions.sh` mirrors), `TraceInvariants`, and `UptakeChannel`.

## Public surface

`ScriptedHarness`, `ScriptedSpeechSource`, `ScriptedAudioBackend`,
`ScriptedSynthesizer`, `RecordingCuePlayer`, `Fixtures`, `GoldenFile`,
`ReplayScript`, `ReplayInput`, `ReplayHarnessEvent`, `ReplayControl`,
`ReplayPermissionAsk`, `ReplayHarness`, `LegacyTraceParser`, `DecisionTrace`,
`TraceInvariants`, `UptakeChannel`.

## What it must never depend on

The three shared leaves plus `NatterAgent`, `NatterSpeech`, `NatterCues`
(`architecture/modules.json`) — needed so its fakes can conform to the
protocols they stand in for. No PRODUCT target may depend on it at all; only
test targets may, and `<Module>Tests` may depend only on `<Module>`, this
module, and its own `testExtra` entry in `modules.json`.

## Events it emits

None; `TraceInvariants` reads events rather than producing them.

## Tests that cover it

No dedicated `NatterTestSupportTests` target — it is exercised indirectly
by every test target that uses its fakes (all of `NatterCompositionTests`,
`NatterReplayTests`, and most module test targets' scripted-backend tests).

## Open hazards

None carded; this module is test infrastructure, not production behaviour.
