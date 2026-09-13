---
id: INV-S46-clause-undisarmable
title: A narrator phrase can never disarm a raised risk clause, even one it appears to already cover
status: enforced
incident: "\"Delete temporary cache entries\" matched the \"delet\" prefix and disarmed the clause for an `rm -rf ~/Projects`" (natter#46)
enforced_in: NatterApprovals/ApprovalPhrasing.swift#riskSuffix(spoken:deterministic:)
verified_by: NatterApprovalsTests/NarrationTests/phraseCannotDisarmClause
last_verified: 2026-09-13 by test run (local)
---
## Why

`riskSuffix` only lets the `covered` dedup drop a clause when `deterministic`
is true — that is, when `spoken` is entirely this type's own words, with no
narrator text in it. When a narrator phrase speaks, every raised clause is
appended regardless of whether the phrase's own wording happens to overlap
one, and the accepted price is a redundant-sounding sentence ("delete the
build folder, deleting files") rather than a silently dropped warning.

The one thing that IS allowed to dedup a clause it already conveys is this
type's own deterministic fallback object (`deterministicDedupStillWorks` in
`NarrationTests`) — because that text is not attacker-steerable, only the
narrator's paraphrase is. `phraseCannotDisarmClause` is the same test as
`INV-S46-anchor-unconditional`'s: one property is "the anchor always speaks",
the other is "the clause always speaks", and both are asserted from the same
table of raised commands crossed with disarming-looking phrases.
