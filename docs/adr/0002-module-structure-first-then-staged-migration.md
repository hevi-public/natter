---
status: accepted
date: 2026-09-12
deciders: Hevi, with Claude
---
# 0002. Lay out the module structure first, then migrate code into it in stages

## Context

The target is ~14 modules (ADR 0001). The code being moved is load-bearing and hard-won: comments throughout record real incidents (AEC residue crossing the text gate, the layout loop, the stale `claude` on PATH, the gated-tail bug in the thinking cue). The vault's caution (`natter-refactor.md`, 2026-08-31): "a refactor that loses those comments loses the reasons, and they will be re-discovered the expensive way"; and "don't do it as one PR — a 2,830-line actor split in a single change is unreviewable, and unreviewable is how the incidents above got in."

The work is to be carried largely by the autonomous dev loop (one issue → worktree → PR → fresh-session review), which means each unit of work has to be small enough for a cold reviewer to read in full.

## Decision

Create every target module as an empty Swift 6 target first (one `Module.swift` each), together with the architecture check that enforces the dependency graph. Then migrate code into the empty modules in staged PRs — leaves first (Support, Cues, Audio), then the agent harness, then the field-tuned gate/utterance block under replay goldens, then speech, then the conversation, then the pivot that splits the engine into server and client, then the app layer, then the rename and deletion of the legacy targets. Roughly 45 PRs in nine phases; every PR leaves `swift build`, `swift test` and the `verify-*.sh` probes green, and moved blocks are reviewed with `git diff --color-moved`.

## Alternatives rejected

- **Incremental refactor in place** (extract types inside `SpeechChatCore` as they come loose, decide module boundaries later). Rejected because without the boundaries declared up front, nothing stops a helpful extraction from importing across the future client/server line; the dependency check cannot exist until the targets do, and the target layout is itself the design artefact the owner wanted to see before any code moved.
- **Greenfield rewrite** into the new modules, then switch over. Rejected because the endpointing/calibration/dedup/gated-flush block is field-tuned over weeks of dogfooding and has no spec other than the code and its incident comments; a rewrite would lose exactly the behaviour that is hardest to regain. It would also be one giant unreviewable switch-over PR.
- **One large refactor PR** with the whole decomposition. Rejected per the vault: unreviewable is how the incidents got in.

## Consequences

- Phase 0 ships empty modules, the test target, the trace module behind `log()`, clock seams, CI, baseline captures and the docs scaffold before any line of `ChatEngine` moves.
- Every move PR through the pivot leaves a thin adapter and changes no on-disk format, so `git revert` is clean and the probes still apply.
- The `legacyV5` allowlist in `architecture/modules.json` shrinks as targets migrate and the check fails if it names a target that no longer exists — the migration's progress is mechanical, not narrated.
- Each issue states which probes a human must run, because `verify-typed.sh`/`verify-session.sh` cannot run while the GUI app holds the mic.
