# NatterAudio

> Verified against source: 2026-09-18, by Claude (natter#49, commit 4 of the
> AirPods route-change fix — branch
> `claude/issue-49-audio-dies-on-airpods-route-change`)

## Purpose

The audio graph: `AVAudioBackend` (the real `AVAudioEngine` wrapper — mic
tap, playback, epoch-gated waiting) and `NullAudioBackend` (PR 0.6's
headless stand-in, so a Mac with no microphone or speakers can still run
`natter chat --headless` and every replay test). `AudioBackend` is the
protocol both implement; `MicGateReading` and `AudioGraphReport` are the
small value types the graph reports back through.

Since natter#49 the module also owns `AudioRecoveryPolicy`: the pure state
machine that decides what to do about a device/route change (settle, attempt a
rung of `[.restart, .rebuild, .rebuild]`, verify, cool off), judged by the two
render counters `AudioBackend.inputRenderCount`/`outputRenderCount` rather than
by an engine that keeps reporting `isRunning == true` on a dead graph. See
`docs/invariants/INV-AUDIORECOVERY-single-writer.md`.

Commit 4 of the same fix closed the hole those counters left. They are moved by
the mic tap and by the mixer, both of which resume the instant the graph is
back — so the policy could declare `.recovered` while the user heard nothing
for the rest of a reply, which is the owner's actual repro (AirPods connected
mid-response; the remainder is silent; the NEXT message plays fine). So
`play` no longer returns `Void`: it returns a `PlaybackOutcome`
(`.playedThrough` / `.interrupted` / `.dropped`), `AVAudioBackend` establishes
`.dropped` from `scheduleBuffer`'s `.dataPlayedBack` callback failing to arrive
rather than by guessing, and `AudioRecoveryPolicy.notePlaybackDropped(now:counters:)`
lets a drop re-baseline a verification or open an episode of its own.

## Public surface

`AudioBackend`, `AVAudioBackend`, `NullAudioBackend`, `MicGateReading`,
`AudioGraphReport`, `AudioRecoveryPolicy` (with its nested `Counters`,
`Action` and `AttemptResult`) and `AudioRecoveryStrategy`. `play`'s return
type, `PlaybackOutcome`, is declared in `NatterSupport` and not here, because
`NatterSpeech` has to be able to name it without importing this module.

`AudioBackend.play` returns `PlaybackOutcome` since commit 4 of natter#49;
`.interrupted` is exactly today's early return on an epoch bump, and
`.dropped` is new. `NullAudioBackend` never answers `.dropped` — no device, no
purge — which is what keeps every golden replay byte-identical.

`AudioBackend` gained three members in natter#49: the two counters above and
`rebuildAfterConfigChange() throws -> AudioGraphReport`, the ladder's second
rung — a whole new engine, with voice processing re-enabled and the
configuration-change observer re-registered on the new engine object.

## What it must never depend on

Only the three shared leaves (`architecture/modules.json`). It is a sibling
of `NatterSpeech`, not a dependency of it — `NatterSpeech.SpeechPipeline`
takes playback and wav-conversion as caller-supplied closures precisely so
it does not need to import this module (see `NatterSpeech/README.md`).

## Events it emits

Still none directly — `AudioRecoveryPolicy` returns actions to its caller and
emits nothing itself, so the recovery episode's events belong to whoever drives
it. `AudioBackend.play`'s epoch-gated wait is what
`NatterSpeech.SpeechPipeline`'s epoch double-check
(`INV-EPOCH-double-check`) depends on.

## Tests that cover it

`Tests/NatterAudioTests`: `NullAudioBackendPlaybackTests` (`honoursEpochBump`
— play returns within one step once the epoch moves on),
`ConvertWavToBufferTests`, `MeanAbsLevelTests`, and since natter#49
`AudioRecoveryPolicyTests` — the burst that yields one attempt, the
re-baselining change during verification, both counters advancing as the only
recovery, one counter alone as none, the thrown attempt that escalates at once,
the exhausted ladder's single `.failed`, the change during cooling that keeps
the budget, and `silentRestartIsNotRecovery`: a restart that returns normally
and passes no audio, driven through `ScriptedAudioBackend`'s `.silent` outcome.
Commit 4 added four more to the same suite, for the drop signal: a drop opens
an episode nothing else noticed, a drop during settling does not postpone the
attempt already due, a drop during verification withdraws the counters that
were about to be called recovery, and a drop during cooling reopens the episode
without buying a fresh ladder.

## Open hazards

`INV-AUDIORECOVERY-single-writer` is carded against this module (natter#49).
Its epoch contract is exercised from `NatterSpeech`'s side by
`INV-EPOCH-double-check`.

Unverified on hardware as of 2026-09-18: that the live `AVAudioBackend`
counters move at all, that the mixer tap leaves the mic path alone with voice
processing enabled, that a rebuilt graph survives an AirPods handover, and —
commit 4's own — that `scheduleBuffer`'s `.dataPlayedBack` callback arrives
within the buffer's duration plus the 300 ms grace on a real device. If it does
not, every sentence reads as `.dropped` and every sentence is replayed, so
`RenderCountersLivenessTests.aRealBufferPlaysThrough` (`needsAudio`) is the
second check to run on a Mac that has speakers. The
machine this was written on has no microphone and no speakers, and
`NullAudioBackend` never fires a configuration change, so every recovery test
runs against `ScriptedAudioBackend` — except
`RenderCountersOnHardwareTests`, tagged `needsAudio`, which is exactly the
check to run on a Mac that has them. The three timing constants
(`settleSeconds`, `verifySeconds`, `coolingSeconds`) are estimates awaiting a
real hardware trace.
