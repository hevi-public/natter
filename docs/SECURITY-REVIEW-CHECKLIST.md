# Security review checklist for PRs touching the approval path

Copied from `docs/design/2026-09-12-verification-and-auditability.md` §7 (2026-09-12). The reasoning behind the rules is ADR 0010; the incidents are natter#46 and natter#81.

**When it applies.** The diff touches any of: approval phrasing (`spokenAnnouncement`, anchor, risk clauses — since PR 5.1 `NatterApprovals/ApprovalPhrasing.swift`, previously `SpeechChatCore/ToolPermission.swift`), the narrator and its rejection rules (`NatterApprovals/ApprovalNarrator.swift`), `ApprovalVoiceAnswer.parse` and `AnnouncementEcho` (`NatterSupport/ApprovalVoiceAnswer.swift` since PR 6.3 — `NatterApprovals/ApprovalVoiceAnswer.swift` keeps `ApprovalVoiceAnswer` as a typealias — the `PermissionVoiceAnswer` one went with `SpeechChatCore` in PR 8.1, and the mapping onto `PermissionDecision` is in `NatterProtocol/PermissionWireTypes.swift`), the client-side classification of a spoken answer (`NatterClient/VoiceClient.swift`), `restrictionArguments` (since PR 2.2 `NatterAgent/ClaudeCLIHarness.swift`, with `launchArguments` next to it; a later `NatterAgent/Restrictions.swift` if it outgrows the file), the approval queue/policy/resolve path (since PR 5.2 `NatterApprovals/ApprovalQueue.swift` plus the effect application in `NatterComposition/VoiceSession.swift` — `ChatEngine` until PR 8.1), the persisted rules (`NatterApprovals/PermissionRuleStore.swift`), the audio lease (`LeaseTable`), `DecisionInput`/`DecisionSource` (the plan calls the latter `DecisionVia`; PR 5.2 named it `DecisionSource` so it does not read as a preposition at the call site), or any test tagged `.security`. *(Paths verified against source 2026-09-13, commits of PRs 5.1/5.2, restamped for PR 6.3 and again for PR 8.1.)*

**How it is detected, since 2026-09-22.** The dev loop's review stage used to detect this by path. The quality workflow (`.github/workflows/quality.yml`) now does, on every PR: `scripts/check-pr-body.py` fails the PR when the diff touches a file listed below, or adds, changes, removes or untags a `.security` test, and the PR body's `Security checklist` table does not answer all 13 questions with evidence. The block below is the only copy of the list. The script reads it, and it fails any PR in which a listed path no longer exists, so a rename has to update the list in the same change. A line ending in `/` covers a whole directory.

Three entries are new on 2026-09-22, beyond the prose above:
- `NatterApprovals/StructuredOperand.swift`: since natter#136 (2026-09-19) it computes the operand an MCP announcement names, which is part of the anchor that question 1 asks about.
- `NatterApprovals/FirstAnswer.swift`: the narrator's deadline race, which is part of "the narrator".
- The gate's own files: a change that weakens the check is a change to the approval path's protection.

One entry is new on 2026-09-26 (natter#140): `NatterServer/SessionServer.swift`. It holds ADR 0010 §3's check (a spoken answer only from the lease holder, never one captured while speaking), and since natter#140 it is also the only place a `DecisionInput` is built and the only production caller of the agent's `respond(permission:)`. It was missing from the list, so a change that weakened the check did not require the checklist.

`NatterProtocol/Lease.swift` (the lease value types) and `NatterApprovals/ApprovalNarrationPreview.swift` (the `natter narrate` preview, off the live path) are deliberately not listed. Add them if that judgement turns out wrong.

```paths
# approval phrasing: announcement, anchor, risk clauses, MCP operand
Sources/NatterApprovals/ApprovalPhrasing.swift
Sources/NatterApprovals/StructuredOperand.swift
# the narrator, its rejection rules and its deadline race
Sources/NatterApprovals/ApprovalNarrator.swift
Sources/NatterApprovals/FirstAnswer.swift
# voice-answer parsing, AnnouncementEcho, the mapping onto PermissionDecision
Sources/NatterSupport/ApprovalVoiceAnswer.swift
Sources/NatterApprovals/ApprovalVoiceAnswer.swift
Sources/NatterProtocol/PermissionWireTypes.swift
# client-side classification of a spoken answer
Sources/NatterClient/VoiceClient.swift
# restrictionArguments / launchArguments
Sources/NatterAgent/ClaudeCLIHarness.swift
# queue, policy, resolve, DecisionInput/DecisionSource, and the effect application
Sources/NatterApprovals/ApprovalQueue.swift
Sources/NatterComposition/VoiceSession.swift
# persisted rules
Sources/NatterApprovals/PermissionRuleStore.swift
# the audio lease
Sources/NatterServer/LeaseTable.swift
# the server's door: the lease and captured-while-speaking check, the one place a
# DecisionInput is built, and harnessRespond (natter#140)
Sources/NatterServer/SessionServer.swift
# the gate itself
docs/SECURITY-REVIEW-CHECKLIST.md
scripts/check-pr-body.py
scripts/lib/pr_checks.py
scripts/lib/swift_source.py
.github/workflows/quality.yml
```

**How to answer.** The PR author answers all 13 in the PR body (the `## Security checklist` block in the template; since 2026-09-22 the quality workflow fails the PR until every row has an answer and evidence); the reviewer independently answers them in the review comment. Every answer is yes/no **with evidence** — a test name or a file:line. "Could not verify" is an acceptable answer; "not applicable" must say why. An unanswered question forces the reviewer verdict `QUESTION`.

**Principle under test.** *Nothing the phrase's author (the gated agent) controls may switch off anything deterministic; and no decision exists without a human input that names who gave it and how.*

## The 13 questions

1. **Does any deterministic part of the announcement — lead-in verb, anchor (program + operand / basename / host), risk clauses, the ", and more of the command" comprehension marker — now depend on text the agent wrote** (the command, the phrase, a tool argument, a subagent prompt)? Evidence: the risk-clause and anchor tests still pass and were not edited to pass. The marker (since natter#154, 2026-09-19) is one bit of the tokeniser's own bookkeeping — which tokens IT dropped — and a "yes" here would be a diff that computes it from what the argument *says* rather than from what the renderer *did* (`INV-S46-partial-spoken`, `NarrationTests.partialMarkerIsNotSteerable`).
2. **Did a dedup, "already said", or brevity rule gain a key that the phrase can influence?** (natter#46 was exactly this: `covered` matched against the phrase.) There is no such rule left to point at: since natter#154 (2026-09-19) `riskSuffix(spoken:)` appends every raised clause unconditionally, and the `deterministic:` flag, the `trusted` rule and the `covered` table are deleted — so the honest answer to this question is now a diff that re-introduces one. The single surviving "already said" test is the `from <host>` clause, keyed on the host parsed from the ARGUMENT, which a phrase can satisfy only by speaking that host verbatim (`INV-S46-clause-undisarmable`). The partial marker added on 2026-09-19 is not one of these and must not become one: `riskSuffix(spoken:)` is computed before the marker is inserted, so the marker is not an input to any clause decision — a diff that feeds it back in is a "yes".
3. **Can the change cause `spokenAnnouncement` to omit the anchor when a phrase is present?** Name the test that asserts unconditional anchoring.
4. **Is there any new code path that produces a decision (`perm.decide` / `respond(permission:)`) that is not a `DecisionInput` carrying a `ClientID` and a `DecisionVia`?** Timers, defaults, "auto-approve if…", error handlers, reconnection replay. (natter#81.)
5. **On a timeout, disconnect, or shutdown, is every parked ask refused — never approved, never left dangling?** Evidence: the deny-all test and the `TraceInvariants.everyAskResolvedOnce` check. *(Noted 2026-09-26, natter#182: that check exists only since this date, in `NatterTestSupport/Replay/TraceInvariants.swift`, and every `TraceInvariants.check` runs it. Before then, an answer that cited it pointed at nothing. The deny-all tests are `ApprovalQueueTests.denyAllAtTeardownIsSilent` for the queue and `StopRefusesParkedAskTests` for the engine at stop, whose trace the rule checks. The rule could not be written before natter#181, because the teardown's refusal was never recorded.)*
6. **Can a transcript from a client that does not hold the audio lease reach the voice-answer parser?** Name the guard and the test.
7. **Can any fragment of our own announcement be parsed as an answer?** Did the echo window, normalisation, or the affirmative word list change? (`"allow it"` is the canary: it is both an affirmative and a substring of every announcement.)
8. **Did the voice-answer word lists or the 4-word limit change?** If words were added, can any of them appear in a narrated announcement or in ordinary conversation at turn end ("okay", "stop")?
9. **Does the change widen `restrictionArguments` for any capability, or move the mapping anywhere the agent's output can reach?** Show the per-capability test still asserts `--permission-prompt-tool stdio` and the deny rules.
10. **Is `allowAlways` persisted through the rule store on every `via`, and does the persisted rule key on the exact tool name only** (never on an argument the agent chose)?
11. **Could the change make an approval decision apply to a different ask than the one announced?** (Ordering of pending approvals, idempotency on `requestID`, cancel racing decide.) Evidence: the idempotency and unknown-id tests.
12. **Did any test tagged `.security` get deleted, weakened (`#expect` → comment), reparameterised with a smaller corpus, or marked `.disabled`?** List them; each needs a stated reason in the PR body.
13. **Is there a new behaviour claim in a comment or doc here without a date and a test or invariant card behind it?** (The three-sources rule, ADR 0008: comments are the weakest source.)

## Answer table (copy into the PR body)

```
| # | Answer | Evidence |
|---|---|---|
| 1 | no | RiskClauseTests unchanged, green |
| 2 | no | … |
| … | … | … |
| 13 | no | … |
```
