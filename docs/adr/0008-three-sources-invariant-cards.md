---
status: accepted
date: 2026-09-12
deciders: Hevi, with Claude
---
# 0008. Three sources: vault = intent, code = behaviour, comments = weakest; invariant cards replace rationale comments

## Context

The code's invariants are enforced by comments carrying hazard ids (`H4`, `G2`, `R5`, …) whose ledger lives in `docs/actor-refactor-spec.md` Part C, and by incident comments (`#46` in `PermissionAsk`, the App Nap clamp, TCC EPERM, the gated-tail dedup, the 4-char gate). Those comments are the only record of the rules, they are mostly agent-written, confident and rarely re-checked, and the docs around them (`ChatEngineAPI.md`, `ACTOR-REFACTOR-PLAN.md`, the spec) have drifted from the code. natter#71 was a comment contradicting its own code; the thinking-cue incident (natter PR #62) was a behaviour claim that traced to prose rather than to `Earcons.swift`.

Hevi's framing (2026-08-31, `natter-dev-loop.md`, "the three sources"): for a security audit, **strip the comments** and give the auditor the vault for intent and the code for behaviour — where they disagree, the disagreement is itself a finding. The corollary: a design whose only justification lives in a comment is unexplainable once comments are withheld, which is a quiet argument for writing reasoning somewhere with better provenance.

## Decision

Three sources with distinct roles: the vault and `docs/adr/` carry **intent and reasoning** (which do not rot); the code and its tests carry **behaviour** (which re-verifies itself); comments carry **pointers**, nothing load-bearing.

Concretely:
- Every hazard-ledger row and every incident comment becomes an **invariant card** in `docs/invariants/` with frontmatter `id`, `title`, `status: enforced|asserted`, `incident`, `enforced_in`, `verified_by`, `last_verified` and a `## Why` body holding the prose moved verbatim from the code with its date (format in `docs/invariants/README.md`).
- The code comment shrinks to `// INV-H4: see docs/invariants/INV-H4-apply-order.md` plus one sentence.
- `scripts/check-invariant-refs.sh` (gate, binary): every `INV-*` id in `Sources/` has a card; every card's `enforced_in` symbol and `verified_by` test exist; no `enforced` card has `verified_by: none`. Rows with no sensible test (L2, "do not hop Earcons to main") are `status: asserted` so the gap is visible rather than implied.
- Behaviour claims in docs carry a date and how they were established; constants are generated into `docs/generated/` rather than typed; module READMEs carry a "verified against source" stamp that the PR restamps.

## Alternatives rejected

- **Keep rationale in comments, enforce by review.** Rejected: this is the status quo and it produced natter#71 and the drifted docs. Comments have no date, no owner and no test.
- **Rationale only in the vault.** Rejected because the vault is not read when working in the code repository (the gap the vault's own `CLAUDE.md` flags), and because an `INV-*` id in code needs a target in the same repository for the check to be mechanical.
- **Delete the hazard comments once tests exist.** Rejected: the tests prove the property, the card keeps the *reason* and the incident — both are needed, and the vault's caution is explicit that losing the reasons means re-discovering them the expensive way.

## Consequences

- Cards are created one module at a time as the enforcing code moves (Phase 1+); `docs/invariants/INDEX.md` lists the ledger rows still to be carded.
- `ChatEngineAPI.md`, `actor-refactor-spec.md`, `ACTOR-REFACTOR-PLAN.md` and `DEBUGGING-HANDOFF.md` are converted (cards, ADRs, generated tables) and then archived with headers naming their successors (Phase 8).
- The periodic audit (natter#107) gets two honest sources and a defined way to treat disagreement.
- `CONVENTIONS.md` §1–2 carry the writing rules this ADR depends on.
