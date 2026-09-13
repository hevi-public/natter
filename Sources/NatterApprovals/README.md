# NatterApprovals

> Verified against source: 2026-09-13, commit cf544c7, by Claude (PR 8.4)

## Purpose

The tool-permission approval path end to end: announcement phrasing
(`ApprovalNarrator`, `ApprovalNarrationPreview` — the deterministic template
and the on-device paraphrase, both `natter narrate` prints), the pending-ask
state machine (`ApprovalQueue`, extracted from `ChatEngine` in PR 5.2 as a
value type with no clock/actor/harness/audio — every operation takes `now`
and returns an ordered `[ApprovalEffect]`), the persisted rule store
(`PermissionRuleStore`/`PermissionRuleFile`, on `NatterPersistence` since PR
7.4), and the spoken-answer classifier's decision mapping
(`VoiceAnswerOutcome`). Two security properties this module exists to make
checkable rather than merely true by inspection: **natter#46** — nothing the
gated agent controls may switch off anything deterministic in an
announcement — and **natter#81** — no approval decision exists without a
human input naming who gave it and how (`DecisionInput`/`DecisionSource`).

## Public surface

`ApprovalQueue`, `ApprovalEffect`, `ApprovalAuthority`, `ApprovalResponse`,
`DecisionInput`, `DecisionSource`, `ApprovalCue`, `FirstAnswer`/`NarrationRace`,
`ApprovalNarrator`, `ApprovalNarrationPreview`, `ApprovalResolved`,
`ToolDecisionRecord`, `VoiceAnswerOutcome`, `PermissionRuleStore`,
`PermissionRuleFile`.

## What it must never depend on

The three shared leaves plus `NatterPersistence`
(`architecture/modules.json`). It must not depend on `NatterAgent` in
production code — the narration fixtures in its test target build a
`PermissionAsk`/`ClaudePermissionRequest` the same way `natter narrate` does,
but that reach-across is a `testExtra` exception for the test target only,
not an edge this module's own source may use.

## Events it emits

No typed `EventKind` yet; the `perm ASK`/`perm decide`/`perm allowOnce`/
`perm narrate`/`perm hold cue`/`perm deny-all` prose family is built here as
`.log(String)` (`ApprovalQueue.swift`, 6 literal call sites) and written by
the host as `.raw` (`NatterComposition/VoiceSession.swift`).

## Tests that cover it

`Tests/NatterApprovalsTests`: `ApprovalQueueTests` (24 tests, 13 `.security`
— the #81 properties, spoken-answer authority, always-allow persistence
across all three channels), `NarrationTests` (all 18 rows of
`scripts/verify-narration.sh`'s table, plus the #46 risk-clause and anchor
security tests), `PermissionRuleStoreTests`.

## Open hazards

Carded in `docs/invariants/`: `INV-S46-ANCHOR-UNCONDITIONAL`
(`ApprovalNarrator`), `INV-S46-CLAUSE-UNDISARMABLE` (`ApprovalNarrator`),
`INV-S81-NO-DECISION-WITHOUT-INPUT` (`ApprovalQueue`/`ApprovalAuthority`),
`INV-DENY-ALL-BEFORE-INTERRUPT` (`ApprovalQueue.denyAll`, which the reducer
must call before an interrupt is acknowledged). See
`docs/invariants/INDEX.md`.
