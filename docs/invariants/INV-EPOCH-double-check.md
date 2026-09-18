---
id: INV-EPOCH-double-check
title: The TTS playback pipeline re-checks the epoch after wav conversion, not only before it, so a barge-in mid-conversion cannot restart a cancelled sentence
status: enforced
incident: audited race — a barge-in landing during the file-read-plus-resample window between a synthesis result and playback previously let a cancelled sentence start playing anyway
enforced_in: NatterSpeech/SpeechPipeline.swift#start(synthesizer:epoch:playbackFormat:convert:play:onSpokenStart:onSpokenEnd:)
verified_by: NatterReplayTests/ReplayScenarioTests/speechBargeIn
last_verified: 2026-09-18 by test run (local)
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

## The replay rule that sits beside it (natter#49, 2026-09-18)

`AudioBackend.play` returns a `PlaybackOutcome` since natter#49's fourth
commit, and one of its three cases — `.dropped` — makes the pipeline play the
SAME buffer a second time. That is a new way for a sentence to restart, so it
is bounded by this invariant rather than sitting outside it:

- `.interrupted` means `isCurrent()` went false: the epoch moved, somebody
  asked for this sentence to stop. It is NEVER replayed. A replay here is
  precisely the audited race above, arriving by a new route — the user barges
  in, and the sentence they cancelled starts again from the top.
- `.dropped` means the epoch never moved and no frame rendered: nobody
  cancelled anything, the graph purged the buffer (an
  `AVAudioEngineConfigurationChange` does exactly this, which is the owner's
  AirPods repro). Only this case is replayed, only once, and the epoch is
  re-checked twice more first — before the drop is even reported, and again
  after the bounded wait for the graph, because that wait is real time and the
  reason for the middle check above is that real time is when barge-ins land.

`onSpokenEnd`'s `cancelled` flag gained a second source with it: a sentence
whose replay also dropped is reported `cancelled: true`. The meaning is
unchanged — "the user did not hear this to completion" — and that is what
keeps a silent sentence out of the heard-reply accounting, and out of what
natter#17 will tell the agent was said aloud.

The replay is also bounded in a second way, which matters for this invariant
because every replay is a sentence starting over: after three sentences are
lost in a row the pipeline stops replaying for the rest of the session
(`SpeechPipeline.consecutiveDropsBeforeReplayDisabled`, recorded once as
`audio.replayDisabled`). So even a drop detector that is wrong about
everything can restart at most three sentences, and never the same one twice.

Pinned by `NatterSpeechTests/SpeechPipelineDropReplayTests`: "a barge-in
mid-sentence is never replayed — it would restart the sentence the user just
cancelled", and "a drop whose epoch has already moved is reported as a
cancellation, not as a drop".

`ReplayScenarioTests.speechBargeIn` is an integration-level golden: it
drives a real `VoiceSession` (over null backends) through a reply with an
in-flight sentence and a barge-in, and pins that the sentence is cancelled
rather than heard. `SpeechPipeline` has no narrower unit test of its own
yet — the gap between what this test proves end to end and a direct test of
the double-check itself is worth naming rather than hiding.
