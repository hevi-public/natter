---
id: INV-AUDIORECOVERY-single-writer
title: One policy decides every audio recovery attempt, and an attempt counts as recovery only when both render counters have moved
status: enforced
incident: natter#49 — switching output to AirPods mid-session killed BOTH audio directions; the configuration-change handler ran, reinstalled the tap, restarted the engine, returned without throwing, and left a graph that passed no audio. Stopping and restarting the session cured it (2026-09-18)
enforced_in: NatterAudio/AudioRecoveryPolicy.swift#tick(now:counters:)
verified_by: NatterAudioTests/AudioRecoveryPolicyTests/silentRestartIsNotRecovery
last_verified: 2026-09-18 by test run (local)
---
## Why

The decision, its alternatives and what they cost: ADR 0014, *Recovery from an audio route change is verified, not assumed*.

### The incident

`AVAudioBackend.restartAfterConfigChange()` already existed and already ran on
every route change. It reinstalled the mic tap, called `start()`, and returned
a sample rate — and after an AirPods handover the session was deaf and mute
until the user stopped and started it again. Two facts made that failure
silent:

- **The engine lies.** `AVAudioEngine.isRunning` and
  `AVAudioPlayerNode.isPlaying` both keep reporting `true` on a graph that is
  passing no audio, so every signal the handler could have checked said the
  restart had worked.
- **Both halves die together.** With `setVoiceProcessingEnabled(true)` the
  input and the output are one AUVoiceIO unit on one (aggregate) device, so a
  handover takes the microphone and the speaker at the same moment. This is why
  the field report is "it went completely dead", not "it stopped hearing me".

There was also a real ordering bug underneath: Apple uninitializes the engine
when it posts `AVAudioEngineConfigurationChange`, and the old handler read
`inputNode.outputFormat(forBus: 0)` before anything re-prepared the engine — so
the tap could be installed against the PREVIOUS device's format and then never
fire at all.

### The property

Recovery is a decision with state — how long the burst has been going, which
rung of the ladder we are on, whether the last attempt actually did anything —
and in #49 that state was spread across a notification closure that had no
state at all. So: one type decides, `AudioRecoveryPolicy`. It takes `now` and
the two render counters, returns typed actions (`.attempt`, `.recovered`,
`.failed`), keeps every piece of episode state private, and touches no engine.
The caller performs the actions and reports the outcome back. Nothing else may
start a restart or a rebuild.

The second half of the property is what counts as success: **both**
`inputRenderCount` and `outputRenderCount` must be strictly greater than the
baseline taken when the attempt was made. Those counters are incremented by the
mic tap and by a mixer tap, on the render thread, so nothing but real rendering
can move them — they are the one signal the engine cannot fake. A call that
returns normally proves nothing (`AttemptResult.succeeded` only means "keep
watching"), which is the whole lesson of #49.

`inputRenderCount` is incremented at the TOP of the tap closure, ahead of the
gate check, because the tap fires on hardware buffers whether or not the mic
gate is open: in push-to-talk mode `onLevel` is suppressed and would report a
dead graph as merely "gated". The mixer tap exists because there is no other
observable for the OUTPUT half — the mixer renders every cycle the output pulls
it, silence included. A tap is not a connection, so neither disturbs the
player → mixer wiring that `AVAudioBackend.init`'s comment protects
("reconnecting the player per-file while the engine runs with voice processing
enabled can kill the mic input path").

### Why settle first, and why the budget survives cooling

Attempting immediately is what the code did before, and it is wrong for a
reason that only shows up on hardware: the attempt itself — opening the mic
with voice processing on — provokes further configuration changes. An
immediate-attempt policy therefore turns one AirPods handover into a restart
storm, each restart provoking the next. Hence `settling` (0.5 s of quiet,
measured from the LAST change in a burst), `verifying` (1.5 s for the counters
to prove it), and `cooling` (3 s) which KEEPS the attempt count, so a change
provoked by our own rebuild cannot buy a fresh ladder. All three constants are
estimates carried in the code as `static let`s, to be tuned from a real
hardware trace; they are the numbers most likely to change, and none of the
transitions depends on their exact value.

The ladder is `[.restart, .rebuild, .rebuild]`: the cheap rung first, then two
full rebuilds, because a handover can land a device that is still settling when
the first rebuild runs. When it is exhausted, `.failed` is reported exactly
once per episode.

### What the tests pin

- "a restart that returns normally and passes no audio is escalated to a
  rebuild" (`silentRestartIsNotRecovery`) — the incident itself, driven through
  `ScriptedAudioBackend`'s `.silent` outcome.
- "a burst of five configuration changes inside 300 ms yields exactly one
  attempt" — the anti-storm property.
- "a configuration change during verification re-baselines and does not consume
  an attempt".
- "both render counters advancing ends the episode as recovered by the strategy
  that was tried", and "one counter moving alone is not recovery — the two
  halves die together".
- "a restart that throws escalates to a rebuild without waiting out the verify
  window".
- "three dead rungs report failure exactly once".
- "a configuration change during cooling does not reset the attempt budget".

Since commit 2 of the same fix, the WIRING is pinned too, over a whole
`VoiceSession` with `ScriptedAudioBackend` + `ManualClock` + `ManualTickSource`
(`NatterCompositionTests/AudioRecoveryEpisodeTests`):

- the change settles, exactly one restart is attempted, and `audio.recovered`,
  the calibration reset and the `.session(.recovered)` cue happen only after
  `pulseRender()` has moved both counters — the behaviour change ADR 0014 is
  about;
- a `.silent` restart escalates to a rebuild, which recovers;
- a rung that THROWS escalates inside the same tick and records what
  AVFoundation said (`audio.recoveryAttemptFailed`), since the owner could not
  recall whether the capsule went red and both failure shapes must be legible;
- three silent rungs fail the session exactly once, with one transcript notice
  row and `status == .failed`;
- a `stop()` during verification spends no further rung.

### What no test verifies

That the rebuilt graph really passes audio through AirPods: that is the
owner's MacBook Air run, and until it happens the fix is a well-tested
hypothesis (ADR 0014's last consequence). That the live `AVAudioBackend`
counters move at all is now ASKED by
`NatterAudioTests/RenderCountersLivenessTests` — a `needsAudio` test that
builds a real backend and waits for both counters — but it is `enabled(if:)` a
default input and output device exist, so it skips on both development
machines and is only evidence once the owner has run it. `NullAudioBackend`
never fires `onChange` at all, so the policy cannot run there.

The single-writer half — that nothing outside this policy starts a restart or
a rebuild — is a call-site property a unit test cannot observe, and rests on
`enforced_in`, on `VoiceClient.driveAudioRecovery` being the policy's only
caller, and on review.
