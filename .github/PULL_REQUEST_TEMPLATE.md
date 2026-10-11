<!--
Conventions: CONVENTIONS.md §7. Lead with why this shape and not another; the
diff already says what changed. Bots @-mention the owner in every PR body.
-->

@hevi-public

## Why

<!-- What prompted this and why this shape rather than another. Link the issue
     and any ADR. Decisions made while implementing go here with their reasoning,
     not just their conclusion. State uncertainty as uncertainty. -->

## What

<!-- The change, briefly. Anything changed as a side effect of the main fix is
     called out explicitly — those are the changes reviewers miss. Anything you
     deliberately left alone, and unrelated things you noticed but did not fix. -->

## Quality deltas

<!-- The quality workflow posts the report (scripts/quality-delta.sh) as a PR
     comment. Every WORSE row needs a row here naming the function and its
     file, with the reason in the last column: why the added size or
     complexity is the right trade. Since 2026-09-22 a WORSE row without one
     fails the quality check (scripts/check-pr-body.py, ADR 0007 as amended);
     edit this description and the check re-runs. -->

| function | file | NLOC before→after | CCN before→after | verdict | reason (if WORSE) |
|---|---|---|---|---|---|
| | | | | | |

## Verification

<!-- What you ran, what it said, by whom, on which machine. Be honest:
     "swift build and swift test pass; not verified live" is a useful sentence,
     a false claim of testing is not. Name the probes (verify-*.sh / probe-*.sh)
     that were run and the ones a human still has to run (mic, window server,
     claude auth, FoundationModels) — those cannot run on CI. -->

- `swift build`:
- `swift test`:
- `scripts/check-warnings.sh <base>` (new warnings, which a green build does not show; CONVENTIONS §4):
- `scripts/check-architecture.py`:
- Probes run (which, by whom, on which machine):
- Probes a human still needs to run:

## Security tests

<!-- Required when the diff changes, removes or untags a `.security` test, or
     changes a file that holds one or a fixture such a file loads
     (CONVENTIONS §6; checked by scripts/check-pr-body.py). Name each changed,
     removed or untagged test with the reason. Write "none" if no such file
     changed, or delete the section. -->

## Docs

<!-- A change that invalidates a doc corrects the doc in the same PR
     (CONVENTIONS.md §1). List the notes, READMEs, ADRs or invariant cards you
     corrected or restamped. "None needed" is fine only if it is true. Behaviour
     claims you added carry a date and how they were established. -->

-

<details>
<summary><h2>Security checklist</h2> (required if the diff touches the approval path — see <code>docs/SECURITY-REVIEW-CHECKLIST.md</code>)</summary>

<!-- Delete this block only if the diff touches none of: approval phrasing,
     narrator, voice-answer parsing, restrictionArguments, approval queue/policy/
     resolve, the audio lease, DecisionInput/DecisionVia, or any .security test.
     Otherwise answer all 13 with evidence. An unanswered question is a QUESTION
     verdict. Since 2026-09-22 the quality check fails the PR until all 13
     rows have an answer and evidence when the diff touches a path listed in
     docs/SECURITY-REVIEW-CHECKLIST.md or a `.security` test. -->

| # | Answer | Evidence |
|---|---|---|
| 1 | | |
| 2 | | |
| 3 | | |
| 4 | | |
| 5 | | |
| 6 | | |
| 7 | | |
| 8 | | |
| 9 | | |
| 10 | | |
| 11 | | |
| 12 | | |
| 13 | | |

</details>
