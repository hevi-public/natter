# NatterDisplayTests fixtures

`cli-requests.jsonl` — the four request lines a real `claude` 2.1.274 sent to
a stub MCP server over stdio during the natter#202 wire probe, 2026-09-28
(`scratchpad/mcp-probe/fixture-wire.log`, `<` lines only, timestamps and the
`<` prefix stripped, otherwise byte-identical). In order: `initialize`,
`notifications/initialized`, `tools/list`, `tools/call` for `show_diff` with
no `path` argument.

**Only the requests are from the real CLI.** The probe's stub server
(`scratchpad/mcp-probe/stub_server.py`) answered those requests during the
capture, but its replies are not what `DisplayMCPServer` produces — the
stub's `tools/list` description ("Show the workspace diff to the user", no
`inputSchema` description) is a placeholder, not this module's real tool
text. `DisplayMCPServerTests` feeds the four request lines above into the
real `DisplayMCPServer` and asserts on **its own** output — `initialize`
echoing the captured `protocolVersion` (`2025-11-25`), `tools/list`
describing `show_diff` for real, no response to the notification, and
`tools/call` forwarding through an injected sender and wrapping the result as
MCP tool content — not on anything replayed from the stub's log.

`fixture-stream.jsonl` (not copied here) is the corresponding
`--include-partial-messages` stream from the same capture, showing the model
seeing the tool as `mcp__natter-display__show_diff`; nothing in this test
target reads it, since `DisplayMCPServer` never sees that side of the CLI's
own stream-json protocol — it only speaks stdio JSON-RPC to the MCP
subprocess.
