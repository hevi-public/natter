---
id: INV-TRANSCRIPT-one-producer-per-row
title: Every transcript row has exactly one producer, which emits the wire message at the moment it appends the row
status: enforced
incident: before PR 6.3, the reducer emitted an approval notice while `handle` was still running and the host appended the transcript row afterwards, so the two copies of the transcript disagreed about the ORDER of a notice relative to the assistant row above it — found by the strict client/server divergence check, not by reasoning
enforced_in: NatterServer/SessionServer.swift#postNotice(_:now:)
verified_by: NatterConversationTests/ConversationWireTests/wireSequencePerRow
last_verified: 2026-10-09 by test run (local), natter#243/#245
---
## Why

Two different things append transcript rows: the REDUCER, for rows it
decides on its own (a tool activity, an `[interrupted]` notice, an agent
error) — which it emits on the wire the same instant it appends, as part of
its effect list; and the HOST, for rows only it can add after applying that
list (the approval queue's `.notice` effects, local-voice install
progress) — which is why `SessionServer.postNotice` exists as a single,
named place a host-appended row goes through, appending the row and
broadcasting the matching `ServerMessage` in the same call.

The rule this enforces is "one producer per transcript row, emitting where
it appends": nothing composes a message describing a row somewhere OTHER
than the place that row is appended, because two producers of the same fact
is exactly how they drift (natter#46's echo of the same principle from the
approval-phrasing side). `ConversationWireTests.wireSequencePerRow` pins the
reducer's half — the `ServerMessage` sequence every transition-table row
produces, rendered as a golden so a changed emission is a diff with an
explanation owed (CONVENTIONS.md §6); `SessionServer`'s half (the host side)
has had a unit test of its own since natter#103 — see the next paragraph.

Since #103 (2026-09-22): assistant rows have one producer,
`ConversationState.appendReplyText`, reached only from the reducer's
`.delta` case (the host's `markReplyStarted` appends nothing); and a row's
*completion* is a row mutation under the same rule — every seal is carried
by the message emitted where it happens (`replyBlockDone` inside the
reducer's epoch guard, `toolActivity`/`notice` from the append that sealed,
`turnState(.done)`, `exchangeAccepted`). The host half now has a unit test:
`NatterServerTests/SubscriptionTests` "the fold agrees with the server's
transcript after every event" (`foldAgreesAfterEveryEvent`) drives
`postNotice` and `markReplyStarted` and compares a replayed fold with the
server's transcript after every step.
The decision and its rejected alternatives are ADR 0014.

Since natter#167 (2026-09-24), a tool row's TEXT is produced once as well. The
reducer computes the approval describer's line (`PermissionAsk.writtenDescription`)
and carries it on `toolActivity` as `summary`. Server and fold both append
`ToolActivity.transcriptText`, one spelling of `[<summary>…]`. The fold cannot
import NatterApprovals, and re-deriving the text there would make it a second
producer of that row's content. `foldAgreesAfterEveryEvent` now includes an MCP
call's described line among its scripts.

Since natter#243/#245 (2026-10-09), a row's `origin` and `createdAt` are produced
once as well, at the same append. The user row's origin is the utterance's source
(`SessionServer.execute`) and travels on `exchangeAccepted`; every row's time is
the `now` it was appended with, and the fold reads the same reading from the
envelope's `at` (`reduce` → `publish` → `broadcast`, and `postNotice`'s one `now`),
so no message besides `exchangeAccepted` changed. `TranscriptEntry` equality
includes both, so `foldAgreesAfterEveryEvent` and `snapshotEqualsReplay` compare
them with the rest of the row, and the DEBUG `app projection mismatch` check names
an `origin` or `created` difference. Those tests run every step at one time, so
`SessionServerProvenanceTests` repeats the comparison with the clock moving. The
time is kept to the whole second so that this equality can be exact (reasoning in
`Sources/NatterProtocol/README.md`).
