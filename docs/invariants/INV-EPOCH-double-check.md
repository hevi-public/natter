---
id: INV-EPOCH-double-check
title: The TTS playback pipeline re-checks the epoch after wav conversion, not only before it, so a barge-in mid-conversion cannot restart a cancelled sentence
status: enforced
incident: audited race — a barge-in landing during the file-read-plus-resample window between a synthesis result and playback previously let a cancelled sentence start playing anyway
enforced_in: NatterSpeech/SpeechPipeline.swift#playBack(_:)
verified_by: NatterSpeechTests/SpeechPipelineEpochTests/bargeInDuringConversion
last_verified: 2026-09-26 by test run (local), after natter#191 moved the playback loop into `Stages.playBack`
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
previously disabled continuations wrongly. Since natter#191 that comparison is
made once into a `cancelled` constant and handed to both the `tts.play` timing
report and `onSpokenEnd`, so the two cannot disagree about one sentence.

Where the code lives: the playback loop was a closure inside
`SpeechPipeline.start` until natter#191 (2026-09-26) moved each stage into a
method of a private `Stages` struct so timing could be added to both loops
without growing `start`. The three checks moved unchanged, into
`Stages.playBack(_:)`.

`ReplayScenarioTests.speechBargeIn` is an integration-level golden: it
drives a real `VoiceSession` (over null backends) through a reply with an
in-flight sentence and a barge-in, and pins that the sentence is cancelled
rather than heard.

**`verified_by` changed on 2026-09-26 (natter#191), because the old test did
not verify this.** Mutation-checked that day: with the middle `guard` deleted,
`ReplayScenarioTests.speechBargeIn` still passed, 3 runs out of 3. Its
barge-in lands while the sentence is *playing*, never inside the conversion
window, so it pins `onSpokenEnd`'s `cancelled` flag (the paragraph above) and
not the double-check the card is named for. Until then the card had been
`enforced` on a test that could not fail for its property.
`SpeechPipelineEpochTests.bargeInDuringConversion` bumps the epoch from inside
`convert` itself and expects no `onSpokenStart`. Deleting the middle check
fails it, which is what makes it the test this card names. `speechBargeIn`
still covers the end-to-end half and stays as it is.
