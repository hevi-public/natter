---
id: INV-S46-clause-undisarmable
title: A raised risk clause is always spoken — nothing, ours or the narrator's, can disarm one
status: enforced
incident: "\"Delete temporary cache entries\" matched the \"delet\" prefix and disarmed the clause for an `rm -rf ~/Projects`" (natter#46)
enforced_in: NatterApprovals/ApprovalPhrasing.swift#riskSuffix(spoken:)
verified_by: NatterApprovalsTests/NarrationTests/phraseCannotDisarmClause
last_verified: 2026-09-19 by test run (local), natter#154
---
## Why

`riskSuffix` appends every clause the ARGUMENT raises, whoever wrote the
spoken object. The accepted price is a redundant-sounding sentence ("run rm
build, deleting files") rather than a silently dropped warning.

The clause a narrator phrase appears to cover was never allowed to drop —
that is the #46 incident. Since 2026-09-19 (natter#154) neither is the clause
OUR OWN object appears to cover, which is the last case there was. Owner's
decision, that day: *"Let's say the risk all the time. We want the solution to
be safe and bulletproof first. We can lower the guards later if it's too
annoying."* The dedup it removes was about brevity, not safety — our own words
are not attacker-steerable — but it assumed "rm" is heard as deletion at
speech rate, which is true of the owner and not safe to assume of a beta
tester. `rm -rf build` therefore announced itself *"The agent wants to run rm
build. Allow it?"*, and because the clauses are speech-only until #153 there
was then nothing anywhere, screen or ear, saying the command deletes. A guard
can be lowered again on evidence that it is annoying; the reverse order is not
available.

What this bought, beyond the warning itself: the property is now true by
construction. There is no `deterministic:` parameter, no `trusted` flag and no
`covered` table left to re-arm — all three were deleted in the same change
because nothing read them any more (ADR 0010's 2026-09-17 amendment: callerless
code with green tests is one enforced rule and one tested rule, not defence in
depth). The `trusted = deterministic && !isMCP` rule natter#136 added on
2026-09-19 is gone with them; the MCP hazard it answered — a field named
`remove_stale` dropping "deleting files" — cannot arise where nothing drops
anything.

natter#136's OTHER half stands and is the reason this card still names MCP:
the shell clauses are computed over the command-shaped fields of an MCP
argument object only (`StructuredOperand.commandText`), never the whole of it.
Tokenising all of it let a commit message reading "rm -rf the old build dir
with sudo" announce itself "as root and deleting files", and a clause nobody
believes protects no one. `StructuredOperandTests` asserts both directions — a
reassuring field name never drops a clause, and a genuine `mcp__shell__run`
still raises one.

One "already said" test survives in `riskSuffix`, and it is deliberately not
this hazard: the `from <host>` clause is skipped when the sentence already
contains the host. `reached` is derived from the argument, so the only phrase
that suppresses it is one that speaks the true host verbatim — which is the
whole of what the clause had to say. A plausible-sounding paraphrase cannot
satisfy it the way "delete temporary cache entries" satisfied the "delet"
prefix.

`phraseCannotDisarmClause` is the same test as `INV-S46-anchor-unconditional`'s:
one property is "the anchor always speaks", the other is "the clause always
speaks", and both are asserted from the same table of raised commands crossed
with disarming-looking phrases. `noObjectDedupsAClause` (was
`deterministicDedupStillWorks`, rewritten 2026-09-19) pins the half that used
to be the exception.
