---
id: INV-S46-clause-undisarmable
title: A narrator phrase can never disarm a raised risk clause, even one it appears to already cover
status: enforced
incident: "\"Delete temporary cache entries\" matched the \"delet\" prefix and disarmed the clause for an `rm -rf ~/Projects`" (natter#46)
enforced_in: NatterApprovals/ApprovalPhrasing.swift#riskSuffix(spoken:deterministic:)
verified_by: NatterApprovalsTests/NarrationTests/phraseCannotDisarmClause
last_verified: 2026-09-19 by test run (local), natter#136
---
## Why

`riskSuffix` only lets the `covered` dedup drop a clause when `deterministic`
is true — that is, when `spoken` is entirely this type's own words, with no
narrator text in it. When a narrator phrase speaks, every raised clause is
appended regardless of whether the phrase's own wording happens to overlap
one, and the accepted price is a redundant-sounding sentence ("delete the
build folder, deleting files") rather than a silently dropped warning.

Since 2026-09-19 (natter#136) `deterministic` is ANDed with `!isMCP` inside
`riskSuffix` itself, not at its call site, because an MCP announcement now
contains field names the gated agent chose — a field named `remove_stale`
would otherwise have matched the "remov" prefix and dropped "deleting files"
from a call that deletes files. The same change narrows which text the shell
clauses are computed over for an MCP ask (the command-shaped fields only,
`StructuredOperand.commandText`): tokenising the whole argument object let a
commit message reading "rm -rf the old build dir with sudo" announce itself
"as root and deleting files", and a clause nobody believes protects no one.
`StructuredOperandTests` asserts both directions — a reassuring field name
never drops a clause, and a genuine `mcp__shell__run` still raises one.

The one thing that IS allowed to dedup a clause it already conveys is this
type's own deterministic fallback object (`deterministicDedupStillWorks` in
`NarrationTests`) — because that text is not attacker-steerable, only the
narrator's paraphrase is. `phraseCannotDisarmClause` is the same test as
`INV-S46-anchor-unconditional`'s: one property is "the anchor always speaks",
the other is "the clause always speaks", and both are asserted from the same
table of raised commands crossed with disarming-looking phrases.
