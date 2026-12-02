# NatterAgent

> Verified against source: 2026-09-26, commit 6cf787a, by Claude (natter#140); ADR 0017 file-edit notes re-verified 2026-09-27 against f2c469f by Claude; display-channel notes added 2026-09-28 over 343abb9 by Claude (natter#202 phase A); natter#204 notes added 2026-09-28 over cf07dcc by Claude (`present`, ADR 0018 decisions 6–7); natter#205 notes added and restamped 2026-10-03 over 81ae0e1 by Claude (`restrictionArguments` calls `ReadScope.denyPaths`); child-stdin notes added 2026-09-28 over 77750f8 by Claude (ADR 0020, child-stdin writes); natter#211 notes added and restamped 2026-10-03 over 2975b6a by Claude (`send(_:notes:)`, the note block's newline); ADR 0021 part B notes added 2026-10-09 and restamped 2026-10-10 over bd718b4 by Claude (`voiceSystemPrompt` and `voiceCodingAddendum`: a reply is shown and spoken; `VoicePromptTests`; no agent has been run with the new text); never-inside-a-sentence rule added and restamped 2026-10-10 over 1587d79 by Claude (from the independent review of part B; `VoicePromptTests.sayNeverInsideASentence`); `ReplySay`'s module corrected and restamped 2026-10-11 over 5b7e827 by Claude (natter#251, in a note and in `voiceSystemPrompt`'s doc comment; this module's code is unchanged); ADR 0023 notes added and restamped 2026-12-02 over 1a10302 by Claude (GitHub Copilot CLI as a second harness); per-agent rules, the `rm` refusal and no Full agent for Copilot added and restamped 2026-12-02 over 524d0fc by Claude (ADR 0023 decisions 5 and 8, owner decisions of that day)

## Purpose

Everything about running `claude -p` as a subprocess and turning its
`stream-json` output into typed events: `ClaudeCLIHarness` (the launch spec →
argv construction, the process lifecycle, `parse(line:)` as a pure static
function over one stream-json line), `HarnessEvent`/
`HarnessCapabilities`/`HarnessLaunchSpec`, `LineSplitter` (buffering partial
lines off a pipe), `ClaudePermissionRequest` (the `can_use_tool` payload the
harness reports — since natter#136 `rawArgument(input:toolName:)` skips its
key scan for an `mcp__*` tool and hands the whole argument object over, because
an MCP server names its own keys and matching one threw the rest away), `ChatTitler` (asking the model for a short conversation
title) and `ClaudeOneShot`/`OneShotModel` (single-turn, non-streaming calls; on
2026-09-28 grep found one production caller, `ChatTitler`. An earlier version of
this README called it `natter narrate`'s fallback path, and nothing in `Sources`
supports that). This is the module that
owns the one `restrictionArguments`-style security surface tested outside the
approval path proper: the launch-spec → argv golden.

*As implemented 2026-09-24 (natter#167):* `HarnessEvent.toolUse` carries the
call's argument, read with the ask's own `ClaudePermissionRequest.rawArgument`,
and `parse` takes it from the CLI's per-block `assistant` line, not from
`content_block_start`, whose `input` is always `{}`. A captured CLI 2.1.267 stream
(2026-09-24, the call denied, nothing run) put that line after the text block's
stop and before both the tool block's stop and the `can_use_tool` request, which
carried the identical input. A subagent's line (`parent_tool_use_id` set) is
skipped. The capture's lines are the `assistant-*.json` and
`can-use-tool-same-call.json` fixtures.

*As implemented 2026-09-26 (natter#140):* the `respond(permission:allow:)`
convenience overload on `AgentHarness` is gone. Its doc said "the engine's
allow sites call this", but nothing did. The one production caller of
`respond(permission:allow:message:)` is `SessionServer.harnessRespond(_:)`,
which passes on an `ApprovalResponse`, and `scripts/check-architecture.py`
rule 8 keeps it the only one.

*As implemented 2026-09-27 (ADR 0017):* `HarnessEvent.toolUse` gained `fileEdit: FileEdit? = nil`. `ClaudeFileEdit.fileEdit(id:toolName:input:)` fills it from an Edit, MultiEdit or Write call's `input`, keyed by the block's `tool_use` id. It returns nil for any other tool, for a call without an id, and for a MultiEdit with any malformed replacement, which is dropped whole rather than shown in part. The Edit and Write fixtures are real lines captured from CLI 2.1.274 on 2026-09-27. The MultiEdit fixture is hand-built from the tool's schema, because the capture's model never chose MultiEdit.

*As implemented 2026-09-28 (natter#202 phase A, ADR 0018):* `HarnessLaunchSpec`
gained `displayMCPConfigPath: String?`, defaulting to nil so every existing
launch site's argv is byte-identical (`LaunchArgumentsTests.
nilDisplayMCPConfigPathIsInvisible`). When set, `restrictionArguments` adds
`--mcp-config <path>` right after `--permission-prompt-tool stdio` and folds
`mcp__natter-display` (the server-level form — no per-tool suffix — which
suppresses `can_use_tool` for the whole server) into `--allowedTools`, never
`--strict-mcp-config` (that flag drops the user's own MCP servers, verified
against CLI 2.1.274, 2026-09-28). The constant the flag and the display
server's own name are both built from, `NatterProtocol.DisplayMCP.
serverName`, lives in `NatterProtocol` rather than either module importing
the other — this module must not depend on `NatterDisplay` (see that
module's README on why the two are kept apart architecturally).

*As implemented 2026-10-03 (natter#205):* the "Private folders" block of
`restrictionArguments` (expand `~`, standardise, skip a folder the workspace
lies inside) moved unchanged to `NatterProtocol`'s `ReadScope.denyPaths`, and
`restrictionArguments` calls it. Natter's own reads for the display
(`show_file`) deny the same paths through `ReadScope.resolve`, so the two
cannot drift. The argv is byte-identical: `RestrictionArgumentsTests`,
`goldenPerCapability` included, passed unchanged. `show_file` needs no new
launch flag; the server-level `mcp__natter-display` allow rule covers it.

*As implemented 2026-09-28 (ADR 0020):* both writers to `claude`'s stdin go
through `NatterSupport.ChildStdin`. Before, a write after `claude` had exited
killed the whole process with SIGPIPE. Foundation's `Pipe` leaves SIGPIPE on,
measured that day. A write after `shutdown()` raised from `FileHandle.write(_:)`.
Now `ClaudeCLIHarness` drops a line the child cannot read. `AgentHarness` writes
are fire-and-forget, and the exit reaches the engine as `.died`. `ClaudeOneShot`
drops an undeliverable prompt and reports the child's exit status
(`Failure.exited`). `ClaudeOneShot` also has an internal `init(standIn:)` for
tests, like the harness.

*As implemented 2026-10-03 (natter#211):* `AgentHarness.send` is now
`send(_:notes:)`: the user's words plus natter's own notes to the agent.
`send(_:)` remains as a protocol-extension forwarder with no notes, so no
caller changed. `ClaudeCLIHarness` writes each note as its own text block
ahead of the user's words, which stay the last block, unchanged. Each note
block ends in a newline. The model reads consecutive text blocks joined with
nothing between: blocks "alpha" and "beta" came back as "alphabeta" from
haiku and sonnet, probed through CLI 2.1.277 on 2026-10-03. The line is built by
`userMessageLine(_:notes:)` with sorted keys, so a note-less line has the
same content as before in a different key order. The two-block shape was
probed against CLI 2.1.277 on 2026-10-03: the CLI accepted it over
`--input-format stream-json`, the session's jsonl stored the two blocks
unmerged, and the model quoted the note and the user's words back apart.
`restrictionArguments` and `launchArguments` are untouched.

*As implemented 2026-10-09 (ADR 0021, part B):* `voiceSystemPrompt` no longer
bans markdown, lists and code blocks. Hevi, 2026-10-09: "relax the no-markdown
rule in the prompt … we need a 'display' and a 'speak' section in the reply, so
that the agent can say stuff independently of what's being displayed". It now
says:
- the reply is shown as text and spoken aloud, and its prose is both, word for
  word, so it is written to be heard, in one to three short sentences with no
  emoji, and light Markdown is fine;
- code, commands, SQL and command output go in a fenced code block and tabular
  data in a table, which are shown and never spoken, and each is kept to a short
  snippet;
- right after one, on its own line, comes `<say>…</say>`, in plain words what the
  user is looking at, which is spoken and never shown, and which is never put
  inside a sentence (added 2026-10-10, from the independent review of part B: both
  halves read a `<say>` only where it opens a line, so one inside a sentence is
  shown, and spoken, as the text it is; `VoicePromptTests.sayNeverInsideASentence`
  pins the rule, and `SystemPromptCompositionTests.aTagInsideASentenceIsText` the
  bubble's half of it);
- code is never read aloud: say what it does.

`voiceCodingAddendum` keeps "never read code, file contents, or command output
aloud" and now points it at a short fenced excerpt with a `<say>` after it. Neither
constant names a display tool or a size in lines: those are the display channel's,
appended by NatterComposition (`displayRoutingAddendum`), so a launch without a
channel is only told to keep a snippet short. The `<say>` tag, on its own line
as the prompt asks, is exactly what NatterApp's `ReplySay` leaves out of the chat
bubble, and a test in `SystemPromptCompositionTests` takes the tag from the
prompt text and feeds it to `ReplySay`, since neither module can import the
other. The speech half (a fence
is never spoken, `<say>` is) is ADR 0021 part A, a separate change; ADR decision 9
makes this prompt the switch, so it must not ship before that does. Nothing here
runs the model: whether an agent follows the text (a `<say>` on its own line after a
block, a snippet of about ten lines, no code read aloud) is not observed.

*As implemented 2026-10-11 (natter#251):* `ReplySay` is NatterSpeech's now, not
NatterApp's. The app's bubble and `natter chat` both leave a `<say>` out through
it. NatterAgent and NatterSpeech still cannot import each other, so the test
above is still where the prompt's tag and the strip meet.
`launchArguments` and `restrictionArguments` are untouched, and `promptVerbatim`
(the prompt is the last argument, byte for byte) passes unchanged.

*As implemented 2026-12-02 (ADR 0023):* the module runs a second agent, GitHub
Copilot CLI, over the Agent Client Protocol. `CopilotACPSession` is the
protocol as a pure value type (a line or a harness call in, `HarnessEvent`s
and lines to write out). `CopilotCLIHarness` is the process around it: one
long-lived `copilot --acp`, `ChildStdin` for its stdin, a lock around the
state machine. `CopilotToolCall` maps an ACP tool call's `kind` to the tool
names the rest of natter already uses (`execute` → `Bash`, `edit` → `Edit` or
`Write`, an MCP tool `<server>-<tool>` → `mcp__<server>__<tool>`) and turns a
completed edit's diff blocks into `FileEdit`s. `CopilotCLIHarnessFactory`
reports `acceptsSystemPrompt: false`: the system prompt travels as the first
text block of a new session's first prompt, behind `copilotPromptPreface`.
`CopilotCLIHarness.restrictionArguments` is this harness's launch-flag
security surface: no level allows the shell, edit and full pass
`--allow-tool=write`, private folders become `--deny-tool=read(…)` rules, and
the display server is allowed by name. The session also refuses, itself, any
ask naming a path in a private folder
(`INV-COPILOT-private-folder-never-asked`; the card says where that stops
holding). `HarnessKind` moved to `NatterProtocol`. `TailBuffer` became
internal so both harnesses share it. Shapes were captured from CLI 1.0.119
on 2026-12-02; the captures are `Tests/NatterAgentTests/Fixtures/copilot-acp`
and its README says what was changed in them. Tests:
`CopilotACPSessionTests` (replays of the captures), `CopilotRestrictionArgumentsTests`
(`.security`), `CopilotLaunchArgumentsTests`, `CopilotHarnessLifecycleTests`
(`/bin/sh` as the stand-in process).

*As implemented 2026-12-02, later the same day (owner decisions):*
`CopilotCLIHarness.restrictionArguments` also passes `--deny-tool=shell(rm)`
at every level. Copilot's shell rules match the program and not its
arguments (probed against CLI 1.0.119: `shell(rm -rf)` matched nothing,
`shell(rm)` refused `rm single.txt` and `ls junk && rm -rf junk` with no
ask), so this is wider than Claude's `Bash(rm -rf *)`.
`CopilotRestrictionArgumentsTests.rmIsRefusedAtEveryLevel`. `.fullAgent` is
no longer reached for Copilot from the app or the CLI
(`HarnessKind.capabilityLevels`); `restrictionArguments` still maps it to the
Edit flags, for a caller that passes it anyway.

## Public surface

`AgentHarness`/`AgentHarnessFactory`, `ClaudeCLIHarness`/
`ClaudeCLIHarnessFactory`, `CopilotCLIHarness`/`CopilotCLIHarnessFactory`,
`HarnessEvent`, `HarnessCapabilities` (`HarnessKind` is `NatterProtocol`'s since 2026-12-02),
`HarnessLaunchSpec`, `ClaudePermissionRequest`, `LineSplitter`, `ChatTitler`,
`ClaudeOneShot`, `OneShotModel`, `NatterAgentModule`, and the prompt constants
`voiceSystemPrompt` and `voiceCodingAddendum`.

## What it must never depend on

Only the three shared leaves (`NatterSupport`, `NatterProtocol`, `NatterTrace`)
— `architecture/modules.json`'s `shared` group. It must not depend on
`NatterApprovals` or `NatterConversation`, even though both sit "beside" it in
the server layer: the harness only reports what the subprocess said, it does
not decide what to do about a tool ask or a conversation transition.

## Events it emits

No typed `EventKind`; the `clde ready`/`clde blockDone`/`clde tool`/
`clde turnDone`/`clde FAILED` prose family is written by the *caller*
(`NatterComposition/VoiceSession.swift`) from `HarnessEvent` values this
module produces, not by this module itself.

## Tests that cover it

`Tests/NatterAgentTests`: `ClaudeCLIHarnessParseTests` (the moved `parse(line:)`
fixtures; since natter#167 also that a tool call's line and its ask read the
same argument), `RestrictionArgumentsTests` (the security goldens),
`LaunchArgumentsTests` (launch-spec → argv), `LineSplitterTests`,
`HarnessLifecycleTests` (process lifecycle against a stand-in subprocess; since
2026-09-28 also exit tests showing that a line written after the child exits, or
after `shutdown()`, is dropped), `ClaudeOneShotDeadChildTests` (an exit test: a
prompt the child never reads ends in `.exited(status)`), `ChatTitlerTests`.

*Added 2026-10-03 (natter#211):* `UserMessageEncodingTests` (golden lines
for a turn with a note and a turn without one).

*Added 2026-10-09 (ADR 0021, part B):* `VoicePromptTests` (10 tests since
2026-10-10, when `sayNeverInsideASentence` was added). They
pin the parts of the text that carry the rules and not every word, so a
rewording that keeps the rules passes. Mutation-checked 2026-10-10 with the composition tests: 15 one-line breakages of the prompt constants and of
`systemPrompt(for:)`, each failing at least one test (the list is in NatterComposition's README), and 9 more for the review's two wording changes (also listed there).
`LaunchArgumentsTests.addendumJoinsCleanly` pinned the junction by the old last
word ("emoji. You may use your tools"); it now pins it by the new one ("what it
does. You may use your tools"). It holds no `.security` test.

*Added 2026-10-03 (natter#205):* `ReadScopeAgreementTests` (`.security`):
for the same private folders and workspace, `restrictionArguments` denies
exactly `ReadScope.denyPaths`' output, and `ReadScope.resolve` refuses each
of those paths (INV-DISPLAY-read-never-wider-than-agent).

*Added 2026-09-28 (natter#204):* two real CLI 2.1.274 captures from the
`present` probe, pinned in `ClaudeCLIHarnessParseTests`: the `tool_progress`
heartbeat the CLI writes every 30 s during a long MCP call
(`tool-progress-heartbeat.json`, parsed as nothing), and the four lines an
interrupt mid-MCP-call produces (`interrupted-mcp-call-*.json`: the ack, the
synthesized error tool_result and the interrupted text parse as nothing; the
`result` with `terminal_reason: aborted_tools` and no `result` string is
`.turnDone(isError: true, message: nil)`). `HarnessLaunchSpec.systemPrompt`'s
doc now names the display sentence NatterComposition appends.

## Open hazards

None carded yet against this module. `RestrictionArgumentsTests` is the
nearest candidate for a future card (a security-relevant golden), but it is
already `.security`-tagged and gate-blocking on its own terms
(CONVENTIONS.md §6), so a card would restate rather than add information.
