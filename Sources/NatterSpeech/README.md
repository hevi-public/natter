# NatterSpeech

> Verified against source: 2026-09-18, by Claude (natter#49, commit 4 of the
> AirPods route-change fix — branch
> `claude/issue-49-audio-dies-on-airpods-route-change`)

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

Since natter#49 (commit 4, 2026-09-18) `play` is a closure returning
`NatterSupport.PlaybackOutcome`, and two more closures arrive with it. A
`.dropped` sentence — scheduled, not cancelled by anyone, and never rendered,
which is what an `AVAudioEngineConfigurationChange` does to a reply in flight —
is reported through `onPlaybackDropped(_ wasReplay:)` and replayed ONCE, gated
on the epoch still holding and on `awaitPlaybackReady()`. If the replay drops
too the sentence is reported `cancelled: true`: it was not heard, and must not
count as one. `.interrupted` is deliberately excluded from all of that — a
replay there would audibly restart the sentence the user just cancelled
(`INV-EPOCH-double-check`). The readiness signal is a closure, and not a
liveness call on a backend, precisely to keep the no-NatterAudio rule above:
`NatterClient.VoiceClient.playbackReadiness(of:)` builds it.

The replay carries a circuit breaker, because the drop detector rests on one
thing no headless test can establish — that `scheduleBuffer`'s
`.dataPlayedBack` callback arrives at all on a given Mac. If it does not, every
sentence reads as dropped and the session speaks everything twice, which is
worse than the bug. So after
`SpeechPipeline.consecutiveDropsBeforeReplayDisabled` (3) sentences lost in a
row the replay stops for the rest of the session and playback falls back to
exactly the pre-natter#49 behaviour; the trip is announced once through
`onReplayDisabled(_ afterDrops:)` and never silently. Drops keep being
reported afterwards — the breaker distrusts the detector, not the trace —
though on the client side that same trip also stops them reaching
`AudioRecoveryPolicy` (`NatterClient/README.md`, the trust gate). Any
sentence that plays through restores the budget; a barge-in neither spends nor
restores it.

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

## Tests that cover it

`Tests/NatterSpeechTests`: `NullSynthesizerOutputTests` (writes a decodable
silent WAV), `SentenceChunkerTests`, `TTSWorkerConcurrencyTests` (a dead
worker fails every pending waiter, not just the newest), and since natter#49
`SpeechPipelineDropReplayTests` — the first test of `SpeechPipeline` itself,
driving one sentence through a real pipeline with a scripted `play`: a dropped
sentence replayed once and then counted as heard, a sentence dropped twice
reported unheard, a drop abandoned when the graph never returns, a barge-in
that is never replayed and never blamed on the graph, and an ordinary sentence
untouched, plus three for the breaker: three sentences lost in a row stop the
replaying and the fourth is reported without one, a sentence that plays through
restores the budget, and the trip is announced exactly once however many
sentences are lost after it. The epoch double-check
(`INV-EPOCH-double-check`) itself is still
exercised end to end by `NatterReplayTests/ReplayScenarioTests/speechBargeIn`;
the new suite pins the neighbouring rule (which outcomes may be replayed) but
not the double-check.

## Open hazards

Carded in `docs/invariants/`: `INV-EPOCH-double-check`
(`SpeechPipeline.start`), verified only at the integration level — see the
card for why. See `docs/invariants/INDEX.md`.
