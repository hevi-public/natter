# NatterServer

> Verified against source: 2026-09-26, commit 6cf787a, by Claude (natter#140); display-channel note added 2026-09-28 over bac1aae by Claude (natter#202 phase B, ADR 0018); natter#204 notes added 2026-09-28 over cf07dcc by Claude (`present`, ADR 0018 decisions 6–7); natter#206 phase B notes added and restamped 2026-10-03 over a295276 by Claude (canvas `show`, the replay ring's display budget); natter#205 notes added and restamped 2026-10-03 over 81ae0e1 by Claude (`showDisplay` routes `showFile` and `step`); natter#211 note added and restamped 2026-10-03 over 99ca1f0 by Claude (`harnessSend(_:notes:)`); natter#243/#245 notes added and restamped 2026-10-09 over 72a1d02 by Claude (the utterance's source reaches the reducer, `postNotice` stamps its row)

## Purpose

`SessionServer`, the host of `NatterConversation`'s reducer and the source
of truth every client subscribes to. Owns the lease table (`LeaseTable` —
one holder, refuse without takeover, takeover) and replay from a cursor
inside the ring buffer (`ReplayBuffer`), with a snapshot fallback outside
its window. `SessionServer.postNotice` is the one place a HOST-appended
transcript row (as opposed to one the reducer appends itself) goes through
— `INV-TRANSCRIPT-one-producer-per-row`.

*As implemented 2026-09-26 (natter#140):* a person's approval enters the
system through one door. `handle(_:now:)` takes a `SessionServer.HostEvent`,
which mirrors `ConversationEvent` minus `.decision`, so the only way a
`DecisionInput` reaches the reducer is `receive` → `approvalDecision`, behind
ADR 0010 §3's check (lease holder, not `capturedWhileSpeaking`, a channel a
person uses). `harnessRespond(_:)` takes the queue's `ApprovalResponse` instead
of `allow: Bool`, so the agent cannot be handed a `true` that no authority
names (INV-S81). `scripts/check-architecture.py` rule 8 fails the build if a
`DecisionInput` is built, or `AgentHarness.respond(permission:)` called,
anywhere else in production source. Before this, both were public shortcuts
past the check; no in-tree caller used them.

*As implemented 2026-09-24 (natter#165):* `launchHarness()` picks the agent
session each launch resumes — the id the harness last reported
(`claudeSessionID`, set by its `ready` event), else the `resumeSessionID`
the server was built with — and hands it to the factory, whose type is now
`(_ resumeSessionID: String?) throws -> any AgentHarness`. Before, the host's
factory captured its construction-time id, so a Stop then Start of a chat
begun in this app run relaunched `claude` with no `--resume` and got a fresh
session. Every relaunch (Stop/Start, Start after the agent died or a start
failed) goes through this one call.

*As implemented 2026-09-22 (natter#103, ADR 0014):* `openTurns(now:)` became
`markReplyStarted(now:)` — the host's `ApprovalEffect.openTurn` now only says
`turnState(.streaming)` if the exchange has not produced anything yet and
appends NO row (assistant rows open on text only, in the reducer).
`postNotice`'s append seals the open assistant row first, so its `notice`
broadcast is that seal's wire form too. `closeTurnAtStop` broadcasts
`turnState(.done(.interrupted))` for any live exchange (it used to require an
open assistant row, which since #103 is nil between blocks and during a tool
call).

*As implemented 2026-09-17 (owner review of PR #130 in issue #132,
natter#TBD):* removed as unreachable with today's single in-process client —
`LeaseTable.renew`/`.release`/`.expire` and `SessionServer.renewLease`/
`.releaseLease`/`.expireLeases`/`.audioHolder` (the lease this table grants
now lives for the process, claimed once at start); `IdempotencyCache` and the
guard in `SessionServer.receive` (`Ack.Result.duplicate` had no production
producer); the `.stream` subscriber sink, the `AsyncStream`-returning
`subscribe(_:from:now:)` overload, and `subscriberCount` (only the `.direct`,
synchronous hand-off the in-process client uses is reachable). `claim`,
`holds`, `holder(of:)`, the `.direct` `subscribe`, and the replay ring are
unchanged — see ADR 0003's "As implemented" entry.

*As implemented 2026-09-28 (natter#202 phase B, ADR 0018):* `showDisplay(_:
now:)` is the agent-driven display channel's one entry point, called only
from `VoiceSession`'s own actor-isolated code, synchronously, after
`NatterDisplay`'s socket server has already verified the request's token —
this class never sees the socket, the token, or anything `NatterDisplay`
owns, only the already-authorized `DisplayCommand` value (`NatterProtocol`,
already a dependency). Assigns the command's panel (`showDiff` always
resolves to `PanelID.changes`, the one display surface this phase renders)
and broadcasts `ServerMessage.display`. No new architecture edge:
`PanelID`/`DisplayCommand`/`ServerMessage.display` all live in
`NatterProtocol`.

*As implemented 2026-09-28 (natter#204):* `showDisplay` is also how a
presentation step reaches the display: one `showDiff` carrying its `lines`,
sent at the step's own playback start, to the same `PanelID.changes`. No
code here changed beyond that doc comment.

*As implemented 2026-10-03 (natter#206 phase B, ADR 0019 item 8):*
`showDisplay(_:on:now:)` takes the panel the display socket resolved for a
canvas `show` (the agent's own, already validated, or one the socket server
minted) and broadcasts the show to it; with none it mints one
(`PanelID.mintCanvas()`). `showDiff` ignores it and still always goes to
`PanelID.changes`. `ReplayBuffer` gains a byte budget for retained `show`
data, `defaultDisplayDataBudget` = 8 MiB (`JSONValue.encodedByteCount` of
each show's data). An append that goes over it replaces the OLDEST retained
shows with `DisplayCommand.showElided` — the same envelope, `Seq`, panel,
template and title, no data — until it fits. Elided, not dropped, for the
reason the ring never coalesces: a missing envelope would be a hole in
`events(after:)`. Worst case is 8 MiB of show data plus 4,000 small
envelopes. Envelopes that fall out by count release their bytes. Only the
ring is affected: a live subscriber is sent every show whole.

*As implemented 2026-10-03 (natter#205):* `showDisplay` routes two more
commands. `showFile` draws into the requested or a minted canvas panel, like
`show`; its path has already passed `ReadScope.resolve` in `VoiceSession`.
`step(panel:focus:)`, a `present` step for a canvas panel, goes to the panel
it names. Neither is counted in the ring's `show` budget. `showFile` is a
path, and a step's `focus` is at most 4 KiB, so the ring's worst case grows
by at most 16 MiB (4 KiB × 4,000 envelopes; ADR 0019 item 8's note).

*As implemented 2026-10-03 (natter#211):* `harnessSend` takes `notes:`
(default none) and passes them to `AgentHarness.send(_:notes:)` and
nowhere else. The host fills them from its pending cut-off presentation
note. The reducer has already built the transcript row, `exchangeAccepted`
and the `SEND` line from the utterance alone, so no client sees a note.

*As implemented 2026-10-09 (natter#243, natter#245):* `execute` no longer drops `Utterance.source`: it hands `utterance.source.origin` (`NatterProtocol`, `voice` is `spoken`) to the reducer as `HostEvent.send(…, origin:)`. Neither `HostEvent.send` nor `ConversationEvent.send` has a default for it, because a caller that forgot to say would mark the turn unknown without anything noticing, and `HostEvent.send` is the one route a send takes in production; the value is optional only so a caller that does not know can say `nil`. `postNotice(_:now:)` stamps its row with the `now` it broadcasts the row's message with, and that one reading is what makes the client's copy of the row (stamped from the envelope's `at`) equal the server's. Nothing else in this module changed, no golden moved, and no snapshot or fixture changed bytes.

## Public surface

`SessionServer`, `LeaseTable`, `ReplayBuffer` (since natter#206 phase B with
`displayDataBudget`, `defaultDisplayDataBudget` and
`retainedDisplayDataBytes`).

## What it must never depend on

The three shared leaves plus `NatterConversation`, `NatterPersistence`,
`NatterApprovals`, `NatterAgent` (`architecture/modules.json`). It must not
depend on `NatterClient` or any client-side module — the server's own
`Projection`/envelope vocabulary (`NatterProtocol`) is what a client folds,
never the server importing the client's fold.

## Events it emits

No typed `EventKind` of its own; broadcasts `ServerMessage`s
(`NatterProtocol`) to subscribers and appends host-produced transcript
notices via `postNotice`; `markReplyStarted` (was `openTurns`) broadcasts the
host's `turnState(.streaming)` beside it and appends nothing.

## Tests that cover it

`Tests/NatterServerTests`: `LeaseTableTests` (claim, refuse, takeover, reclaim,
and reclaiming after natural expiry), `ReplayBufferTests`,
`SessionServerRoutingTests`, `HostEventTests` (each `HostEvent` reaches the
reducer as the event of the same name, natter#140), `HarnessLaunchResumeTests` (which session a
launch and a relaunch resume, natter#165), `SpokenDecisionTests` (a spoken
decision from a non-holder — `.security`), and in `ReplayAndSnapshotTests.swift`
`ReplayBufferTests` plus `SubscriptionTests` (against the `.direct` sink: the
`Projection(from: snapshot) == Projection(replaying: history)` equivalence,
idempotent replay, and since natter#103 "…for a reply split by a tool call",
"the fold agrees with the server's transcript after every event" — split
reply, tool-first, auto-allow through `markReplyStarted`/`postNotice`,
barge-in, continuation, error and stop — and "a subscriber that arrives by
snapshot mid-reply ends up where a replaying one does").

*Added 2026-10-03 (natter#206 phase B):* `ReplayBudgetTests` (the defaults;
oldest shows elided first, in place; `Seq` continuity and the elided marker's
fields; the marker through `WireCodec`; bytes released by count eviction; 35
largest shows at the default budget keep the newest 34 whole) and two
`SessionServerDisplayTests` (a show goes to the resolved panel and `showDiff`
ignores it; a show with none gets a fresh panel each time).

*Added 2026-10-03 (natter#205):* `SessionServerDisplayTests
.showFileAndStepPanels` (a `showFile` goes to the requested or a minted
canvas panel; a `step` to the panel it names).

*Added 2026-10-09 (natter#243, natter#245):* `SessionServerProvenanceTests` (an
utterance's source becomes the origin of its row on the server, on the wire and
in a snapshot; the fold equals the server after every step of a script whose clock
moves seven seconds a step — user, reply, tool line, the host's auto-allow line,
a typed turn, a barge-in; a snapshot client equals a replaying one; a posted notice
is stamped with the reading it is posted at). `HostEventTests` also checks the
origin reaches the reducer as given, `nil` included.

## Open hazards

Carded in `docs/invariants/`: `INV-TRANSCRIPT-one-producer-per-row`
(`SessionServer.postNotice`). See `docs/invariants/INDEX.md`.
