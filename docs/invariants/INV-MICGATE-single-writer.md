---
id: INV-MICGATE-single-writer
title: MicGatePolicy.refresh is the single writer of "should the mic gate be open", honouring both independent shut reasons at once
status: enforced
incident: none — design constraint carried over verbatim from ChatEngine in PR 3.5, recorded here so a future edit does not reintroduce a second gate writer
enforced_in: NatterVoiceGate/MicGatePolicy.swift#refresh(pausesMicWhileSpeaking:speaking:now:)
verified_by: NatterVoiceGateTests/MicGatePolicyTests/refreshMutesWhileSpeaking
last_verified: 2026-09-17 by test run (local)
---
## Why

Two independent reasons can hold the mic gate shut — `micArmed` (the user's
push-to-talk/toggle mode) and `speechMuted` (barge-in-off, reply audio
playing, plus its mute tail) — and BOTH have to be honoured together by one
function's decision, not by two call sites each flipping the gate on their
own belief about the other's state. `refresh` is that one function: it takes
`pausesMicWhileSpeaking`/`speaking` as parameters (the engine's own facts,
not owned here) and returns the actions to apply
(`.setGate(open:)`/`.log(String)`), leaving the actual `GateFlag` write to
its one caller.

This type never touches the audio-thread `GateFlag` directly — that stays
the engine's own field and single ground truth — precisely so `refresh`
staying the single point of DECISION does not also require it to become the
single point of audio-thread synchronization, which is a different property
(L3 in the hazard ledger) owned elsewhere.

`refreshMutesWhileSpeaking` exercises the combination directly: barge-in off
while speaking must mute the gate and log the transition, in one call, from
one function.

What no test verifies: the "single writer" half. That `refresh` has exactly
one caller that applies `.setGate(open:)` is a call-site property a unit test
cannot observe; it rests on `enforced_in` and on review, not on `verified_by`
(stated during the review of #130, 2026-09-17, so the gap is explicit rather
than implied).
