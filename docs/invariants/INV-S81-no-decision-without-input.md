---
id: INV-S81-no-decision-without-input
title: No approval decision exists without a human input naming who gave it and how
status: enforced
incident: natter#81 — an approval accepted that nobody gave; "time alone answers an ask" was the shape of the gap
enforced_in: NatterApprovals/ApprovalQueue.swift#ApprovalResponse.allow
verified_by: NatterApprovalsTests/ApprovalQueueTests/timeAloneNeverAnswers
last_verified: 2026-09-13 by test run (local)
---
## Why

`ApprovalResponse.allow` is derived, never stored, from an `ApprovalAuthority`
— `.user(DecisionSource, PermissionDecision)`, `.standingRule`, or
`.refusedAll(reason:message:)` — and there is no initialiser that takes a
bare `Bool`, so `allow: true` cannot be written without naming what allowed
it. `ApprovalResponse.init` is `fileprivate`, so the only three values that
can ever appear in a `.respond` effect are the ones `ApprovalQueue` builds:
from a `DecisionInput` a person supplied, from a standing rule an earlier
person left, or from a deny-all everyone parked gets together. That is the
compiler's half of the property.

The half a compiler cannot check is that nothing time-dependent or
text-dependent EVER produces a `.respond` on its own: a timer, a default, an
expiring echo window, or a narration landing late. `timeAloneNeverAnswers`
drives every such operation `ApprovalQueue` has over ten minutes of
simulated clock and asserts not one `.respond` effect ever comes out —
`DecisionInput`/`ApprovalAuthority`'s cases `.policy`/`.interrupt`/
`.teardown`/`.timeout` from the plan's `DecisionVia` are deliberately NOT
representable here, because a standing rule and a deny-all are not answers
given by a person, and giving them a `DecisionSource` would make
`DecisionInput` constructible for exactly the case natter#81 is.
