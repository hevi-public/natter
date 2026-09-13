---
id: INV-TRANSCRIPT-one-producer-per-row
title: Every transcript row has exactly one producer, which emits the wire message at the moment it appends the row
status: enforced
incident: before PR 6.3, the reducer emitted an approval notice while `handle` was still running and the host appended the transcript row afterwards, so the two copies of the transcript disagreed about the ORDER of a notice relative to the assistant row above it — found by the strict client/server divergence check, not by reasoning
enforced_in: NatterServer/SessionServer.swift#postNotice(_:now:)
verified_by: NatterConversationTests/ConversationWireTests/wireSequencePerRow
last_verified: 2026-09-13 by test run (local)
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
has no unit test of its own yet, which this card states rather than hides.
