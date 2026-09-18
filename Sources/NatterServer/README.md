# NatterServer

> Verified against source: 2026-09-17, commit 3a06866, by Claude (issue #132,
> PR #130 review)

## Purpose

`SessionServer`, the host of `NatterConversation`'s reducer and the source
of truth every client subscribes to. Owns the lease table (`LeaseTable` —
one holder, refuse without takeover, takeover) and replay from a cursor
inside the ring buffer (`ReplayBuffer`), with a snapshot fallback outside
its window. `SessionServer.postNotice` is the one place a HOST-appended
transcript row (as opposed to one the reducer appends itself) goes through
— `INV-TRANSCRIPT-one-producer-per-row`.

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

## Public surface

`SessionServer`, `LeaseTable`, `ReplayBuffer`.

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

`Tests/NatterServerTests`: `LeaseTableTests` (claim, refuse, takeover, reclaim,
and reclaiming after natural expiry), `ReplayBufferTests`,
`SessionServerRoutingTests`, `SpokenDecisionTests` (a spoken decision from a
non-holder — `.security`), `SubscriptionTests` (in `ReplayAndSnapshotTests.swift`,
against the `.direct` sink), plus `ReplayAndSnapshotTests` itself (the
`Projection(from: snapshot) == Projection(replaying: history)` equivalence and
idempotent replay).

## Open hazards

Carded in `docs/invariants/`: `INV-TRANSCRIPT-one-producer-per-row`
(`SessionServer.postNotice`). See `docs/invariants/INDEX.md`.
