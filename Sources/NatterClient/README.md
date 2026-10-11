# NatterClient

> Verified against source: 2026-09-24, commit 7594ea4, by Claude (natter#43); ADR 0017 file-edit notes re-verified 2026-09-27 against f2c469f by Claude; display-channel note added 2026-09-28 over bac1aae by Claude (natter#202 phase B, ADR 0018); natter#204 notes added 2026-09-28 over cf07dcc by Claude (`present`, ADR 0018 decisions 6–7); events section re-verified 2026-09-26 against da55fa4 by Claude (natter#191); ADR 0021 part B note and test list added and restamped 2026-10-10 over 1587d79 by Claude (`ReplySpeechNeverAnswersTests`; this module's own source is unchanged); reply-filter notes added 2026-10-09 over 72a1d02 by Claude (ADR 0021, part A), run against the final code and suites 2026-10-10; natter#243/#245 notes added and restamped 2026-10-09 over 72a1d02 by Claude (`ClientProjection` carries `origin` and `createdAt`; the divergence report knows both); the two merged 2026-10-11 by Claude (natter#135 merges part A into part B); natter#135 notes added and restamped 2026-10-11 over efd403f by Claude (`ReadAlong`, `SpeakingChunk`, `VoiceClient.speakingChunk`, `ClientProjection.openReplyRowID`; `ReadAlongTests`)

## Purpose

Everything on the client side of the protocol seam. `VoiceClient` is the
biggest single piece: the recognizer-result interception chain (echo
cooldown → our own announcement → a spoken approval answer → backchannel →
gated tail → barge-in-off guard → length gates → accumulation —
`INV-INTERCEPT-order`). Its `approvalAnswer` step is where a spoken "yes"
becomes a decision at all, and the own-announcement window in front of it is
the text-dependent half of `INV-S81-no-decision-without-input` — the live
guard for natter#46/#81, swept by
`NatterCompositionTests/AnnouncementEchoNeverAnswersTests` (and, for a reply
sentence rather than the announcement, since 2026-10-10,
`NatterClientTests/ReplySpeechNeverAnswersTests`; see the note below for what it
leaves open). Composed from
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

*As implemented 2026-10-09 (ADR 0021, part A):* `VoiceClient.replyText` feeds each reply delta to a
`NatterSpeech.SpokenReplyFilter` and appends what it lets through to `replyBuffer`, in front of the
chunker; `replyFlush` ends the filter's block first and cuts what it released into sentences before it
speaks the remainder; `replyDiscard`, `interruptPlayback` and `reset` clear the filter with the buffer, so a
fence left open by a reply that was cut off cannot swallow the next one. `speak` is untouched and the filter
is not reachable from it (ADR 0021 decision 5): an approval announcement or a `present` step is queued as
written. `VoiceSessionReplyFilterTests` (NatterCompositionTests) shows both against the real pipeline.

*As implemented 2026-10-10 (ADR 0021, part B):* nothing in this module changed;
what changed is what the agent can say. A `<say>` is spoken and not shown, so the
agent can now speak words the chat bubble does not, "allow it" among them, while an
ask is parked. What keeps spoken words from answering an ask does not look at what
is spoken, and `NatterClientTests/ReplySpeechNeverAnswersTests` (`.security`)
drives a reply sentence through a `VoiceClient` with barge-in off and one ask
parked, a final "allow it" fed at each step:
- while the sentence plays it is not an answer (`speaking`, which `spokenStart`
  sets for every sentence of any type);
- after it the gate stays shut for the 0.4 s mute tail (`spokenEnd` skips the tail
  only for an announcement with an ask parked). `transcript` does not read the
  gate, so the test sees the tail as `micOpen`; the mutation that skips the tail
  for a reply fails that expectation and no other;
- a final inside the 2 s echo cooldown is refused;
- once both have run out the same words answer, `via: .voice`.

*What it does not cover, and is open (recorded 2026-10-10).* The cooldown is armed
only without echo cancellation, and the mute tail holds the gate shut only with
barge-in off. With echo cancellation on, a final that arrives after a reply
sentence has ended is taken as an answer: a scratch test (not kept) fed
`transcript` a "yes" right after `spokenEnd(type: .reply)`, with an audio backend
that reports `aecActive`, and got an `.approvalAnswer` in each of the three
barge-in modes. Only an announcement opens an echo window (`AnnouncementEcho`, 6 s,
refusing the announcement's own words once it has been handed to the pipeline: that
covers "allow it", which every announcement ends in, and not "yes" or "go ahead"),
and the server's `capturedWhileSpeaking` is `VoiceClient.isSpeaking` at the moment
the host sends the answer (`VoiceSession.answerApproval`), the same fact the client
already checked. With barge-in off the sentence's own voice never reaches the recognizer
(the gate is shut while it plays and for the tail); with barge-in full or
speech-only, which includes the default, the exposure is echo residue that the
recognizer returns as a final landing after its sentence. Whether echo
cancellation ever leaves enough for that was not measured. A reply sentence has
always behaved this way and `<say>` does not change it; what `<say>` changes is
that the words are not in the bubble.

*As implemented 2026-10-09 (natter#243, natter#245):* `ClientProjection.turns` builds each `ChatTurn` with the `origin` and `createdAt` the fold stamped on its entry, so they reach `ClientViewState`, `ConversationViewModel.transcript`, the app's store record and `EngineFinalState.transcript` with no other change (H7 holds: both are `let`, there is no observer, and no revision counter moves for them). `ClientProjection(restored:)` seeds from the stored turns as they are; rows saved before these fields stay nil, and the snapshot that replays them is still recognised as those rows (`Projection.apply(.snapshot)`, which compares the fields too). `divergence` compares the two fields as well, and its `kind` gained `origin` and `created` (it labelled any difference after role and text `complete`); `describe` prints ` origin=…` and ` at=…` on a row that has them and nothing on one that does not, so an old row reads as before. The check stays strict, with no tolerance for the time: both sides hold a whole second (`NatterProtocol/README.md`, "A row's time is a whole second").

*As implemented 2026-10-11 (natter#135, the read-along highlight):* the bubble lights the
reply sentence being spoken. The owner's ask (2026-09-17) was to be able to find the place in
a longer reply by looking; the design of 2026-10-09 put the pieces here.
- **Where each sentence came from.** `replyBuffer` is a `NatterSpeech.SpokenSentenceBuffer`
  now, so each sentence keeps the raw range the filter gave its pieces. Every reply sentence is
  queued under its own `SpeechID` (`speakReplySentence`), and `ReadAlong` (pure, this module)
  remembers what it lights: its row and its raw range, or for `<say>` narration the block it
  narrates (ADR 0021 decision 7); narration of nothing on screen lights nothing.
- **Which row.** `VoiceSession` folds a delta's envelope into the projection before it applies
  the reducer's `replyText` effect, so at `replyText` the projection's open assistant row is the
  row the delta landed in (`ClientProjection.openReplyRowID`, read off the end: an open
  assistant row is always the last). That answers the design's open question without touching
  the conversation layer, whose row ids are not the client's anyway (`Projection` mints its own).
  The filter counts offsets from the start of a content block, so `ReadAlong` also remembers how
  much of the block came before the row opened: a row sealed mid-block (ADR 0021, "Offsets", not
  a case the CLI produces) starts its offsets at zero, and a sentence that straddles the seal
  lights its part in the later row.
- **When it moves and goes.** `spokenStart(id:)` lights the sentence (any other speech, an
  approval announcement or a `present` step, unlights, since the bubble would claim to be what
  is being said). A normal `spokenEnd(id:…)` leaves it lit until the next sentence starts, so it
  does not flicker between sentences, and it goes once the turn is over and no reply sentence is
  still queued (the end, a drop, or `noteTurnEnded`, whichever is last): a highlight on a
  finished reply asserts something false. A cancelled end leaves it where the speech stopped,
  until the next send (`noteSent`). Each of these acts only for the id lit last, because an old
  sentence's end can arrive after a new one has started. `replyDiscard` at a turn's end does not
  touch it: the last sentences are still playing then. `speechDropped(id:facts:)` is new and
  takes a dropped sentence out of the queue.
- **Off the wire.** `speakingChunk` reaches the app through `ClientViewState` and
  `ConversationViewModel` (assigned after the transcript, outside the order H4 constrains), and
  `viewVersion` moves only when it changes (`updateReadAlong`). Playback is this device's, like
  `micOpen`; no `ServerMessage` changed.
- **The approval path.** `spokenStart` and `spokenEnd` gained the id parameter and one line each,
  after the `speaking`, gate, tail and cooldown lines, which are unchanged; nothing the
  read-along keeps is read by `transcript`, `approvalAnswer` or the gate.
  `ReplySpeechNeverAnswersTests` changed only at those two call sites.
- **No scrolling**, by decision on the issue: the highlight is lit where the row is, on screen or
  not.

## Public surface

`VoiceClient`, `ClientEffect`, `TurnFacts`, `ConversationViewModel`, `SpeakingChunk` (natter#135),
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
path against a hand-fired deadline). `VoiceClient` has two tests of its own,
`VoiceClientReplyFilterTests` (part A, below) and `ReplySpeechNeverAnswersTests` (`.security`, 2026-10-10: a spoken reply sentence
cannot answer a parked ask; seven one-line breakages of `VoiceClient` and
`MicGatePolicy` each fail it). Its interception order is otherwise exercised end
to end by `NatterReplayTests/ReplayScenarioTests` (`backchannelIgnored`,
`speechBargeIn` and the rest of that suite).

*Added 2026-10-09 (ADR 0021, part A):* `VoiceClientReplyFilterTests` builds a `VoiceClient` over a
recording cue player and no devices and reads how many sentences its reply path queues: a fenced block or a
table queues none, narration queues one, an unclosed fence at the block end none, an unclosed `<say>` one,
what the filter held back is cut into sentences before the remainder, and `replyDiscard`,
`interruptPlayback` and `reset` each forget an open fence. Mutation-checked 2026-10-10 with the filter's
suite (see `Sources/NatterSpeech/README.md`).

*Added 2026-10-11 (natter#135):* `ReadAlongTests` (pure, `@testable`): a start lights its range
and the next moves it; a normal end does not unlight mid-turn; the highlight goes when the turn
is over and nothing is queued, whichever comes last, and a dropped last sentence counts; a
cancelled end stays through the turn's end until the next send; a late end of an earlier
sentence is ignored; other speech unlights; narration lights its block, or nothing; a row that
opens mid-block counts from where it opened, and a block end starts over; no open row lights
nothing. `ConversationViewModelSpeakingChunkTests`: the view model publishes the chunk a frame
carries, only when it moves. `ClientProjectionOpenReplyRowTests`: the open row is the assistant
row deltas land in, never a user row or a sealed one. Through the real pipeline it is
`NatterCompositionTests/VoiceSessionReadAlongTests`.
Mutation-checked 2026-10-11; the list is in natter#135's PR body.

## Open hazards

Carded in `docs/invariants/`: `INV-H4-apply-order`
(`ConversationViewModel.apply`), `INV-H7-no-observer` (the client-side twin
in `ClientProjection`), `INV-INTERCEPT-order` (`VoiceClient.transcript`). See
`docs/invariants/INDEX.md`.
