# NatterComposition

> Verified against source: 2026-09-18, by Claude (natter#49, commit 4 of the
> AirPods route-change fix — branch
> `claude/issue-49-audio-dies-on-airpods-route-change`)

## Purpose

The composition layer — the one place a server object and a client object
coexist (plan §1.2), and the module the plan's "the pivot" (6.3) lands in.
Replaced `SpeechChatCore` in PR 8.1: what is left after the façade's
typealias files and `ChatConfig`'s flat accessors were removed is
`actor VoiceSession` (the host of the single event loop — today's
`ChatEngine` minus the façade), `ChatConfig`, `PipelineBackends`'s harness
half, and `InProcessComposition.make`. `VoiceSession.handle(_:)` and
`stopInternal()` apply `[ConversationEffect]`, `[ApprovalEffect]` and
`[ClientEffect]` in three exhaustive switches — the reason this is a target
of its own rather than part of `NatterClient` (which plan §1.6 nominates for
the host actor): a client module may not import `NatterConversation` or
`NatterApprovals` (§1.2), so the host that applies effects from BOTH server
modules is necessarily a both-halves module (ADR 0012). It owns the
`FlightRecorder` (one file, one epoch, monotone stamps) and is the one
production call site that turns a prose line into a typed event
(`record(.raw(line))`) and the only place `.engineStart`/`.engineStop` are
recorded directly.

## Public surface

`VoiceSession`, `ChatConfig`, `PipelineBackends`, `InProcessComposition`,
`EngineFinalState`.

## What it must never depend on

The three shared leaves plus `NatterAgent`, `NatterApprovals`,
`NatterConversation`, `NatterServer`, `NatterClient`, `NatterCues`,
`NatterSpeech` (`architecture/modules.json`) — effectively everything below
it, since composing all three effect vocabularies together is the module's
entire reason to exist. Only the executables (`natter`, `NatterApp`) and
their test targets may depend on it; nothing else may, or the "one place
both halves meet" property stops being true by construction.

## Events it emits

`.engineStart(capability:tts:aecRequested:thinkCueScale:)` and
`.engineStop`, recorded here; the seven `audio.*` kinds (natter#49) are
DECIDED by `VoiceClient` and relayed here as `ClientEffect.record(_:)`, which
`apply(_:)` hands to the same recorder. The newest of them,
`audio.playbackDropped`, arrives as `Event.playbackDropped(wasReplay:)`, and
`audio.replayDisabled` as `Event.replayDisabled(afterDrops:)` — the TTS
pipeline's playback stage is a detached task, so what it observes reaches
`VoiceClient` the same way `.spokenEnd` does, through this actor's one event
stream. Plus every `.raw` prose line relayed
from `ClientEffect.log`/`ApprovalEffect.log`/`ConversationEffect.log` across
the whole engine — one fewer since natter#49 made
`AUDIO CONFIG CHANGED (device/route switch)` a typed kind.

## Tests that cover it

`Tests/NatterCompositionTests` (`NatterCharacterizationTests` until PR
8.1): a whole `VoiceSession` over null backends and a `ScriptedHarness`,
read through its recorder — the three approval channels persisting a
standing rule (`AlwaysAllowPersistsTests`), the spoken-answer authority rule
(`SpokenAnswerAuthorityTests`, ADR 0010 §3), a headless turn end to end
(`HeadlessEngineTypedTurnTests`), one whole audio-recovery episode driven by
hand-fired ticks (`AudioRecoveryEpisodeTests`, natter#49/ADR 0014), and
`AppModel`'s half of the same (`AppModelApprovalRecordingTests`); also `InProcessCompositionTests`,
`ConfigSplitTests`, `ModelCatalogTests`. `Tests/NatterReplayTests` drives
the SAME `VoiceSession` through `TraceReplayer` for the golden-pinned
scenario suite (`ReplayScenarioTests`, `LegacyTraceReplayTests`) and is
where the G2/G3/epoch invariants get their integration-level proof.

## Open hazards

`INV-G2-handle-await-free` and `INV-G3-stop-await-free` are enforced at
`VoiceSession.handle(_:)`/`stopInternal()` directly (both declared
non-`async`); `INV-EPOCH-double-check` is verified end to end through this
module's `VoiceSession` via `NatterReplayTests`. See
`docs/invariants/INDEX.md`.
