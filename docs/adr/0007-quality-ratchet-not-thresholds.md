---
status: accepted
date: 2026-09-12
deciders: Hevi, with Claude
---
# 0007. Quality ratchet, not thresholds; measure mechanically, judge conversationally

## Context

The dev loop's gate is `swift build` plus `verify-narration.sh` — binary and behavioural. It answers "does it work", never "is it well made" (`natter-dev-loop.md`). A language-model reviewer notices ugly code inconsistently. The obvious fix, lint thresholds that fail the build, has a known failure mode: metrics become targets the moment they gate anything, and an agent is far better at satisfying a metric than a human is — assertion-free tests, a function split into two meaningless halves, code that scores well and reads badly. And absolute thresholds on a repository that already holds a 2,830-line actor would fail everything or force a fake pass.

Hevi's formulation (2026-08-31): **every change should leave the code a little better than it found it, and must never leave it worse without saying so.**

## Decision

1. **Gate only what is unambiguously true or false:** build, tests, dependency direction, generated-file equality, the `legacyV5` list shrinking. Warnings-as-errors on Swift 6 modules counts as binary.
2. **Measure the rest mechanically and report deltas, never absolutes:** `scripts/quality-delta.sh base head` runs `lizard` on both trees and emits per-function NLOC/CCN before→after for touched files, file-length deltas, diff size, "code changed but no test changed", `.note(...)` count, Swift 5 targets remaining. Rows are `better`, `new` or `WORSE`. The script always exits 0.
3. **Judge conversationally:** the reviewer receives the table with the instruction "for every WORSE row, either quote the PR body's stated reason or ask for one". A PR with a `WORSE` row and no `## Quality deltas` section defaults to verdict `QUESTION`. An argued regression is fine; a silent one is not.
4. Trend is appended to `docs/metrics/quality.jsonl` on merge so the ratchet is visible over time.
5. SwiftLint is deferred (every rule is an opinion, and a style gate burns an agent run on a lint error); `periphery` dead-code runs weekly, report-only.

## Alternatives rejected

- **Hard complexity/length thresholds in the gate.** Rejected for the gaming argument above and because they fail on the existing debt.
- **Reviewer judgement alone, no numbers.** Rejected: inconsistent, and a ratchet is gameable too (cosmetic tidying to claim progress) — the numbers are the check on the prose.
- **Coverage percentage as a quality signal.** Rejected: gameable by assertion-free tests. The honest substitute is the derived "what the probes exercise" map — test targets × event kinds — where a test that never names an event fills no cell.

## Consequences

- `CONVENTIONS.md` §3 carries the norm and the PR-body requirement so agents can reason about it, not just hit it.
- `lizard` is a dev-loop dependency (not installed on the development Mac as of 2026-09-12; `pip install lizard`).
- The review stage, not the gate, is where quality is discussed; Hevi stays the final approver through branch protection.
