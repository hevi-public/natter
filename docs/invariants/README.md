# Invariant cards

An invariant card is a property that must hold, with its incident, where it is enforced, and the test that proves it. Cards replace the rationale comments in the code (ADR 0008): the comment shrinks to `// INV-H4: see docs/invariants/INV-H4-apply-order.md` plus one sentence, and the reasoning lives here, dated and versioned.

A card is *not* an ADR. An ADR records a decision and its alternatives; a card records a property and its proof. A card may cite an ADR for the reasoning behind the property.

## File name

`docs/invariants/INV-<ID>-<slug>.md`. The `<ID>` is the identifier referenced in code (`H4`, `S46`, `ECHO`, …). Identifiers from the actor-refactor hazard ledger keep their letter-number ids so the existing references stay citeable.

## Format

```markdown
---
id: INV-H4
title: EngineViewModel.apply assigns status → transcript → partialText, in that order
status: enforced
incident: CLI output corruption when a coalesced snapshot carried assistant growth and a fresh partial (actor refactor, 2026-08-26; actor-refactor-spec §1.7)
enforced_in: NatterClient/Projection.swift#apply(_:via:)
verified_by: NatterClientTests/ProjectionOrderTests/coalescedSnapshotAppliesInOrder
last_verified: 2026-09-12 by test run (CI)
---
## Why
(the prose currently in the code comment, moved here verbatim with its date; add the backstory —
what prompted the rule — if the comment lacks it)
```

Fields:

- `id` — `INV-` followed by the identifier used in code.
- `title` — the property as a sentence. It should read as something a test could assert.
- `status` — `enforced` when a test proves it (then `verified_by` must name that test), or `asserted` when no sensible test exists (then `verified_by: none — see <ADR or reason>`), so the gap is visible rather than implied. Example of a legitimately `asserted` card: L2, "do not hop `Earcons` to the main actor" — a design constraint, not a behaviour a unit test can pin.
- `incident` — what happened, when, and where it is recorded. A card with no incident says so (`none — design constraint, see ADR NNNN`).
- `enforced_in` — `Module/File.swift#symbol`. The check greps for the symbol in the named file. **Since 2026-09-28 (natter#210)** a property a repo *script* enforces, rather than a Swift symbol, instead writes `scripts/<path>#name`, resolved under the repo root — e.g. `scripts/check-architecture.py#forbidden_pair_violations`. `name` must be an actual declaration the script needs to keep working (a Python `def name`, a shell `name() {`), never a comment marker: a marker can be deleted or drift without anything failing, a declaration cannot silently vanish without breaking the script itself.
- `verified_by` — `TestTarget/SuiteName/testFunction`, or the test's display name. Must exist under `Tests/`. **Since 2026-09-28**, a script-enforced card's honest verifier is usually that script's own self-test, written the same way: `scripts/<path>#name`, e.g. `scripts/test-quality-checks.py#test_transitive_forbidden_edge_fires` — a negative test that proves the check actually fires (not just that it runs), the same standard `verified_by` already holds Swift tests to.
- `last_verified` — date and how (`by test run (CI)`, `by hand on the Air`, …). Restamped when the card or the enforcing code changes.

## Mechanical check

`scripts/check-invariant-refs.sh` (gate, binary, joins the gate when the first card exists): every `INV-*` id in `Sources/` has a card; every card's `enforced_in` symbol exists in the named file (or, for the `scripts/<path>#name` form, is declared in that script); every `verified_by` test exists under `Tests/` (or, for the same script form, is declared in that script); no `status: enforced` card has `verified_by: none`. It turns "the comment says H4" into something that fails when the test is deleted — and, since 2026-09-28, does the same when the enforcing *check* is the thing that goes stale, for a property with no Swift symbol to point at at all.

## Rules (also in `CONVENTIONS.md` §2)

- Code that carries an incident comment keeps the comment when it moves; the comment becomes a card in the PR that settles the code's new home, never before, so the card's `enforced_in` points at the final location.
- A PR that changes the enforcing code restamps `last_verified` and, if the property changed, edits the card in the same PR.
- `INDEX.md` lists every card and the hazard-ledger rows still to be carded.
