# NatterServer

> Verified against source: 2026-09-13, commit cf544c7, by Claude (PR 8.4)

## Purpose

`SessionServer`, the host of `NatterConversation`'s reducer and the source
of truth every client subscribes to. Owns the lease table (`LeaseTable` —
one holder, refuse without takeover, takeover, expiry frees and broadcasts,
renew extends, release), idempotency (`IdempotencyCache`, same `MessageID`
twice yields one reducer event and a cached ack), and replay from a cursor
inside the ring buffer (`ReplayBuffer`), with a snapshot fallback outside
its window. `SessionServer.postNotice` is the one place a HOST-appended
transcript row (as opposed to one the reducer appends itself) goes through
— `INV-TRANSCRIPT-one-producer-per-row`.

## Public surface

`SessionServer`, `LeaseTable`, `IdempotencyCache`, `ReplayBuffer`.

## What it must never depend on

The three shared leaves plus `NatterConversation`, `NatterPersistence`,
`NatterApprovals`, `NatterAgent` (`architecture/modules.json`). It must not
depend on `NatterClient` or any client-side module — the server's own
`Projection`/envelope vocabulary (`NatterProtocol`) is what a client folds,
never the server importing the client's fold.

## Events it emits

No typed `EventKind` of its own; broadcasts `ServerMessage`s
(`NatterProtocol`) to subscribers and appends host-produced transcript
notices via `postNotice`.

## Tests that cover it

`Tests/NatterServerTests`: `LeaseTableTests` (the five lease rows),
`ReplayBufferTests`, `SessionServerRoutingTests`, `SpokenDecisionTests` (a
spoken decision from a non-holder — `.security`), `SubscriptionTests`, plus
`ReplayAndSnapshotTests` (the `Projection(from: snapshot) ==
Projection(replaying: history)` equivalence and idempotent replay).

## Open hazards

Carded in `docs/invariants/`: `INV-TRANSCRIPT-one-producer-per-row`
(`SessionServer.postNotice`). See `docs/invariants/INDEX.md`.
