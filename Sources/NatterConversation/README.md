# NatterConversation

> Verified against source: 2026-09-13, commit cf544c7, by Claude (PR 8.4)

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
`ServerMessage` sequence per transition-table row, golden-pinned).

## Open hazards

Carded in `docs/invariants/`: `INV-G2-handle-await-free` and
`INV-G3-stop-await-free` (the effect vocabulary this reducer's host relies
on), `INV-H7-no-observer` (`TranscriptLog`), `INV-DENYALL-before-interrupt`
(`ConversationReducer.bargeIn`). See `docs/invariants/INDEX.md`.
