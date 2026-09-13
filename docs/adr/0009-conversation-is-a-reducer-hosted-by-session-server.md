---
status: accepted
date: 2026-09-12
deciders: Hevi, with Claude
---
# 0009. Conversation is a pure reducer hosted by `SessionServer`, not its own actor

## Context

The conversation — exchange queue, turn state machine, transcript, harness lifecycle, approval hosting — is "the unit that would become plural" for background spokes (natter#16, `natter-refactor.md`). The natural Swift shape for a plural, independently-lifecycled unit is an actor per conversation, and the target-architecture design document (`docs/design/2026-09-12-target-architecture.md` §D.2) drafted it that way as `actor Conversation`.

Two hazards from the actor refactor constrain the event path (`docs/actor-refactor-spec.md` Part C): **G2** — `handle()` must never gain an `await` (atomicity, and no re-coupling to the MainActor); **G3** — `stop()` must stay await-free so callers get post-stop truth. A `SessionServer` that routes a client message to a per-conversation actor would `await` that actor on every event, putting an await into exactly the path G2 protects, and making teardown ordering (deny-all before interrupt before kill) a cross-actor dance instead of a sequence of effects.

## Decision

`NatterConversation` exports a value type `ConversationState` and a pure function `ConversationReducer.reduce(&state, event, now) -> [Effect]`. `actor SessionServer` owns `[ConversationID: ConversationState]`, runs the reducer synchronously, and applies the returned effects: synchronous harness writes, stream yields, recorder calls, store calls. Narration is the one asynchronous effect and runs as a child `Task` that re-enters the server with a message — today's `announce`/`speakAnnouncement` pair, unchanged in shape. `inTurn` becomes `phase == .active(exchangeID)`; there is no boolean to forget. The transition table in the design document becomes rows of `NatterConversationTests`.

## Alternatives rejected

- **`actor Conversation` per conversation** (as drafted in the target-architecture doc). Rejected for v1 because it forces awaits into the event path (G2/G3) and buys nothing until conversations live in separate processes. The plan's wording: "No separate `Conversation` actor in v1." The reducer can be hosted by a per-conversation actor later without changing the reducer.
- **Keep conversation state inside the client's event loop** (today's shape). Rejected: the conversation is server-side by ADR 0001 — the server owns the turn and a client vanishing must not cancel work.
- **A class with locks.** Rejected: a pure reducer is trivially testable as a transition table with a manual clock and needs no locks at all; the actor boundary is the server's.

## Consequences

- A test asserts that no effect kind awaits; the event path stays synchronous by construction.
- Plurality is a dictionary key, not a new actor: a spoke is a second `ConversationState` with `role = .spoke(parent:)` and no audio subscriber.
- The target-architecture document's §D.2 and §E.1 rows describing `actor Conversation` are superseded by this ADR; the plan's §1.6 and §5 are authoritative. That document is kept as written (it is the record of the design session) with this ADR as the correction.
- If conversations ever move to separate processes, the reducer is unchanged and the host becomes the thing that changes.
- *Noted 2026-09-13, PR 8.1:* the host is `NatterComposition.VoiceSession` and `SessionServer` is still a `final class` on its executor (ADR 0003). The decision recorded here is also what decides where that host may live: a reducer whose output is a list of effects someone else applies puts `ConversationEffect` in the applier's module, and the applier also applies `ApprovalEffect` and `ClientEffect` — so it cannot be a client module. ADR 0012.
