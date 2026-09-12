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

<!-- Paste or summarise quality-delta.md for touched files. Every WORSE row must
     be explained here: why the added size/complexity is the right trade. A WORSE
     row with no explanation defaults the review verdict to QUESTION (ADR 0007).
     If the script has not run, say so rather than leaving this blank. -->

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
- `scripts/check-architecture.py`:
- Probes run (which, by whom, on which machine):
- Probes a human still needs to run:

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
     verdict. -->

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
