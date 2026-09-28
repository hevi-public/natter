# NatterDisplayTests fixtures

Captured 2026-09-28 against a real `/opt/homebrew/bin/claude` 2.1.274, by
driving a stub MCP server through `--mcp-config`/`--allowedTools` and
capturing both sides of the wire: the CLI's stdio JSON-RPC traffic to the
stub MCP process (`cli-requests.jsonl` here) and, separately, the CLI's own
`--include-partial-messages` stream-json output for the same turn
(`fixture-stream.jsonl` here). Findings recorded in ADR 0018 and in
`ClaudeCLIHarness.restrictionArguments`'s doc comment: all three allow-rule
forms (server-level `mcp__natter-display`, the exact tool name, `*`)
suppress `can_use_tool` for the tool; a negative control with none of them
still asks; a repeated `--allowedTools` flag is additive; `--mcp-config`'s
`env` reaches the server; without `--strict-mcp-config` the user's own MCP
servers stay loaded; `tools/list` runs at startup, before `system/init`.

## `cli-requests.jsonl`

The four request lines the real CLI sent to the stub server's stdin, in
order: `initialize`, `notifications/initialized`, `tools/list`, `tools/call`
for `show_diff` with no `path` argument.

**Only the requests are from the real CLI.** The stub server's REPLIES during
that capture are not what `DisplayMCPServer` produces — the stub's
`tools/list` description ("Show the workspace diff to the user", no
`inputSchema` description) is a placeholder, not this module's real tool
text. `DisplayMCPServerTests` feeds the four request lines into the real
`DisplayMCPServer` and asserts on **its own** output, not on anything the
stub replied.

## `fixture-stream.jsonl`

Three lines of the CLI's own stream-json output for the SAME turn: a
`content_block_start` for the `tool_use` block, the `assistant` line
carrying it whole (name `mcp__natter-display__show_diff`, empty `input`),
and the `user` line carrying the tool result. This is the CLI's stdout, a
different channel from `cli-requests.jsonl` (the MCP subprocess's stdin) —
kept because it shows what the model sees the tool named as
(`mcp__natter-display__show_diff`) and confirms it arrives as an ordinary
`tool_use` block, nothing display-specific about its shape on that side of
the wire. `Tests/NatterAgentTests/ClaudeCLIHarnessParseTests.
mcpToolUseParsesAsOrdinaryToolActivity` feeds this file's `assistant` line
through `ClaudeCLIHarness.parse` and asserts it becomes a plain
`HarnessEvent.toolUse` with `fileEdit: nil` — the display tool shows up as
tool activity in the transcript, never as a file edit.

## `cli-present-interrupt.jsonl` (added 2026-09-28, natter#204)

Two request lines the real CLI 2.1.274 sent to a stub MCP server during the
`present` probe (`claude -p` driven over stream-json, the stub sleeping 60 s
on the call, then an interrupt control_request on stdin): the `tools/call`
for `present`, and the `notifications/cancelled` the CLI sent about 12 ms
after the interrupt. The stub's schema allowed bare-string steps, so the
model's `{"steps": ["draft", "review", "ship"]}` is a real shape the real
validator has to refuse — `DisplayMCPServerTests.realBareStringCallIsRefused`
feeds it to `DisplayMCPServer` and asserts on its own output. The CLI's
stdout side of the same interrupt is
`Tests/NatterAgentTests/Fixtures/stream-json/interrupted-mcp-call-*.json`.
