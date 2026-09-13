# NatterUtterance

> Verified against source: 2026-09-13, commit cf544c7, by Claude (PR 8.4)

## Purpose

`UtteranceAssembler` — accumulate/take/continuation-restore over the
recognizer's volatile and final text, and the dedup/backchannel
classification that decides whether a fragment is content, an echo, or a
filler word. Moved from `SpeechChatCore`'s `DedupTests.swift`-pinned
characterization surface into its own module in PR 3.2; the backchannel set
and normalisation are what `NatterClient.VoiceClient`'s interception order
(`INV-INTERCEPT-order`) consults.

## Public surface

`UtteranceAssembler`.

## What it must never depend on

Only the three shared leaves (`architecture/modules.json`). It has no
dependency on `NatterAudio`/`NatterVoiceGate` — text accumulation and energy
gating are deliberately separate concerns that `NatterClient.VoiceClient`
composes.

## Events it emits

None directly.

## Tests that cover it

`Tests/NatterUtteranceTests`: `DedupTests` (normalisation, the backchannel
set, all pure and static), `UtteranceAssemblerTests`
(accumulate/takeUtterance/continuation-restore).

## Open hazards

`INV-INTERCEPT-order` (carded against `NatterClient/VoiceClient.swift`)
depends on this module's backchannel classifier; see
`docs/invariants/INDEX.md`.
