# NatterConversation

> Verified against source: 2026-09-24, commit a3944ba, by Claude (natter#167); ADR 0017 file-edit notes re-verified 2026-09-27 against f2c469f by Claude; natter#243/#245 notes added and restamped 2026-10-09 over 72a1d02 by Claude (`origin` on `send`, every row stamped with `now`)

## Purpose

The conversation state machine as a pure reducer (ADR 0009), hosted by
`NatterServer.SessionServer` rather than owning its own actor —
`ConversationReducer` takes `(inout ConversationState, ConversationEvent, now:)`
and returns `[ConversationEffect]`; every effect is one the host can carry
out without suspending (`INV-G2-handle-await-free`), which is the whole
trade ADR 0009 makes. `ConversationState` holds the transcript
(`TranscriptLog`, `INV-H7-no-observer`), the turn in flight, and speech
facts (`SpeechFacts`). `TranscriptLog` was moved verbatim out of
`SpeechChatCore/UIBridge.swift` in PR 5.3.

*As implemented 2026-09-22 (natter#103, ADR 0014):* the transcript holds one
assistant row per content block. `ConversationState.appendReplyText`, reached
only from the reducer's `.delta` case, is the one thing that opens an
assistant row, and only for non-empty text; every block end the reducer acts
on (in turn, live speech epoch) seals it, and so does every notice append
(`appendNotice` seals first), send, turn end, barge-in and stop — so an open
assistant row is always the transcript's last row. `replyStarted` (formerly
`turnsAppended`) is the once-per-exchange `sent → streaming` flag and no
longer implies a row; `replyTurnIDs` lets a continuation withdraw every reply
row of the exchange.

*As implemented 2026-09-24 (natter#167):* the `.toolUse` case carries the
call's argument and writes its row as the approval describer says it —
`PermissionAsk.writtenDescription(toolName:rawArgument:rawArgumentIsStructured:)`
from `NatterApprovals`, an edge this module already had — so `[issue_write…]`
reads `[use GitHub to issue write: update issue 126, …]`. The text is computed
here once and emitted on `ToolActivity.summary`; the row is
`ToolActivity.transcriptText(summary:)`, the spelling the client fold uses too.

*As implemented 2026-09-27 (ADR 0017):* the `.toolUse` case passes its `fileEdit` through, unchanged, onto the `ToolActivity` it emits. The transcript row is the same one-line notice whether or not an edit is attached.

*As implemented 2026-10-09 (natter#243, natter#245):* the reducer stamps each row as it appends it. `ConversationEvent.send` takes `origin: TurnOrigin?` with no default, so a caller cannot leave it out by accident (the transition table says `origin: nil`, which is why `wire-transitions.golden` is as it was; the one production route, `SessionServer.HostEvent.send`, has no default either). The user row gets `origin` and `createdAt: now`, and `ExchangeAccepted` gets `origin`. `ConversationState.appendReplyText(_:now:)` and `appendNotice(_:now:)` take the `now` of the event being reduced and stamp the row they open or add; `TranscriptLog.appendText` and `markComplete`, the only things that touch a row afterwards, cannot reach the stamp (`ChatTurn.origin` and `createdAt` are `let`). No clock is read here: the stamp is a function of the injected `now`, cut to the whole second by `ChatTurn.init` (`NatterProtocol/README.md` says why). A restored transcript is seeded as stored, so rows saved before these fields stay nil. Both goldens are byte-identical. Tests: `ConversationProvenanceTests`, standalone for the reason `ConversationBlockSealTests` is.

## Public surface

`ConversationReducer`, `ConversationState`, `ConversationEvent`,
`ConversationEffect`, `SpeechFacts`, `TranscriptLog`.

## What it must never depend on

The three shared leaves plus `NatterAgent` and `NatterApprovals`
(`architecture/modules.json`) — it needs `NatterAgent` for `HarnessEvent`
and `NatterApprovals` for `DecisionInput`/`ApprovalEffect`, both of which
its own event/effect vocabulary is built from. It must not depend on
`NatterServer`, `NatterClient` or any client-side module — the reducer is
transport- and UI-agnostic by construction, which is what makes it testable
with a `Date` and nothing else.

## Events it emits

No typed `EventKind`; `.log(String)` effects (4 literal call sites in
`ConversationReducer.swift`) become `.raw` prose (`BARGE-IN`, `CONTINUE`,
the interrupt-ack lines) once the host applies them. `.emit(ServerMessage)`
effects go out over the wire (`NatterProtocol.ServerMessage`), pinned by
`ConversationWireTests`.

## Tests that cover it

`Tests/NatterConversationTests`: `ConversationTransitionTests` (the §D.2
transition table as parameterised rows, including
`denyAllPrecedesTheInterrupt`), `ConversationEffectTests` (the G2 structural
property — no effect kind requires an await), `ConversationWireTests` (the
`ServerMessage` sequence per transition-table row, golden-pinned),
`ConversationBlockSealTests` (natter#103: rows open on text only, seal at
every block end inside the epoch guard, tool notices land between the
bubbles of a split reply, and an open assistant row is always the last row).
`ConversationProvenanceTests` (natter#243, natter#245: the origin on the user row
and on `exchangeAccepted`, none on any other row, every row stamped with the
`now` it was appended at and left alone by deltas and seals, a fractional reading
cut to its second, restored rows not back-filled).

## Open hazards

Carded in `docs/invariants/`: `INV-G2-handle-await-free` and
`INV-G3-stop-await-free` (the effect vocabulary this reducer's host relies
on), `INV-H7-no-observer` (`TranscriptLog`), `INV-DENYALL-before-interrupt`
(`ConversationReducer.bargeIn`), `INV-TRANSCRIPT-one-producer-per-row`
(since natter#103 the reducer's `.delta` case, through
`ConversationState.appendReplyText`, is the sole producer of assistant rows,
and every seal is carried by the wire message emitted where it happens). See
`docs/invariants/INDEX.md`.
