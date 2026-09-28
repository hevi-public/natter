# NatterSpeech

> Verified against source: 2026-09-13, commit cf544c7, by Claude (PR 8.4); pipeline-signal notes added 2026-09-28 over cf07dcc by Claude (natter#204 phase A)

## Purpose

Text-to-speech and speech-recognition backends, plus the two-stage TTS
pipeline that pumps text into audio: `SpeechPipeline` (sentences →
synthesize → wavs → play, two stages so the next sentence synthesizes while
the current one plays; moved from `ChatEngine.startPipeline` in PR 4.2),
`Synthesizer` implementations (`LocalTTS`'s Kokoro/Qwen backends via a venv,
`AppleSynthesizer`, `NullSynthesizer` for headless runs), `SpeechSource`
implementations (`SpeechAnalyzerSource`, `NullSpeechSource`), `TTSWorker`
(concurrency around the local-model process), and `SentenceChunker`. This
module has no `AudioBackend` — `NatterAudio` is a sibling client leaf, not a
dependency — so playback and wav→buffer conversion reach `SpeechPipeline`
as caller-supplied closures.

## Public surface

`SpeechPipeline`, `Synthesizer`, `LocalTTS`, `AppleSynthesizer`,
`NullSynthesizer`, `SpeechSource`, `SpeechAnalyzerSource`,
`NullSpeechSource`, `TTSEngine`, `TTSWorker`, `SpeechRequest`,
`SentenceChunker`, `LocalVoiceProvisioner`, `VenvSetup`.

## What it must never depend on

Only the three shared leaves (`architecture/modules.json`) — deliberately
NOT `NatterAudio`, per the caller-supplied-closure design above.

## Events it emits

No typed `EventKind`; `.spokenStart`/`.spokenEnd` are events the CALLER
raises once `onSpokenStart`/`onSpokenEnd` fire, not something this module
records itself.

*Added 2026-09-28 (natter#204):* every `SpeechRequest` carries a `SpeechID`
(defined in NatterProtocol, generated when the caller names none), and the
three callbacks carry it back: `onSpokenStart(id)`, `onSpokenEnd(id,
cancelled, type)`, and a new `onSpeechDropped(id)`, which fires at each of
the five places the pipeline used to `continue` silently — a stale epoch
before synthesis, after synthesis and at both playback checks, a synthesis
failure, and a conversion failure. A request that enters a stage ends in
exactly one of `onSpokenEnd` or `onSpeechDropped`, except at teardown, when
the caller cancels the stage tasks itself. The presentation scheduler
(`NatterDisplay`) is the consumer that needed this: it waits for one
particular step's start and end, and a step that never plays must not leave
it waiting.

## Tests that cover it

`Tests/NatterSpeechTests`: `NullSynthesizerOutputTests` (writes a decodable
silent WAV), `SentenceChunkerTests`, `TTSWorkerConcurrencyTests` (a dead
worker fails every pending waiter, not just the newest). `SpeechPipeline`
itself has no dedicated unit test yet — its epoch double-check
(`INV-EPOCH-double-check`) is exercised end to end by
`NatterReplayTests/ReplayScenarioTests/speechBargeIn` instead.

*Added 2026-09-28 (natter#204):* `SpeechPipelineSignalTests` is now that
dedicated test. It drives the real pipeline over stand-in synthesis,
conversion and playback closures and reaches each dropped path in turn,
including the double-check itself (an epoch bump inside the conversion).

## Open hazards

Carded in `docs/invariants/`: `INV-EPOCH-double-check`
(`SpeechPipeline.start`), verified only at the integration level — see the
card for why. See `docs/invariants/INDEX.md`.
