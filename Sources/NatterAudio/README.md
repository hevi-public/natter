# NatterAudio

> Verified against source: 2026-12-15, commit 7331ec8 (plus this branch's ducking change), by Claude

## Purpose

The audio graph: `AVAudioBackend` (the real `AVAudioEngine` wrapper — mic
tap, playback, epoch-gated waiting) and `NullAudioBackend` (PR 0.6's
headless stand-in, so a Mac with no microphone or speakers can still run
`natter chat --headless` and every replay test). `AudioBackend` is the
protocol both implement; `MicGateReading` and `AudioGraphReport` are the
small value types the graph reports back through.

## Public surface

`AudioBackend`, `AVAudioBackend`, `NullAudioBackend`, `MicGateReading`,
`AudioGraphReport`.

## What it must never depend on

Only the three shared leaves (`architecture/modules.json`). It is a sibling
of `NatterSpeech`, not a dependency of it — `NatterSpeech.SpeechPipeline`
takes playback and wav-conversion as caller-supplied closures precisely so
it does not need to import this module (see `NatterSpeech/README.md`).

## Events it emits

None directly; `AudioBackend.play`'s epoch-gated wait is what
`NatterSpeech.SpeechPipeline`'s epoch double-check
(`INV-EPOCH-double-check`) depends on.

## Voice processing and ducking

When echo cancellation is on, `AVAudioBackend.configure` turns on Apple's
voice processing on the input node. By default that also ducks every other
app's audio output for as long as the engine runs. Reported 2026-12-15: with
voice chat running, all other sound went roughly half as loud. So, right
after voice processing is enabled, `configure` sets
`voiceProcessingOtherAudioDuckingConfiguration` to `duckingLevel: .min`,
`enableAdvancedDucking: false`. Echo cancellation is unchanged.

What was rejected: turning voice processing off. Without it the engine has
to ignore the mic while it speaks, which loses barge-in.

Not verified (2026-12-15): `.min` is Apple's lowest ducking level. It is
documented as minimal ducking, not as none, so some ducking may remain. The
same report said the microphone also got quieter. That is probably voice
processing's own gain control and noise suppression, which this change does
not touch. If it still matters, `isVoiceProcessingAGCEnabled` is the next
setting to try, after checking barge-in still works with it.
No test covers this: it needs real audio hardware.

## Tests that cover it

`Tests/NatterAudioTests`: `NullAudioBackendPlaybackTests` (`honoursEpochBump`
— play returns within one step once the epoch moves on),
`ConvertWavToBufferTests`, `MeanAbsLevelTests`.

## Open hazards

None carded directly against this module; its epoch contract is exercised
from `NatterSpeech`'s side by `INV-EPOCH-double-check`.
