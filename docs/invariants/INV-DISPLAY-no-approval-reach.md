---
id: INV-DISPLAY-no-approval-reach
title: NatterDisplay and NatterApprovals never depend on each other, directly or transitively
status: enforced
incident: none — design constraint from the start of the display channel, ADR 0018 (natter#202), not a regression found after the fact
enforced_in: scripts/check-architecture.py#forbidden_pair_violations
verified_by: scripts/test-quality-checks.py#test_transitive_forbidden_edge_fires
last_verified: 2026-09-28 by test run (local)
---
## Why

The agent's display tool calls (`show_diff`, and whatever `present`/`show_file`
add later) must never reach `can_use_tool`, and must never produce a
`DecisionInput`. ADR 0018 records why: Hevi rejected putting the display
tools on the same stdio pipe as tool approvals — "Might be better to keep
tool calls and permissions separate. They are separate context. We need
something similar, just on another channel" — because sharing the pipe
would head-of-line block the approval path behind a display call that hangs
or floods (a huge diff, a stuck file read), and because with one dispatcher
"display code never touches approvals" is a matter of care, not something
provable. A separate MCP channel (`natter-display-mcp`, its own socket, its
own module) makes the separation structural: `NatterDisplay` is a leaf whose
only allowed edges are `NatterProtocol` and `NatterSupport`
(`architecture/modules.json`), and `NatterApprovals` — the approval
queue/policy/rule-store module — has no edge to it either way.

This card covers the module-graph property only: `NatterDisplay` cannot
import, and cannot transitively reach, `NatterApprovals`, and vice versa.
It does not cover the two things that make the property matter in practice:

- **The tools are pre-allowed, not asked.** `ClaudeCLIHarness.restrictionArguments`
  (`Sources/NatterAgent/ClaudeCLIHarness.swift`) appends the server-level
  form `mcp__natter-display` to `--allowedTools` whenever a display config
  path is set, so the CLI suppresses `can_use_tool` for every tool that
  server exposes — verified against real CLI 2.1.274, 2026-09-28. This half
  is `.security`-tested in `Tests/NatterAgentTests/RestrictionArgumentsTests.swift`
  (`displayChannelAddsMCPConfigAndAllowedTool`,
  `readOnlyDisplayAllowedToolsIsExactlyTheDisplayServer`,
  `fullAgentDisplayAllowedToolsAppends`), but there is no `Sources/` symbol
  this card's `enforced_in` could name for it without duplicating rule 8's
  job (`SessionServer.swift` is where a `DecisionInput` may be built at
  all) — so it stays here as prose, the way INV-S81's card names a second
  enforcement site by hand.
- **No `DecisionInput` for a display call.** A display call never reaches
  `SessionServer.approvalDecision`, the one place a `DecisionInput` is
  built (rule 8, natter#140; see `INV-S81-no-decision-without-input.md`).
  Nothing in `NatterDisplay` even has the type available to build one — the
  module-graph property above is what makes that true, not a separate
  check.

## What is enforced, and how

`architecture/modules.json`'s `"forbidden"` map declares the pair both ways:

```json
"forbidden": {
  "NatterDisplay": ["NatterApprovals"],
  "NatterApprovals": ["NatterDisplay"]
}
```

`scripts/check-architecture.py`'s rule 9 (`forbidden_pair_violations`) fails
the gate if either module reaches the other, checked against **both** the
actual dependency graph (`swift package dump-package`, which is what would
really link) and the graph `modules.json`'s own `"allowed"` section
describes — so a pair that `"allowed"` would technically permit reaching
through some other path still fails, not only a pair some target has
actually built. The reach check is transitive: two or three hops through a
module that never meant to introduce the edge still fires, which is the
case an ordinary "is it in my direct dependency list" check would miss.

`forbidden_pair_violations` is a pure function of three already-built
graphs/maps (no `dump-package` call inside it), factored out specifically so
it has a name `enforced_in` can point at and a self-test can drive directly:
`scripts/test-quality-checks.py`'s `ForbiddenPairTests` proves it fires on a
direct edge, on a transitive edge (the case that matters), on the reverse
direction independently, and through the declared `"allowed"` graph alone —
and that it says nothing when the real `architecture/modules.json` is clean,
which it is today.

## Where this does not hold

Nothing yet. A future display feature may need to know about approval
state, for example greying out a panel while an approval is pending. That
information reaches the display the way everything else does: `NatterServer`
(which imports `NatterApprovals`) puts it in a `ServerMessage`, and clients
render it. `NatterComposition` is the one module that imports both
`NatterDisplay` and `NatterApprovals` (see `architecture/modules.json`),
and it only wires the channel to the session. Neither leaf gains an edge to
the other, so this card's property still holds.
