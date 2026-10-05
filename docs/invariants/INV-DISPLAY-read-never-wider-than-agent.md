---
id: INV-DISPLAY-read-never-wider-than-agent
title: natter never reads for display what the agent could not read
status: enforced
incident: none — design constraint from ADR 0018 item 8 (2026-09-28), carded when natter#205 gave natter its first read on the agent's behalf (`show_file`, 2026-10-03)
enforced_in: NatterProtocol/ReadScope.swift#resolve(_:workspaceDirectory:privateFolders:home:)
verified_by: NatterCompositionTests/VoiceSessionShowFileTests/forbiddenNeverReachesTheServer
last_verified: 2026-10-03 by test run (local), natter#205; every refusal mutation-checked the same day
---
## Why

`show_file(path)` makes natter, not the agent, read a file and put it on
screen. Without a rule, `show_file("~/.ssh/id_ed25519")` would read through
natter a file the agent's own Read tool is denied (ADR 0018 item 8, the
example it gives). The agent cannot change its own deny list, so a display
tool that read more widely than the agent would be a way around the
`privateFolders` rule the user set, steered by the agent. natter#46's
principle applies: nothing the gated agent controls may switch off anything
deterministic, and a path argument is something it controls.

The agent takes a path, never content, on purpose (ADR 0018, alternatives
rejected): showing the real file is the point, and agent-supplied text
could differ from what is on disk. So natter has to read, and the read has
to be no wider than the agent's.

## What is enforced, and how

**One deny list, two enforcers.** `ReadScope.denyPaths` (NatterProtocol)
computes the paths a conversation may never read: its `privateFolders`,
`~` expanded, standardised, and a folder skipped when the workspace lies
inside it. `ClaudeCLIHarness.restrictionArguments` (NatterAgent) calls it
for the agent's `Read(...)` deny rules and Seatbelt `denyRead`, and
`ReadScope.resolve` calls it for natter's own reads. It moved there from
`restrictionArguments` unchanged in natter#205, so the two cannot drift:
`RestrictionArgumentsTests`, `goldenPerCapability` included, passed
unchanged, and `NatterAgentTests/ReadScopeAgreementTests/sameDenyPaths`
(`.security`) asserts the launch flags deny exactly `denyPaths`' output for
the same inputs and that `resolve` refuses each.

**The read rule** (`ReadScope.resolve`). A path is readable for display only
when every one of these holds:

- there is a workspace, and both it and the file resolve under `realpath`
  (`..`, every symlink on the way and the last one followed);
- the resolved file lies strictly inside the resolved workspace, matched by
  whole path components (`/ws-other` is not inside `/ws`);
- neither the requested path (standardised, unresolved) nor the resolved
  one is at or under a deny path, in that path's own spelling or resolved;
- it is a regular file.

Every refusal is the same value with the same message,
`ReadScope.refusalMessage` ("that path is outside what this conversation may
read"), so a refusal never says whether the file exists.

**Where it runs.** Three places, each a test of its own:

1. **The display socket's handler in `VoiceSession`**
   (`VoiceSession.checkedForDisplay`), before the command reaches
   `SessionServer`. A refusal is the agent's tool error, and nothing is
   broadcast. The wire then carries the path relative to the resolved
   workspace (ADR 0019 item 8). Verified by this card's `verified_by`
   (`.security`), over the real socket.
2. **The app, again, before it reads** (`NatterApp`'s `WorkspaceFile.read`):
   `ReadScope.resolve` with the bound engine's workspace and private folders.
   It then opens the file `O_NOFOLLOW` and checks the descriptor's own path
   (`F_GETPATH`) with `ReadScope.permitsResolved`, the same rule for a path
   already resolved, so a folder swapped for a link between the check and
   the open is caught. A refused read shows a fixed sentence, never content.
   Verified by `NatterCompositionTests/WorkspaceFileReadTests` (`.security`).
3. **The rule itself**, against a corpus in `RestrictionArgumentsTests`'
   shape: `NatterProtocolTests/ReadScopeTests` (`.security`). It covers the
   private folder and its subtree, `..` escapes, a link out of the workspace
   (file and folder), a link into a private folder, a private folder's path
   leading back into the workspace, prefix siblings (`/ws` vs `/ws-other`,
   `~/.ssh` vs `~/.sshx`), absolute paths, a workspace inside a private
   folder winning, both `/private` spellings, and missing vs forbidden.

Mutation-checked on 2026-10-03 (natter#205), each reverted. These mutations
each failed the named tests:

- containment off: the `..`, link-out, prefix-sibling, absolute and
  end-to-end tests;
- the resolved path not deny-checked: the link into a private folder, the
  re-check, and end-to-end;
- the requested path not deny-checked: the private path leading back;
- deny paths not resolved: the link into a private folder, the re-check, and
  end-to-end;
- a prefix match instead of a component match: prefix siblings and the
  agreement test;
- the regular-file check off: the folder case;
- a distinct message for a missing file: end-to-end;
- the VoiceSession check off: end-to-end;
- `restrictionArguments` ignoring the workspace: the agreement test and two
  `RestrictionArgumentsTests`;
- the app skipping `resolve`: the private path leading back;
- the app skipping the re-check: the swapped-folder test.

## Where this does not hold

- **The agent's Read tool is not confined to the workspace; natter's display
  read is.** That is narrower than the agent, not wider, and is what ADR
  0018 item 8 asked for.
- **natter may refuse what the agent's Read allows.** `resolve` checks the
  resolved path against the deny list too, so a workspace that reaches a
  private folder through a symlink (say `~/proj` linking into `~/Documents`)
  is refused for display. Whether the CLI's own Read follows links before
  matching its deny rules was not verified (2026-10-03). Stricter is the safe
  direction.
- **Size and type are not part of this property.** A file over 256 KiB, or
  one that is not UTF-8 text, is readable under the rule but shown as a fixed
  sentence (`WorkspaceFile`), a display choice, not a security one.
- **`O_NOFOLLOW` and the descriptor re-check overlap.** Removing
  `O_NOFOLLOW` alone fails no test, because the re-check refuses the same
  case. It stays as a cheap first line.
- **A remote client** (natter#36) is not covered: the app reads from the
  workspace it shares with the server, as ADR 0019 item 8 says.
