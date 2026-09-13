# NatterVoiceGate

> Verified against source: 2026-09-13, commit 7b19347, by Claude Fable 5.1 (PR 3.4)

## Purpose

The client's decision logic for two related but distinct gates: `VoiceGate`
(the energy/text endpoint arbiter — percentile-based threshold
recalibration, `currentVoiceThreshold`'s mode selection, and the gated-flush
decision's four reasons) and `MicGatePolicy` (push-to-talk/toggle arming
plus the barge-in-off mute tail, moved verbatim out of `ChatEngine` in PR
3.5). Both are pure value types: every reducer takes `now` explicitly, so
none of this needs a clock seam to test.

## Public surface

`VoiceGate`, `MicGatePolicy`.

## What it must never depend on

Only the three shared leaves (`architecture/modules.json`). It is a sibling
of `NatterAudio`/`NatterUtterance`/`NatterSpeech`/`NatterCues` under
`NatterClient`, not a dependency of any of them.

## Events it emits

No typed `EventKind`; `MicGatePolicy.refresh` returns `.log(String)`
actions (3 literal call sites) the caller forwards to the recorder as
`.raw` (`mic MUTED`/`mic unmuted`).

## Tests that cover it

`Tests/NatterVoiceGateTests`: `MicGatePolicyTests` (the gating table, mute-tail
expiry, `answerExpected`'s no-tail rule), `VoiceGateTests` (percentile,
`recalibrateVoiceThreshold`'s ≥60-samples rule, the endpoint arbiter's four
text-idle × voice-quiet/overruled combinations, the gated-flush decision's
four reasons).

## Open hazards

Carded in `docs/invariants/`: `INV-MICGATE-single-writer`
(`MicGatePolicy.refresh`). See `docs/invariants/INDEX.md`.
