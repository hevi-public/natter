---
id: INV-H4
title: ConversationViewModel.apply assigns status → transcript → partialText, in that order
status: enforced
incident: CLI output corruption when a coalesced snapshot carried assistant growth and a fresh partial (actor refactor, 2026-08-26; actor-refactor-spec Part C)
enforced_in: NatterClient/ConversationViewModel.swift#apply(_:via:)
verified_by: NatterClientTests/ConversationViewModelApplyTests/applyOrderIsLoadBearing
last_verified: 2026-09-13 by test run (local)
---
## Why

The CLI renderer APPENDS to the current terminal line for transcript growth
and then blows the whole line away with `\r ESC[2K` for a partial. A
coalesced frame can carry both — assistant text that grew AND a fresh
partial — and the other order interleaves them and corrupts the output.
`status` goes first so the CLI's quit sink runs before the renderer touches
the terminal on a terminal `.failed` frame.

Asserted by OBSERVING the assignments rather than by reading the source: the
`@Published` projections fire `objectWillChange` in assignment order, so a
sink that records which property changed records the order
(`ConversationViewModelApplyTests.applyOrderIsLoadBearing`).

This was the hazard ledger's H4 row (`docs/archive/actor-refactor-spec.md` Part C)
and the plan's designated "first card with a test" (INDEX.md, pre-PR-8.4).
The enforcing type kept its actor-refactor name pattern through the
client/server split (plan §1.1, §B.7: "same field order rule (H4)").
