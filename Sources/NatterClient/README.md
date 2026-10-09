# NatterClient

> Verified against source: 2026-09-24, commit 7594ea4, by Claude (natter#43); ADR 0017 file-edit notes re-verified 2026-09-27 against f2c469f by Claude; display-channel note added 2026-09-28 over bac1aae by Claude (natter#202 phase B, ADR 0018); natter#204 notes added 2026-09-28 over cf07dcc by Claude (`present`, ADR 0018 decisions 6–7); events section re-verified 2026-09-26 against da55fa4 by Claude (natter#191); natter#243/#245 notes added and restamped 2026-10-09 over 72a1d02 by Claude (`ClientProjection` carries `origin` and `createdAt`; the divergence report knows both)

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
the H4 order (`INV-H4-apply-order`). `ClientProjection` folds server
envelopes into rows with the same no-observer/revision-counter discipline as
`NatterConversation.TranscriptLog` (`INV-H7-no-observer`). `ClientStatus`
composes the single value the app displays from the pieces that can produce
it. `EngineLifecycleCoordinator` is the app's engine-lifecycle state
machine — the FIFO chain, `chainGeneration`, `swapEpoch`, `desiredRunning`,
`carriedSpeech` — extracted from `AppModel` in PR 7.1, driven by a fake
engine in tests that can park inside `stop()` for as long as a test likes.
Since natter#43 (ADR 0015) it also owns `StopPhase`, the Stop gesture's
acknowledgement: `.stopping` from inside `stop()` until the op that ran the
engine's `stop()` returns, `.timedOut` if an independent 3s deadline racer
gets there first (the op is never abandoned). A repeated Stop while
`.stopping`, with no Start in between, is ignored.

*As implemented 2026-09-27 (ADR 0017):* `ClientProjection.fileEdits` exposes the fold's edit list, and `fileEditRevision` is bumped only when an edit is added. `ClientViewState` carries both. `ConversationViewModel.fileEdits` is `@Published` and assigned only when the revision moves, following H7's rule for the transcript. The assignment sits after `pendingApprovals`, outside the order H4 constrains.

*As implemented 2026-09-28 (natter#202 phase B, ADR 0018):* `displayRequest`/
`displayRequestRevision` follow the identical shape, end to end
(`ClientProjection` → `VoiceClient` → `ClientViewState` →
`ConversationViewModel`) — one bit for "a new display request arrived",
never a log of every one. `AppModel` observes `ConversationViewModel
.$displayRequest` to open the Changes window.

*As implemented 2026-09-28 (natter#204):* `VoiceClient.Hooks`' speech
callbacks carry the utterance's `SpeechID` (`onSpokenStart(id)`,
`onSpokenEnd(id, cancelled, type)`) and gain `onSpeechDropped(id)`, wired
straight to `SpeechPipeline`. `speak(_:as:epoch:id:)` takes an optional id;
every existing caller leaves it to the default, so reply sentences and
announcements are queued as before. Exercised through `VoiceSession` by
`NatterCompositionTests/VoiceSessionPresentationTests`, not by a
NatterClient test of its own.

*As implemented 2026-10-09 (natter#243, natter#245):* `ClientProjection.turns` builds each `ChatTurn` with the `origin` and `createdAt` the fold stamped on its entry, so they reach `ClientViewState`, `ConversationViewModel.transcript`, the app's store record and `EngineFinalState.transcript` with no other change (H7 holds: both are `let`, there is no observer, and no revision counter moves for them). `ClientProjection(restored:)` seeds from the stored turns as they are; rows saved before these fields stay nil, and the snapshot that replays them is still recognised as those rows (`Projection.apply(.snapshot)`, which compares the fields too). `divergence` compares the two fields as well, and its `kind` gained `origin` and `created` (it labelled any difference after role and text `complete`); `describe` prints ` origin=…` and ` at=…` on a row that has them and nothing on one that does not, so an old row reads as before. The check stays strict, with no tolerance for the time: both sides hold a whole second (`NatterProtocol/README.md`, "A row's time is a whole second").

## Public surface

`VoiceClient`, `ClientEffect`, `TurnFacts`, `ConversationViewModel`,
`ClientViewState`, `ClientProjection`, `ClientStatus`, `ClientPhase`,
`ViewStatePublisher`, `EngineLifecycleCoordinator`, `StopPhase`, `LifecycleEngine`,
`LifecycleFinalState`, `ClientAudioConfig`, `ClientBackends`.

## What it must never depend on

The three shared leaves plus `NatterAudio`, `NatterVoiceGate`,
`NatterUtterance`, `NatterSpeech`, `NatterCues` (`architecture/modules.json`).
It must not depend on `NatterConversation` or `NatterApprovals` — a client
module may not import a server module (plan §1.2), which is exactly why the
host actor that DOES need both lives in `NatterComposition` instead of here
(ADR 0012).

## Events it emits

No typed `EventKind`; `VoiceClient` produces `.log(String)` lines (16
literal call sites plus several interpolated/multi-line ones — the largest
single concentration of untyped prose in the codebase) that become `.raw`
once the host applies them. `Hooks.onSpeechTiming` (natter#191) relays the
speech pipeline's per-sentence `SpeechTiming` to the host unchanged; the host
records it, not the client. `ClientBackends.recordsSpeechTiming` says whether
that timing also belongs in the always-on history: true for `.live`, false
for `.headless`, whose synthesizer invents its latency.

## Tests that cover it

`Tests/NatterClientTests`: `ClientBackendsTimingTests` (only `.live` records
speech timing, natter#191), `ConversationViewModelApplyTests` (H4),
`ClientProjectionTests` (H7's revision counters, the strict divergence
report), `ClientProjectionProvenanceTests` (natter#243, natter#245: the turns and
the view model carry each row's origin and time, later frames leave them, a
restored conversation keeps its stored values, and the divergence report names an
origin or time difference with both sides), `ClientStatusCompositionTests`, `ViewStatePublisherTests`
(emit-only-when-dirty, monotone `seq`), `InProcessLinkTests`,
`EngineLifecycle*Tests` (six suites, all in
`EngineLifecycleCoordinatorTests.swift`: accepted-delta, carried-speech,
run-intent, serialization, termination, and `EngineLifecycleStopPhaseTests`
for natter#43 — synchronous `.stopping`, ignored repeat taps, the timeout
path against a hand-fired deadline). `VoiceClient` itself has no test
target of its own — its interception order is exercised end to end by
`NatterReplayTests/ReplayScenarioTests` (`backchannelIgnored`, `speechBargeIn`
and the rest of that suite).

## Open hazards

Carded in `docs/invariants/`: `INV-H4-apply-order`
(`ConversationViewModel.apply`), `INV-H7-no-observer` (the client-side twin
in `ClientProjection`), `INV-INTERCEPT-order` (`VoiceClient.transcript`). See
`docs/invariants/INDEX.md`.
