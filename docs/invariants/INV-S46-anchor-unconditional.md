---
id: INV-S46-anchor-unconditional
title: The deterministic anchor (program + operand) is spoken ahead of any narrator phrase, unconditionally
status: enforced
incident: natter#46 — a steered narrator phrase disarmed the risk clause for a destructive command by sounding like it already covered it
enforced_in: NatterApprovals/ApprovalPhrasing.swift#spokenAnnouncement(object:)
verified_by: NatterApprovalsTests/NarrationTests/phraseCannotDisarmClause
last_verified: 2026-09-13 by test run (local)
---
## Why

The program name alone cannot separate `rm -rf ~/Projects` from
`rm -rf /tmp/cache` — "run rm" is true of both, and a steered phrase gets to
pick which one the listener imagines. `spokenAnchor` names the operand too
(for a command, the program and its first words; for a file tool, the
basename; for a fetch, the host), and `spokenAnnouncement(object:)` speaks it
ahead of any narrator-supplied phrase, unconditionally — the narrator's
words are attacker-steerable text (the agent chooses what to say about its
own tool call), and #46 is what trusting them for anything deterministic
costs.

`NarrationTests.phraseCannotDisarmClause` drives every raised-risk command
against a set of phrases designed to look like they already say the
dangerous thing, and asserts the anchor is present in the rendered line
regardless. `spokenAnchor` returns `nil` only where the argument holds
nothing unspoofable to name (an MCP call, a structured argument, a subagent
prompt) — prose the gated agent wrote, which is exactly what must never be
laundered into a position of trust.
