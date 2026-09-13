---
id: INV-H7
title: No didSet/property observer on a transcript array; revision counters bump only inside its own mutators
status: enforced
incident: an observer on the transcript array would force a full COW copy on every in-place `turns[i].text += delta` (~100x/s during a reply) — a performance regression the actor refactor's hazard ledger recorded as H7
enforced_in: NatterConversation/TranscriptLog.swift#turns
verified_by: NatterClientTests/ClientProjectionTests/revisions
last_verified: 2026-09-13 by test run (local)
---
## Why

`TranscriptLog` (server side) and `ClientProjection` (client side,
`NatterClient/ClientProjection.swift`) both implement the same rule: `turns`
is `private(set)`, so nothing outside the type can change its content, and
`revision`/`structureRevision` bump only inside the type's own mutators
(`append`, `remove`, the text-growth path, `markComplete`). Deliberately NO
`didSet` and no property observer anywhere on the array — an observer would
force a full copy-on-write duplication of the whole array on every in-place
text delta, which arrives at streaming-reply speed.

The revision counters are what snapshot coalescing on the client is built
on, so a counter that moved for the wrong reason (or failed to move) would
silently corrupt what a coalesced UI frame renders — the same failure mode
INV-H4 pins from the other side.

`ClientProjectionTests.revisions` verifies the client-side twin of this rule
end to end (the counters move exactly when the transcript does, and not
otherwise); `TranscriptLog` has no test of its own yet — a card with the gap
visible is the point of writing it down (CONVENTIONS.md §2).
