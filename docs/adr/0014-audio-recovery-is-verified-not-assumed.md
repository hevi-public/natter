---
status: proposed
date: 2026-09-18
deciders: Hevi, with Claude
---
# 0014. Recovery from an audio route change is verified, not assumed

## Context

natter#49: switching the output device to AirPods during a live session kills the audio. Stopping and starting the session cures it; quitting the app is not needed. Reported 2026-08-29 and again 2026-08-30, and confirmed by the owner on 2026-09-18 to reproduce on every attempt.

The issue proposes observing route-change notifications "for the whole lifetime of a session, not just at start". That premise is stale, in the way #127's flight-recorder hazard was: PR 1.4 already observes `AVAudioEngineConfigurationChange` for the life of the session (`AVAudioBackend.observeConfigurationChanges`), turns it into `.audioConfigChanged`, and calls `VoiceClient.handleAudioConfigChange`, which reinstalls the mic tap and restarts the engine. The handler is not missing. It runs, does not throw, writes `audio restarted after config change (rate=…)`, plays the `.session(.recovered)` cue — and leaves a graph that passes no audio.

Two observations from the owner on 2026-09-18 shape the decision. **Both directions die**, not only TTS: speech stops being transcribed as well. That is what `setVoiceProcessingEnabled(true)` implies — with AEC on, capture and playback are one AUVoiceIO unit on one device, so they fail together and only rebuilding the engine cures it, which is exactly what the manual session restart does. And the owner **could not recall whether the status capsule went red**, which would have distinguished a thrown restart from a silent one; the design must therefore handle both.

The wider literature agrees on the shape and offers no clean API. Apple's contract is that the engine stops *and uninitializes itself* before posting the notification. A macOS app with the identical symptom (wzz6423/zisla#52, 2026-09-05) found that afterwards "voice connections stop passing audio … even though `outputConnectionPoints` still reports them and `player.isPlaying` stays true". Chris Liscio's 2021 write-ups record that on macOS AirPods expose two devices, that a duplex app touching the output node makes AVAudioEngine build an aggregate device silently, and that devices paired *while the app runs* behave worse than ones present at start — which is precisely this repro.

The through-line: **the engine's own health reports are not evidence.** A design that asks the engine whether it recovered will keep believing it did.

## Decision

Recovery is an explicit episode with a verdict, owned by a pure state machine — `AudioRecoveryPolicy` in NatterAudio, in the precedent of `MicGatePolicy` and `EndpointArbiter` — rather than a call made from a notification handler.

An episode **settles** (coalescing the burst of notifications an AirPods handover produces), **attempts** a rung of a ladder (`restart`, then `rebuild`, then `rebuild`), and then **verifies** against the one thing the engine cannot fake: two monotonic counters incremented on the audio render thread, one in the mic tap before the gate check and one on a mixer tap. Recovery is declared only when both counters have advanced past a baseline taken at the attempt. A configuration change arriving mid-verification re-baselines the window rather than spending an attempt, because the rebuild itself — opening the mic with voice processing on — provokes further changes. When the ladder is exhausted the session says so: a typed `audio.recoveryFailed` event, a notice row in the transcript, and the red status capsule that `ClientEffect.fail` already produces.

Two consequences of "verified" are behaviour changes in their own right. The calibration reset and the `.session(.recovered)` cue move behind the confirmed verdict — today they fire after any non-throwing restart, which means they have been firing on every dead transition, and a cue that plays through `NSSound` while the engine is dead is an active lie. And the episode is driven by the existing 250 ms tick rather than by sleeps, which keeps `INV-G2` (no `await` in the event path) intact and makes the whole machine deterministic under `ManualClock`.

## Alternatives rejected

- **Rebuild the graph on every configuration change.** The obvious reading of the issue, and it would probably fix the reported case. Rejected because a rebuild with voice processing enabled opens the mic on the new unit, which on AirPods flips the device profile and posts another configuration change — so "rebuild on every change" is a restart storm with a plausible-sounding name. Settling first, and re-baselining rather than re-attempting, is what stops it feeding itself.
- **Re-attach and reconnect the player node only.** The natural fix if the bug is read as "TTS goes silent", which is how the issue is titled. Rejected on the owner's 2026-09-18 observation that transcription dies too: a player-only fix cannot explain or repair a dead capture path, and would have shipped looking correct.
- **Retry the existing restart a few times.** Cheap, and wrong in the same way as today's code: without a liveness signal every retry is blind, and the engine reports success each time. Retries are only worth having once there is a verdict to retry *against*.
- **Trust `AVAudioEngine.isRunning` (or `player.isPlaying`) as that verdict.** Rejected on direct evidence: the symptom is a session where both report healthy while nothing is audible in either direction.
- **Pin the output device explicitly through CoreAudio (`kAudioOutputUnitProperty_CurrentDevice`).** The classic macOS workaround. Rejected because Liscio documents it no longer surviving the aggregate device AVAudioEngine builds for duplex apps, and because it fights the system default the user just changed — the user switching to AirPods means they want AirPods.
- **An earcon when recovery fails.** Offered and declined by the owner (2026-09-18), on the reasonable assumption it would play through the broken path. It would in fact be audible — cues use `NSSound`, outside the engine — but the decision stands as the owner's, and the trace event plus the transcript notice plus the capsule are three surfaces already.
- **Make `AudioBackend.play` fail on a dead engine.** Rejected for this change: it would push device knowledge into `NatterSpeech.SpeechPipeline`, which takes playback as a closure precisely so it never imports NatterAudio. Liveness is the recovery policy's business.

## Consequences

- There is now a named, testable thing to point at when audio recovery misbehaves, and a typed `audio.*` event family in the trace that says what was attempted and what the verdict was. natter#58 (playback stuttering late in a long session) gains a trace it never had.
- The policy's three constants — 0.5 s settle, 1.5 s verify, 3 s cooling — are estimates. They were chosen without a hardware trace and should be tuned from the first real AirPods transition read back through `natter trace timeline`.
- Recovery is now slower in the happy case: up to half a second of settling before anything is attempted, where today the restart is immediate. That is the price of not attempting mid-handover, and it is invisible against a multi-second Bluetooth handover.
- The output-half liveness signal is a tap on `mainMixerNode`, which is a weaker claim than it sounds: it proves the mixer is being pulled, not that sound reaches the user's ears. With AEC on, capture and playback share one unit, so input-alive is strong corroboration; with AEC off it is not, and a session with `echoCancellation: false` therefore has a weaker guarantee.
- What the tests prove is the policy and the wiring. That AVFoundation actually recovers on a real AirPods handover is not provable on the development machines (neither the Mac mini nor this one has a microphone or speakers) and is verified only by the owner's run on the MacBook Air. Until that run, the fix is a well-tested hypothesis.
