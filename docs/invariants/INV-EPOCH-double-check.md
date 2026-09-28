---
id: INV-EPOCH-double-check
title: The TTS playback pipeline re-checks the epoch after wav conversion, not only before it, so a barge-in mid-conversion cannot restart a cancelled sentence
status: enforced
incident: audited race — a barge-in landing during the file-read-plus-resample window between a synthesis result and playback previously let a cancelled sentence start playing anyway
enforced_in: NatterSpeech/SpeechPipeline.swift#start(synthesizer:epoch:playbackFormat:convert:play:onSpokenStart:onSpokenEnd:onSpeechDropped:)
verified_by: NatterReplayTests/ReplayScenarioTests/speechBargeIn
last_verified: 2026-09-28 by test run (local), natter#204
---
## Why

`SpeechPipeline`'s playback stage checks `wavEpoch == epoch.current()` THREE
times for one sentence: once before starting the wav→buffer conversion, once
immediately after it (the conversion is a file read plus a resample, and
that takes real time — a barge-in landing in that exact window has already
stopped the player, and playing here would audibly restart the very
sentence the user just cancelled), and once per 100 ms step inside `play`
itself (`AudioBackend.play`'s own contract, `NullAudioBackendTests
.honoursEpochBump`). Skipping the middle check is the race: the epoch
compares equal before conversion, bumps during it, and nothing stops the
buffer from playing anyway.

`onSpokenEnd`'s `cancelled` flag is derived from the SAME comparison after
`play` returns (`wavEpoch != epoch.current()`), which is what keeps a
barged-in sentence from counting as "heard to completion" — a bug that
previously disabled continuations wrongly.

`ReplayScenarioTests.speechBargeIn` is an integration-level golden: it
drives a real `VoiceSession` (over null backends) through a reply with an
in-flight sentence and a barge-in, and pins that the sentence is cancelled
rather than heard. `SpeechPipeline` has no narrower unit test of its own
yet — the gap between what this test proves end to end and a direct test of
the double-check itself is worth naming rather than hiding.

*Added 2026-09-28 (natter#204):* the gap above is now narrower. Since
natter#204 a request the pipeline lets go is reported (`onSpeechDropped`)
instead of vanishing, and that made the re-check observable on its own:
`NatterSpeechTests/SpeechPipelineSignalTests/staleAfterConversionIsDropped`
bumps the epoch inside the conversion closure and shows the line is dropped
at the re-check and never started. It is the direct test this card lacked;
`verified_by` still names the end-to-end golden, because that is the one
that proves a barge-in, not a stand-in, is what trips it. The re-check
itself did not change — only what happens at its `continue`.
