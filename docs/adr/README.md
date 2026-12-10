# Architecture decision records

An architecture decision record — an ADR — is a short numbered file in this directory. Each one states a decision, why it was made, what else was considered, and what it costs later. They are read far more often than they are written: the index below is the list of things about this codebase that have already been argued out, so a reader can tell at a glance which choices are settled and follow one link to find out why.

An ADR is a decision with its alternatives and its reasoning, dated. It records *why*, so the decision is not re-litigated three sessions later and so the thinking can be re-entered months later (the context-reinstatement argument in the vault's `CLAUDE.md`, 2026-08-29).

## When a decision earns one

Not every choice does. Write an ADR when at least one of these is true, and a `CONVENTIONS.md` paragraph otherwise:

- **It will be re-argued.** There was a real alternative, someone will propose it again, and the answer is longer than one sentence.
- **It reverses or narrows a written rule.** The rulebook then says what to do and the ADR says why the exception exists — 0013 is exactly this shape.
- **It creates a contract something else will later depend on.** A key, a file format, a boundary. The ADR is where the reason for the shape lives once the shape is load-bearing.

A preference with no live alternative is a `CONVENTIONS.md` rule, not an ADR. A claim about what the code does *today* is a test, an invariant card or a module README — see the three-sources rule in [0008](0008-three-sources-invariant-cards.md).

ADRs carry **no "verified against source" stamp**. Reasoning does not rot; only claims about current behaviour do, and those belong in tests, invariant cards and module READMEs — not here. If an ADR must mention what the code does today, it dates the claim and says how it was established, per `CONVENTIONS.md` §1.

## Format

File: `docs/adr/NNNN-slug.md`, numbered in order of acceptance.

```markdown
---
status: proposed | accepted | superseded-by: NNNN
date: YYYY-MM-DD
deciders: who decided (people first; "with Claude" when an agent drafted it)
---
# NNNN. Title as a decision, not a topic

## Context
What prompted this — the observation, the bug, the roadmap item. Cite vault notes and issue numbers.

## Decision
What was decided, in one or two paragraphs.

## Alternatives rejected
Each alternative, and the reason it lost. This section is the one people come back for.

## Consequences
What follows — including the costs and what is now harder.
```

A superseded ADR is never edited or deleted; its `status` changes to `superseded-by: NNNN` and the new ADR's Context says what changed.

## Index

| # | Title | Status | Date |
|---|---|---|---|
| [0001](0001-client-server-seam-text-not-audio.md) | Re-architect along the client/server seam; the protocol carries text and events, never audio | accepted | 2026-09-12 |
| [0002](0002-module-structure-first-then-staged-migration.md) | Lay out the module structure first, then migrate in stages | accepted | 2026-09-12 |
| [0003](0003-in-process-transport-first.md) | In-process transport first; both sides on one executor at the pivot; network transport later | accepted | 2026-09-12 |
| [0004](0004-swift-6-per-module-natter-naming.md) | Swift 6 language mode per new module; legacy stays in Swift 5 until migrated; `Natter*` naming, legacy renamed last | accepted | 2026-09-12 |
| [0005](0005-swift-testing-over-xctest.md) | swift-testing over XCTest | accepted | 2026-09-12 |
| [0006](0006-typed-flight-recorder-per-session-jsonl.md) | Typed flight recorder with per-session JSONL files; legacy prose sink kept byte-identical until the probes read JSONL | accepted | 2026-09-12 |
| [0007](0007-quality-ratchet-not-thresholds.md) | Quality ratchet, not thresholds; measure mechanically, judge conversationally | accepted | 2026-09-12 |
| [0008](0008-three-sources-invariant-cards.md) | Three sources of truth; invariant cards replace rationale comments | accepted | 2026-09-12 |
| [0009](0009-conversation-is-a-reducer-hosted-by-session-server.md) | Conversation is a pure reducer hosted by `SessionServer`, not its own actor | accepted | 2026-09-12 |
| [0010](0010-approvals-deterministic-announcement-decision-identity.md) | Approvals: deterministic announcement produced server-side only; no decision without a `DecisionInput`; spoken answers only from the audio-lease holder | accepted | 2026-09-12 |
| [0011](0011-config-split-device-vs-conversation.md) | Config split: per-device `ClientAudioConfig` vs per-conversation `ConversationConfig` | accepted | 2026-09-12 |
| [0012](0012-host-actor-lives-in-the-composition-layer.md) | The event loop's host actor lives in the composition layer, not in NatterClient | accepted | 2026-09-13 |
| [0013](0013-build-stamp-and-update-app-exception.md) | Build identity lives in the bundle's Info.plist; `update-app.sh` is the sanctioned exception to hand-running `make-app.sh` | accepted | 2026-09-18 |
| [0014](0014-one-assistant-row-per-content-block.md) | One assistant row per content block, sealed at every block end | proposed | 2026-09-22 |
| [0015](0015-stop-is-acknowledged-at-gesture-time.md) | Stop is acknowledged at gesture time by a `StopPhase` the lifecycle coordinator owns; a repeated Stop is ignored; a stop unconfirmed after 3s is shown as stopped | accepted | 2026-09-24 |
| [0017](0017-file-edits-shown-as-diffs-in-a-changes-window.md) | The agent's file edits are shown as diffs in a separate Changes window; the workspace's `git diff` is the primary view, the tool calls' own input the second (amended 2026-09-28) | proposed | 2026-09-27 |
| [0018](0018-agent-driven-display-on-its-own-channel.md) | The agent drives the display through its own MCP channel, never the approval channel; narration and display are timed by playback | proposed | 2026-09-28 |
| [0019](0019-display-content-renders-in-a-contained-web-canvas.md) | Everything the agent shows renders in one contained web canvas (WKWebView, bundled templates and libraries, no network); natter keeps the data and the control | proposed | 2026-09-28 |
| [0020](0020-child-stdin-sigpipe-off-per-descriptor.md) | A child's stdin has SIGPIPE turned off on its own descriptor and is written with a throwing call; no process-wide SIGPIPE ignore | proposed | 2026-09-28 |
| [0021](0021-reply-shown-and-spoken.md) | A reply is shown and spoken as the same text, except code and tables, which are only shown, and `<say>`, which is only spoken | proposed | 2026-10-09 |
| [0022](0022-style-roles.md) | A look is a role plus intent and emphasis modifiers, resolved by one pure function in `NatterStyle`; a symbol belongs to a concept | proposed | 2026-10-10 |
| [0023](0023-copilot-cli-as-a-second-harness-over-acp.md) | GitHub Copilot CLI is a second agent harness, driven over the Agent Client Protocol and chosen per conversation; no level allows it the shell unasked | proposed | 2026-12-02 |
