# copilot-acp fixtures

Captured: 2026-12-02, GitHub Copilot CLI 1.0.119 (`copilot --acp`), on the owner's Mac, by Claude, with `scripts/copilot-acp-probe.py` (ADR 0023).

Each file is one session: every line Copilot wrote to stdout, in order, one JSON-RPC message per line. natter's own lines are not in the files; `CopilotReplay` (in `CopilotACPSessionTests.swift`) produces them by driving a real `CopilotACPSession`, and the tests assert on what it writes.

| File | What happened |
|---|---|
| `text-turn` | A plain question and its streamed answer. |
| `ask-denied` | A shell command is asked for and rejected; Copilot ends the turn with its "Operation cancelled by user" chunk, which has no `messageId`. |
| `edit-two-files` | One patch touching two files: two asks, both allowed, then the completed update with a diff block per file. |
| `cancel-mid-text` | `session/cancel` while text is streaming; the prompt returns `cancelled`. |
| `cancel-with-parked-ask` | `session/cancel` while an ask is unanswered; Copilot does not withdraw it. |
| `session-load` | `session/load`: the history replayed as chunks before the response. |
| `mcp-ask` | A tool of an MCP server named `natter-display`, with no allow rule: asked. |
| `mcp-allowed-by-rule` | The same with `--allow-tool=natter-display`: not asked. |
| `path-ask-view` | Copilot's file tool reading outside the workspace: a path ask. |
| `path-ask-shell` | `cat` of the same path through the shell: the same path ask, and no shell ask. |
| `view-denied-by-rule` | The file tool against a `--deny-tool=read(…)` path: refused by Copilot, nothing asked. |

The MCP server in the two `mcp-*` captures was a stub with one tool, registered under the display server's name. The real `natter-display-mcp` helper was probed separately the same day and is not a fixture.

## What was changed after capture

The captures are real; these edits were made by a script before they were committed, and nothing else:

- The scratch working directory became `/work`, and the probe's private directory (a folder under `~/Library/Caches`) became `/Users/probe/Private`.
- The owner's user name became `probe` (it appeared in an `ls -la` listing).
- The probe numbered its prompt request 10; it was renumbered 3, the id `CopilotACPSession` gives its first prompt.
- `available_commands_update`, `config_option_update` and `usage_update` notifications were dropped (natter ignores them and they are long), and thought chunks were cut to the first three per session.
- From the `initialize` and session responses, the `_meta` authentication details, `configOptions` and `modes` were removed.

## Re-capturing

```
scripts/copilot-acp-probe.py <out.jsonl> <workspace-dir> --prompt "<text>" --permission allow|deny|hold:<seconds> [--cancel-after <seconds>] [--load <session-id>] [copilot flags…]
```

It needs `copilot` on `PATH`, signed in. The output has both directions with timestamps; keep the `"dir": "in"` messages, apply the edits above, and check that no machine path or user name is left before committing. A shape that has changed should fail a test in `CopilotACPSessionTests` by name; update the expectation and the ADR's dated notes together.
