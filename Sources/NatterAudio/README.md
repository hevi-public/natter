# NatterAudio

> Verified against source: 2026-09-13, commit cf544c7, by Claude (PR 8.4)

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

## Tests that cover it

`Tests/NatterAudioTests`: `NullAudioBackendPlaybackTests` (`honoursEpochBump`
— play returns within one step once the epoch moves on),
`ConvertWavToBufferTests`, `MeanAbsLevelTests`.

## Open hazards

None carded directly against this module; its epoch contract is exercised
from `NatterSpeech`'s side by `INV-EPOCH-double-check`.
