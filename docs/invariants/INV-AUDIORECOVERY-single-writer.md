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

### The drop signal (commit 4, 2026-09-18)

The counters have a blind spot, and the owner's precise repro is inside it.
Both are moved by taps that resume the instant the graph is back — the mic tap
and the mixer — so after an AirPods handover they start advancing again while
the sentence that was in flight is already gone, purged from the player's
schedule. The policy would read "both counters moved" and declare
`.recovered`, correctly by its own rule and wrongly by the user's: the rest of
that response was silent. (The session was never dead, which is why sending
another message works — the utterance in flight was lost, not the session.)

So a second kind of evidence now reaches the policy, and it is the only one
that is about sound rather than about rendering:
`notePlaybackDropped(now:counters:)`, fed from `PlaybackOutcome.dropped`. It
adds no new action and cannot start an attempt — the single-writer property is
untouched, `tick` is still the only place a rung is spent — it only moves the
state the verdict is computed from:

- idle → settling: a drop nothing else noticed opens an episode of its own.
- verifying → re-baselined, exactly as a configuration change does: the
  counters that were about to be accepted as proof have just been contradicted,
  so the graph proves itself again from here. The attempt is NOT consumed.
- cooling → settling, on the same budget: a `.recovered` verdict that is
  contradicted by a silent sentence was wrong, and reopening must not buy a
  fresh ladder.
- settling → unchanged. A drop is the consequence of the notification burst,
  not part of it, so restarting the settle clock would only postpone the
  attempt already due.

#### The trust gate

The drop signal is recorded without limit and acted on only while it is
credible. After three sentences are lost in a row the pipeline's replay circuit
breaker opens (`audio.replayDisabled`, once per session), and that trip clears
`VoiceClient.dropSignalTrusted`: from then on every drop is still recorded as
`audio.playbackDropped`, and none of them reaches
`notePlaybackDropped`. `reset()` restores it beside the fresh
`AudioRecoveryPolicy`, because a new session gets a new graph and whatever was
wrong with the last one says nothing about this one.

The trip is never an INPUT to the policy — it is a fact about our confidence in
the detector, not about the graph — but it is what stops the policy being fed,
which is the more important half. Without the gate, a machine where
`.dataPlayedBack` simply never arrives would report a drop for every sentence
forever, and each one would open or extend an episode: ladder, `.failed`, the
red capsule and the "stop and restart the session" notice, permanently, in
front of a user whose audio is working perfectly. That is a worse failure than
a trace that stops distinguishing "the graph broke" from "our detector is
broken" — and the trace still says which sentences were silent, and says once,
loudly, that it no longer trusts itself to know why.

Both halves are pinned by `NatterCompositionTests/AudioRecoveryEpisodeTests`:
"once the replay breaker has opened, a further drop is still written down but
no longer drives recovery" (the drop is recorded, no rung is spent, no
`audio.recoveryFailed`) and "a new session trusts the drop signal again".

What a drop IS rests on `AVAudioPlayerNode.scheduleBuffer`'s
`.dataPlayedBack` callback failing to arrive within the buffer's duration plus
a 300 ms grace, while the epoch still holds — not on a guess, and not on
`isRunning`, which is only allowed to shorten the wait for that callback and
never to stand in for it. Pinned by four more cases in
`AudioRecoveryPolicyTests` (a drop opens an episode nothing else noticed; a
drop during settling does not postpone the attempt; a drop during verification
withdraws the counters that were about to be called recovery; a drop during
cooling reopens the episode without a fresh ladder) and, over a whole
`VoiceSession`, by `AudioRecoveryEpisodeTests`'s "a sentence the graph dropped
opens a recovery episode of its own, and is replayed rather than counted as
heard".

### What no test verifies

That the rebuilt graph really passes audio through AirPods: that is the
owner's MacBook Air run, and until it happens the fix is a well-tested
hypothesis (ADR 0014's last consequence). That `.dataPlayedBack` arrives at all
on a real device — without which every sentence would read as dropped and be
replayed — is asked by
`NatterAudioTests/RenderCountersLivenessTests/aRealBufferPlaysThrough`, under
the same `needsAudio` skip. That the live `AVAudioBackend`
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
