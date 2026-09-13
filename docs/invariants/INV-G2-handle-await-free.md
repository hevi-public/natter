---
id: INV-G2
title: The event loop's handle() never gains an await
status: enforced
incident: an await inside `handle` re-couples the event loop to the scheduler and breaks the atomicity every other hazard (G1, H1, H2, H8) assumes — actor-refactor hazard ledger, Part C
enforced_in: NatterComposition/VoiceSession.swift#handle(_:)
verified_by: NatterConversationTests/ConversationEffectTests/noEffectRequiresAnAwait
last_verified: 2026-09-13 by test run (local)
---
## Why

`handle(_:)` is declared as an ordinary synchronous function, so the compiler
already refuses an `await` inside it directly — but that alone does not keep
the property true as the code evolves, because `handle` also applies
`[ConversationEffect]` returned by `NatterConversation.ConversationReducer`,
and any effect kind that could only be carried out by suspending would put
an `await` back into the path through a call one level down.

ADR 0009 trades a per-conversation actor for exactly this: the reducer is a
pure value type, and every effect it can produce is one of a small,
enumerated set the host can always apply without suspending — synchronous
harness writes (`AgentHarness`'s control methods are non-async by contract),
stream yields, an actor-local assignment, or a recorder call.
`ConversationEffectTests.noEffectRequiresAnAwait` drives every sampled
`ConversationEffect` case through `EffectKind.requiresAwait` and asserts it
is always `false`; `EffectKind`'s switch is exhaustive over
`ConversationEffect`, so a new case that could not honestly answer `false`
fails to compile rather than silently reintroducing the hazard.
