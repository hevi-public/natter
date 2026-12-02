---
status: proposed
date: 2026-12-02
deciders: Hevi (to accept), drafted by Claude
---
# 0023. GitHub Copilot CLI is a second agent harness, driven over the Agent Client Protocol and chosen per conversation

## Context

Until this change natter ran one agent: `claude -p` in stream-json mode, behind `AgentHarness` (`ClaudeCLIHarness`). On 2026-12-02 Hevi asked for Copilot CLI support and chose, from the options put to them: a second harness selected per conversation (not a replacement, not a one-shot helper); Copilot's ACP server mode as the wire; and a first change that includes spoken approvals, a picker in the app, the display channel and file edits in the Changes window.

Everything below marked *measured* was established on 2026-12-02 against Copilot CLI 1.0.119 (`npm install -g @github/copilot`) on the owner's Mac, by driving `copilot --acp` with a scripted JSON-RPC client and recording both directions. The recordings, sanitised, are the fixtures in `Tests/NatterAgentTests/Fixtures/copilot-acp/` (see the README there). Statements about what natter does with them are pinned by `CopilotACPSessionTests`, `CopilotLaunchArgumentsTests` and `HarnessSelectionTests`. Four live sessions through `natter chat --headless --harness copilot` (a plain reply, an approval answered yes, one answered no, one at the edit level) and two probes with the real `natter-display-mcp` helper were also run that day; they are named where they are relied on.

What was measured about the protocol:

- `initialize`, then `session/new {cwd, mcpServers}` or `session/load {sessionId, …}`. A load replays the history as `user_message_chunk` / `agent_message_chunk` updates before its response.
- `session/prompt` answers once the turn is over, with `stopReason` `end_turn` or `cancelled`. In between come `session/update` notifications: `agent_message_chunk` (with a `messageId`), `agent_thought_chunk`, `tool_call` (`toolCallId`, `title`, `kind`, `rawInput`) and `tool_call_update` (a status, and for an edit a `content` list of `{type: "diff", path, oldText, newText}`).
- An approval is a request from Copilot, `session/request_permission`, with options `allow_once`, `allow_always`, `reject_once`. A patch touching two files asks twice, once per file. A path outside the trusted directories is asked as kind `read` with `rawInput.path` and the title "Access paths outside trusted directories", for a file tool and for a shell command naming the path alike.
- A rejected ask ends the turn. Copilot then sends an `agent_message_chunk` "Info: Operation cancelled by user" that carries no `messageId`.
- `session/cancel` (a notification) makes the open prompt return `cancelled`. Copilot does not withdraw an ask that was parked when the cancel arrived.
- No model name is reported anywhere in the session.
- Nothing in ACP mode takes a system prompt. `COPILOT_CUSTOM_INSTRUCTIONS_DIRS` with an `AGENTS.md` or a `.github/copilot-instructions.md` had no visible effect on replies.
- `--allow-tool` and `--deny-tool` apply in ACP mode. `--additional-mcp-config @file` accepts the same `{"mcpServers": …}` file natter writes for Claude. An MCP tool is presented to the model, and titled in `tool_call`, as `<server>-<tool>`.

## Decision

1. **The wire is ACP: one long-lived `copilot --acp` per conversation, JSON-RPC lines over stdio.** It is the only Copilot mode measured that gives streaming text, tool calls, approval requests, cancel and resume on one connection, which is what `AgentHarness` needs.

2. **The protocol is a pure state machine; the process is a thin wrapper.** `CopilotACPSession` is a value type: a line or a harness call in, `HarnessEvent`s and lines to write out. `CopilotCLIHarness` owns the `Process`, the pipes (`ChildStdin`, ADR 0020) and a lock around the state machine. So the parse tests replay real captures with no process, and the lifecycle tests use `/bin/sh` as a stand-in.

3. **natter's system prompt is the first text block of the first prompt of a new session**, behind a short preface saying whose instructions these are and that natter speaks the reply itself. It is not sent again on a resumed session, which already has it. `HarnessCapabilities.acceptsSystemPrompt` is false for Copilot. The preface exists because, in the first live run, Copilot used a speech skill installed on this Mac to read its own reply aloud; with the preface it did not (one run each, 2026-12-02). This is an instruction, not a mechanism: it is weaker than Claude's `--append-system-prompt`, and a long session may drift from it.

4. **ACP tool kinds are mapped to the tool names natter's approvals already speak**: `execute` → `Bash`, `read` → `Read`, `edit` → `Edit` (or `Write` when the ask's diff creates the file), `fetch` → `WebFetch`, `search` → `Grep`, an MCP tool `<server>-<tool>` → `mcp__<server>__<tool>`. `execute`, `read`, `edit` and the MCP form come from captures; `fetch` and `search` were never produced by one and are mapped from ACP's definition of the kind. `NatterApprovals` phrasing, the always-allow rule store and the reducer are untouched. An edit's tool row is held until the completed update, whose diff blocks become one `FileEdit` per file, which is what the Changes window's second view shows.

5. **What Copilot may do without asking.**
   - Every ask is answered `allow_once` or `reject_once`. `allow_always` is never sent: natter's own rule store is the one place a standing allow lives. An ask that ends unanswered, or whose option ids are missing, is answered `cancelled`. Copilot offers no place for a denial message, so natter's is dropped.
   - **No capability level allows the shell, and Copilot has no Full agent.** Read-only passes no allow rule; Edit passes `--allow-tool=write` and nothing else (apart from the display server, below). Claude's Full agent runs the shell unasked because it runs it in a sandbox; `copilot --sandbox` made the display helper unavailable when tried, so there is no sandbox to put under an unasked shell here. Full agent under Copilot would therefore be Edit under another name. *Decided by the owner on 2026-12-02:* it is not offered. `HarnessKind.capabilityLevels` is the one statement of that: the app's capability menu lists only those levels, a chat at Full agent that changes to Copilot drops to Edit (`HarnessKind.clamped`, which never widens), `natter chat --harness copilot --capability full` is an error, and the launch site clamps as well, so a stored record that says otherwise still launches at Edit. A sandboxed Full agent is follow-up work.
   - **`rm` is refused outright, at every level.** *Decided by the owner on 2026-12-02:* Copilot should refuse what Claude's `--disallowedTools Bash(rm -rf *)` refuses, not ask about it. *Measured the same day:* Copilot's shell rules match the program, not its arguments. With `--deny-tool=shell(rm -rf)`, `rm -rf junk` was asked and, allowed, ran. With `--deny-tool=shell(rm)`, `rm single.txt` and `ls junk && rm -rf junk` were both refused with no ask. So the rule passed is `shell(rm)`, which is wider than Claude's: under Copilot no `rm` runs, with or without `-rf`, approved or not. Through `natter chat --harness copilot --capability edit`, `rm victim.txt` was refused with no ask and the file stayed (one run). As for Claude this is belt and braces: it does not stop `find -delete`, another program, or Copilot's own file tools.
   - **Copilot decides for itself that some shell commands need no ask.** *Measured:* `cat <file>` inside the workspace ran with no ask at the read-only level, and at the edit level `printf 'hi\n' > hello.txt` ran with no ask, because Copilot counts the redirection as a write, which that level allows. So at the edit level a file in the workspace can be written through the shell as well as through the edit tool, and such a write produces no diff for the Changes window's second view (the `git diff` view still shows it).
   - **Private folders.** Each path in `ReadScope.denyPaths` becomes `--deny-tool=read(p)` and `--deny-tool=read(p/**)`, at every level. *Measured:* that stops Copilot's file tools and does not stop a shell command. So the harness also refuses, before anyone is asked, any ask whose path is inside a private folder (`ReadScope.DenyList.covers`, on the path as given and resolved). *Measured, and the limit of this:* a command that builds the path (`d=$(printf …); cat "$d/plan.txt"`) was asked as a path ask for the literal prefix only, and one that decodes it (`cat "$(echo … | base64 -d)"`) as an ordinary shell ask. Neither ran unasked, but neither names the private folder, so natter puts them to the user like any other ask, and a user who approves one lets the file be read. Under Copilot a private folder is a hard boundary for the file tools and a matter of approval for the shell.
   - The display server is allowed by name (`--allow-tool=natter-display`) whenever a display channel exists, as it is for Claude (ADR 0018).

6. **Copilot runs the model its own settings name.** natter's model setting is a Claude model name; it is not passed (`PipelineBackends.launchModel`), `natter chat --harness copilot --model …` is an error, and the app's model menu is disabled for a Copilot chat. A model list per harness is follow-up work.

7. **The harness is part of the conversation's stored config, and changing it starts a new agent session.** `ConversationConfig.harness` is optional; nil means Claude and is what every record written before this change decodes to, and an unknown value decodes to nil. A session id belongs to the agent that minted it, so when the app's picker changes a chat's agent the stored id is cleared and nothing is resumed. The transcript on screen stays; the new agent has not seen it.

8. **"Always allow" rules are kept per agent.** *Decided by the owner on 2026-12-02*, against the first version of this change, in which a rule recorded under one agent answered the other's asks too because both speak the same tool names. A rule such as "always allow Bash" granted with Claude's sandbox in mind must not also let Copilot's unsandboxed shell through. `PermissionRuleStore` holds a set per `HarnessKind`; `record` and `revoke` take the agent and have no default for it; each engine's recorder is built for that engine's agent, and each engine is seeded with its own agent's rules only. On disk, `alwaysAllowed` stays Claude's rules, so an existing file reads as before and a Claude-only file is written byte for byte as before; other agents' rules are under `alwaysAllowedByAgent`, keyed by the `HarnessKind` raw value. That key cannot add to Claude's rules, and a key for an agent the build does not know is dropped. The settings list shows each rule with the agent it belongs to. A build from before this change that saves the file drops the other agents' rules; that fails toward asking again.

## Alternatives rejected

- **`copilot -p` once per turn.** No approvals, no cancel of a running turn, and a process start per turn.
- **Speaking ACP for both harnesses.** Claude's stream-json path is in use and tested; nothing asked for it to change.
- **A Copilot-specific vocabulary in `NatterApprovals`.** It would double the phrasing and the rule matching for no gain in what the user hears.
- **Custom-instruction files for the system prompt.** Measured to have no effect in ACP mode.
- **`--allow-tool=shell` (or `--allow-all-tools`) for Full agent.** Unasked commands with no sandbox under them.
- **Sending `allow_always`.** It would create a second, invisible rule store inside Copilot.
- **One rule store shared by both agents.** What the change first did; rejected by the owner (decision 8).
- **Mirroring Claude's `rm -rf` rule exactly, in the harness.** It would mean natter parsing shell text to tell `rm -rf` from `rm`, `rm -fr`, or an `rm` inside a compound command. Copilot's own program-level rule is cruder and cannot be argued with.
- **Keeping the other agent's session id when the picker changes.** A per-harness id map would let a chat switch back and resume. It is more state for a case nobody has asked for yet.

## Consequences

- `HarnessKind` moved from `NatterAgent` to `NatterProtocol`, because the conversation's config (a `NatterProtocol` type) now names it.
- The recent-decisions history in the settings sheet does not say which agent asked. The rules list does.
- `PermissionRuleStore` is on the security checklist's path list; the per-agent change is answered there in the PR.
- User-visible text still says "Claude" in places (the headless CLI's `claude:` line prefix, which `scripts/verify-typed.sh` matches; the settings sheet's capability footnotes). The picker's own tooltips name the chosen agent.
- The CLI (`natter chat`) has no display channel for either harness, so the display tools under Copilot were checked with a probe, not through a whole session: Copilot listed the real helper's four tools as `natter-display-present`, `-show`, `-show_diff`, `-show_file`, and called `natter-display-show_file` with no ask (2026-12-02; the call itself failed, the probe having no socket behind it). The app path from socket to window is harness-independent and was not re-run.
- The picker was compiled and its session rule is unit-tested; it has not been looked at on screen.
- The fixtures are one CLI version's behaviour. A Copilot update that changes a shape fails soft where it can (an unknown update is ignored, an unreadable ask is refused), and the fixture README says how to re-capture.
