# NatterClient

> Verified against source: 2026-09-18, by Claude (natter#49, commit 4 of the
> AirPods route-change fix — branch
> `claude/issue-49-audio-dies-on-airpods-route-change`)

## Purpose

Everything on the client side of the protocol seam. `VoiceClient` is the
biggest single piece: the recognizer-result interception chain (echo
cooldown → our own announcement → a spoken approval answer → backchannel →
gated tail → barge-in-off guard → length gates → accumulation —
`INV-INTERCEPT-order`). Its `approvalAnswer` step is where a spoken "yes"
becomes a decision at all, and the own-announcement window in front of it is
the text-dependent half of `INV-S81-no-decision-without-input` — the live
guard for natter#46/#81, swept by
`NatterCompositionTests/AnnouncementEchoNeverAnswersTests`. Composed from
`NatterAudio`/`NatterVoiceGate`/`NatterUtterance`/`NatterSpeech`/`NatterCues`. `ConversationViewModel`
(today's `EngineViewModel`) applies coalesced `ClientViewState` snapshots in
the H4 order (`INV-H4-apply-order`). `VoiceClient` also owns the single
`AudioRecoveryPolicy` instance and is its only caller
(`INV-AUDIORECOVERY-single-writer`): a device/route change is NOTED on the
policy, and the attempts, the verified verdict, the calibration reset and the
`.session(.recovered)` cue all follow from the tick that drives it (ADR 0014,
natter#49). Since commit 4 of the same fix a DROPPED PLAYBACK — a sentence the
graph purged before a frame of it rendered, which the render counters cannot
see because they start moving again the moment the graph is back — is fed to
the same policy through `playbackDropped(wasReplay:)`, and this module also
builds the two closures `SpeechPipeline` needs for it:
`Hooks.onPlaybackDropped` (the report, routed through the host's event stream
so the policy is only ever touched from the one event loop) and
`playbackReadiness(of:)` (a bounded 2.5 s wait for `outputRenderCount` to move,
which is what a replay is gated on), with `Hooks.onReplayDisabled` carrying the
replay circuit breaker's one-per-session trip. All of them are closures rather
than imports because `NatterSpeech` may not import `NatterAudio`.

That trip is also the client's trust gate. `dropSignalTrusted` starts true and
is cleared when the breaker opens; while it holds, a drop is recorded AND fed
to the policy, and once it is cleared a drop is still recorded but drives
nothing. `reset()` restores it beside the fresh `AudioRecoveryPolicy`. The
reason is the failure it prevents: on a machine where `.dataPlayedBack` never
arrives, every sentence reports a drop, and feeding those on would churn the
ladder to `.failed` for as long as the session lasts — a red capsule and a
"stop and restart" notice in front of a user whose audio is fine. Evidence
preserved, action stopped. `ClientProjection` folds server
envelopes into rows with the same no-observer/revision-counter discipline as
`NatterConversation.TranscriptLog` (`INV-H7-no-observer`). `ClientStatus`
composes the single value the app displays from the pieces that can produce
it. `EngineLifecycleCoordinator` is the app's engine-lifecycle state
machine — the FIFO chain, `chainGeneration`, `swapEpoch`, `desiredRunning`,
`carriedSpeech` — extracted from `AppModel` in PR 7.1, driven by a fake
engine in tests that can park inside `stop()` for as long as a test likes.

## Public surface

`VoiceClient`, `ClientEffect`, `TurnFacts`, `ConversationViewModel`,
`ClientViewState`, `ClientProjection`, `ClientStatus`, `ClientPhase`,
`ViewStatePublisher`, `EngineLifecycleCoordinator`, `LifecycleEngine`,
`LifecycleFinalState`, `ClientAudioConfig`, `ClientBackends`.

## What it must never depend on

The three shared leaves plus `NatterAudio`, `NatterVoiceGate`,
`NatterUtterance`, `NatterSpeech`, `NatterCues` (`architecture/modules.json`).
It must not depend on `NatterConversation` or `NatterApprovals` — a client
module may not import a server module (plan §1.2), which is exactly why the
host actor that DOES need both lives in `NatterComposition` instead of here
(ADR 0012).

## Events it emits

Since natter#49, the seven typed `audio.*` kinds — `.audioConfigChanged`,
`.audioRecoveryAttempt`, `.audioRecoveryAttemptFailed`, `.audioRecovered`,
`.audioRecoveryFailed` and (commit 4) `.audioPlaybackDropped`,
`.audioReplayDisabled` — as
`ClientEffect.record(EventKind)`, which the host hands straight to the
recorder. Everything else is still `.log(String)` prose (the largest single
concentration of untyped prose in the codebase) that becomes `.raw` once the
host applies it; this module is where the migration continues.

`ClientEffect.notice(String)` is the other effect added with them: one
transcript row for the user, applied by the host through
`SessionServer.postNotice` so the server stays the only producer of a row
(`INV-TRANSCRIPT-one-producer-per-row`).

## Tests that cover it

`Tests/NatterClientTests`: `ConversationViewModelApplyTests` (H4),
`ClientProjectionTests` (H7's revision counters, the strict divergence
report), `ClientStatusCompositionTests`, `ViewStatePublisherTests`
(emit-only-when-dirty, monotone `seq`), `InProcessLinkTests`,
`EngineLifecycle*Tests` (five files: accepted-delta, carried-speech,
run-intent, serialization, termination). `VoiceClient` itself has no test
target of its own — its interception order is exercised end to end by
`NatterReplayTests/ReplayScenarioTests` (`backchannelIgnored`, `speechBargeIn`
and the rest of that suite), and its audio-recovery wiring by
`NatterCompositionTests/AudioRecoveryEpisodeTests` — a whole `VoiceSession`
over `ScriptedAudioBackend`, where a restart that returns without throwing
and passes no audio escalates instead of claiming success.

## Open hazards

Carded in `docs/invariants/`: `INV-H4-apply-order`
(`ConversationViewModel.apply`), `INV-H7-no-observer` (the client-side twin
in `ClientProjection`), `INV-INTERCEPT-order` (`VoiceClient.transcript`).
`INV-AUDIORECOVERY-single-writer` is carded against NatterAudio but its
single-caller half is a property of THIS module — `driveAudioRecovery` is the
only place the policy is ticked and the only place a restart or a rebuild is
started. See `docs/invariants/INDEX.md`.
