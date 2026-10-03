# NatterSpeech

> Verified against source: 2026-09-26, commit da55fa4, by Claude (natter#191)

## Purpose

Text-to-speech and speech-recognition backends, plus the two-stage TTS
pipeline that pumps text into audio: `SpeechPipeline` (sentences →
synthesize → wavs → play, two stages so the next sentence synthesizes while
the current one plays; moved from `ChatEngine.startPipeline` in PR 4.2),
`Synthesizer` implementations (`LocalTTS`'s Kokoro/Qwen backends via a venv,
`AppleSynthesizer`, `NullSynthesizer` for headless runs), `SpeechSource`
implementations (`SpeechAnalyzerSource`, `NullSpeechSource`), `TTSWorker`
(concurrency around the local-model process), and `SentenceChunker`. Since
natter#191 the pipeline also times every sentence it synthesizes and plays
(`SpeechTiming`: generation seconds and outcome; the audio's length and how
long it played), measured on the `EngineClock` it is handed. The voice a
timing names is the one spoken: each `Synthesizer` resolves a default (nil)
request itself (`resolvedVoice`), since on the Apple engine nil means
whichever voice is best installed today. This
module has no `AudioBackend` — `NatterAudio` is a sibling client leaf, not a
dependency — so playback and wav→buffer conversion reach `SpeechPipeline`
as caller-supplied closures.

## Public surface

`SpeechPipeline`, `SpeechTiming`, `Synthesizer`, `LocalTTS`, `AppleSynthesizer`,
`NullSynthesizer`, `SpeechSource`, `SpeechAnalyzerSource`,
`NullSpeechSource`, `TTSEngine`, `TTSWorker`, `SpeechRequest`,
`SentenceChunker`, `LocalVoiceProvisioner`, `VenvSetup`.

## What it must never depend on

Only the three shared leaves (`architecture/modules.json`) — deliberately
NOT `NatterAudio`, per the caller-supplied-closure design above.

## Events it emits

No typed `EventKind`; `.spokenStart`/`.spokenEnd` are events the CALLER
raises once `onSpokenStart`/`onSpokenEnd` fire, not something this module
records itself. The same holds for timing: `onTiming` hands the caller a
`SpeechTiming` per synthesis and per playback, which `VoiceSession` records
as `tts.synth`/`tts.play` (natter#191). A sentence's synthesis report fires
before its `onSpokenStart`, and its playback report before its `onSpokenEnd`
(pinned by `SpeechPipelineTimingTests`).

## Tests that cover it

`Tests/NatterSpeechTests`: `NullSynthesizerOutputTests` (writes a decodable
silent WAV), `SentenceChunkerTests`, `TTSWorkerConcurrencyTests` (a dead
worker fails every pending waiter, not just the newest), and since natter#191
`SpeechPipelineTests.swift`, which runs both stages over a stub synthesizer
and a stub `play` on a `ManualClock`: `SpeechPipelineTimingTests` (the
reported durations, lengths, outcomes and resolved voices, and their order
among the hooks) and
`SpeechPipelineEpochTests` (`INV-EPOCH-double-check`, directly: a barge-in
inside the conversion window). `NatterReplayTests/ReplayScenarioTests/
speechBargeIn` covers the same pipeline end to end, including the timing
reaching the recorder.

## Open hazards

Carded in `docs/invariants/`: `INV-EPOCH-double-check`
(`SpeechPipeline`'s `Stages.playBack` since natter#191; `start` before), now
verified directly. The card records why its previous test could not fail for
it. See `docs/invariants/INDEX.md`.
