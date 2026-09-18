# NatterApprovals

> Verified against source: 2026-09-17, commit 3a06866, by Claude (PR #132)

## Purpose

The tool-permission approval path end to end: announcement phrasing
(`ApprovalNarrator`, `ApprovalNarrationPreview` — the deterministic template
and the on-device paraphrase, both `natter narrate` prints), the pending-ask
state machine (`ApprovalQueue`, extracted from `ChatEngine` in PR 5.2 as a
value type with no clock/actor/harness/audio — since PR #132 no operation
takes a `now` either; each returns an ordered `[ApprovalEffect]` from its
arguments and the parked list alone), and the persisted rule store
(`PermissionRuleStore`/`PermissionRuleFile`, on `NatterPersistence` since PR
7.4). Two security properties this module exists to make checkable rather
than merely true by inspection: **natter#46** — nothing the gated agent
controls may switch off anything deterministic in an announcement — and
**natter#81** — no approval decision exists without a human input naming who
gave it and how (`DecisionInput`/`DecisionSource`).

Classifying an utterance is NOT here. `ApprovalVoiceAnswer.parse` and the
own-announcement echo window are `NatterSupport`'s (PR 6.3) and the guard that
uses them is `NatterClient.VoiceClient.approvalAnswer`, because the client owns
the microphone and must consume a spoken "yes" before it becomes a barge-in.
`ApprovalQueue.voiceAnswer`/`typedAnswer` and `VoiceAnswerOutcome` were this
module's copy of that rule, callerless since 6.3 and deleted in PR #132 — their
`.security` tests went on passing with the live guard removed, which is why the
property is now asserted against the live path in
`NatterCompositionTests/AnnouncementEchoNeverAnswersTests`.

## Public surface

`ApprovalQueue`, `ApprovalEffect`, `ApprovalAuthority`, `ApprovalResponse`,
`DecisionInput`, `DecisionSource`, `ApprovalCue`, `FirstAnswer`/`NarrationRace`,
`ApprovalNarrator`, `ApprovalNarrationPreview`, `ApprovalResolved`,
`ToolDecisionRecord`, `PermissionRuleStore`, `PermissionRuleFile`.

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

`Tests/NatterApprovalsTests`: `ApprovalQueueTests` (18 tests, 9 `.security`
— the #81 properties, the deny-all rules, always-allow persistence across all
three channels), `NarrationTests` (all 18 rows of
`scripts/verify-narration.sh`'s table, plus the #46 risk-clause and anchor
security tests), `PermissionRuleStoreTests`.

## Open hazards

Carded in `docs/invariants/`: `INV-S46-ANCHOR-UNCONDITIONAL`
(`ApprovalNarrator`), `INV-S46-CLAUSE-UNDISARMABLE` (`ApprovalNarrator`),
`INV-S81-NO-DECISION-WITHOUT-INPUT` (`ApprovalQueue`/`ApprovalAuthority`, plus
the client guard the card's body names),
`INV-DENY-ALL-BEFORE-INTERRUPT` (`ApprovalQueue.denyAll`, which the reducer
must call before an interrupt is acknowledged). See
`docs/invariants/INDEX.md`.
