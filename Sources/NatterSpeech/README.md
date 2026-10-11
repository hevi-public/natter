# NatterSpeech

> Verified against source: 2026-09-26, commit da55fa4, by Claude (natter#191); pipeline-signal notes added 2026-09-28 over cf07dcc by Claude (natter#204 phase A); `SpeechPipeline` sections re-verified 2026-10-03 at the merge of main (0719562) into natter#204's branch by Claude; child-stdin notes added 2026-09-28 over 77750f8 by Claude (ADR 0020, child-stdin writes); `ReplySay` moved here and its notes added 2026-10-11 over 5b7e827 by Claude (natter#251; the type's code unchanged but for `public`, its tests unchanged but for an import)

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

*As implemented 2026-09-28 (ADR 0020):* `TTSWorker` writes requests through
`NatterSupport.ChildStdin`. A request the worker can no longer read, because
it exited or `shutdown()` ran, fails every pending waiter. Before, the write
killed the process with SIGPIPE, or raised after `shutdown()`. It is not
silently dropped. If the worker died before the call, its termination handler
has already drained the queue, so a dropped request's waiter would never be
resumed, and `SpeechPipeline`'s serial synthesis stage would wait on it for
good. The pipeline skips a sentence whose synthesis throws.

*As implemented 2026-10-11 (natter#251):* `ReplySay` (`ReplySay.swift`) moved
here from NatterApp. It is the pure function that takes `<say>…</say>` out of
an assistant reply before it is shown (ADR 0021, part B). NatterApp's README
still has its grammar, under the part B note. It moved so that `natter chat`
can print a reply without its `<say>`s through the same function as the app's
bubble rather than through a copy. The type and its scan are byte for byte what
they were, except that `ReplySay`, `init`, `shown` and `removed` are `public`.
The scan stays `private`.

Why this module and not another (decided 2026-10-11):

- **No new edge.** NatterApp → NatterSpeech and `natter` → NatterSpeech are
  both allowed in `architecture/modules.json`, and both targets already import
  it. Verified 2026-10-11: `ChatStore.swift` and `SettingsSheet.swift` in
  NatterApp, and `Chat.swift`, `TTS.swift` and the STT files in `natter`.
- **ADR 0021 asks for one grammar.** Part A's `SpokenReplyFilter` lives here,
  and the ADR says part B "should reuse this grammar rather than restate it".
  The filter is on `claude/spoken-reply-filter` and is not on this branch's
  base (5b7e827 has no `SpokenReplyFilter.swift`). With both in one module,
  the later issue that makes them one function needs no new import, and it can
  test them against each other in one target.
- **Rejected:**
  - NatterSupport. Its README scopes it to the environment, the clocks and
    the shared primitives, and a reply grammar is none of those.
  - NatterProtocol, which holds wire types.
  - A new text module. It would add two edges and a target for one file, and
    the filter it has to agree with would still be here.

Its tests stayed in `Tests/NatterCompositionTests` (`ReplySayTests.swift` and
`ReplySayAgreementTests.swift`). The only change there is `import NatterSpeech`.
Several suites read the strip and the app's bubble together:
`ReplySayBubbleTests`, the bubble half of `ReplySayStreamingTests`, and
`ReplySayLinkTests`. The generated tests use `SeededGenerator` from the same
target. So moving them would have meant splitting tests that are one
statement each. Leaving them byte for byte is also the evidence that the move
changed nothing.

## Public surface

`SpeechPipeline`, `SpeechTiming`, `Synthesizer`, `LocalTTS`, `AppleSynthesizer`,
`NullSynthesizer`, `SpeechSource`, `SpeechResult`, `SpeechAnalyzerSource`,
`NullSpeechSource`, `TTSEngine`, `TTSWorker`, `SpeechRequest`,
`SentenceChunker`, `LocalVoiceProvisioner`, `VenvSetup`, `NatterSpeechModule`,
`ReplySay` (since natter#251), and the free functions `bestVoice`, `bestFemaleVoice`, `renderToFile`
(Apple TTS) and `ensureMicrophoneAuthorization`, `makeTranscriber` (STT).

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

*Added 2026-09-28 (natter#204):* every `SpeechRequest` carries a `SpeechID`
(defined in NatterProtocol, generated when the caller names none), and the
three callbacks carry it back: `onSpokenStart(id)`, `onSpokenEnd(id,
cancelled, type)`, and a new `onSpeechDropped(id)`, which fires at each of
the six places the pipeline used to `continue` silently — a stale epoch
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
worker fails every pending waiter, not just the newest), `TTSWorkerDeadWorkerTests`
(exit tests: a request to a worker that has exited, or after `shutdown()`,
throws promptly instead of crashing or hanging), and since natter#191
`SpeechPipelineTests.swift`, which runs both stages over a stub synthesizer
and a stub `play` on a `ManualClock`: `SpeechPipelineTimingTests` (the
reported durations, lengths, outcomes and resolved voices, and their order
among the hooks) and
`SpeechPipelineEpochTests` (`INV-EPOCH-double-check`, directly: a barge-in
inside the conversion window). `NatterReplayTests/ReplayScenarioTests/
speechBargeIn` covers the same pipeline end to end, including the timing
reaching the recorder.

*Added 2026-09-28 (natter#204):* `SpeechPipelineSignalTests` drives the
real pipeline over stand-in synthesis, conversion and playback closures and
reaches each dropped path in turn, including the double-check itself (an
epoch bump inside the conversion, which it sees as a drop at the re-check).
natter#191 and natter#204 each added a direct test of the double-check
independently; since the two met (2026-10-03) both stand, and the card's
`verified_by` names `SpeechPipelineEpochTests`.

*Added 2026-10-11 (natter#251):* `ReplySay` is covered from
`Tests/NatterCompositionTests`, not from here: `ReplySayTests.swift`,
`ReplySayAgreementTests.swift` and `SystemPromptCompositionTests`'s two tag
tests. The reason is in the Purpose note above. NatterComposition's README
lists the suites.

## Open hazards

Carded in `docs/invariants/`: `INV-EPOCH-double-check`
(`SpeechPipeline`'s `Stages.playBack` since natter#191; `start` before), now
verified directly. The card records why its previous test could not fail for
it. See `docs/invariants/INDEX.md`.
