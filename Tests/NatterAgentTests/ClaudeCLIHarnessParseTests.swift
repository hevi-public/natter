import Foundation
import NatterAgent
import NatterProtocol
import NatterTestSupport
import Testing

/// Pins `ClaudeCLIHarness.parse(line:)` against one recorded stream-json line
/// per shape (Fixtures/stream-json). This is the decoder the future
/// `ScriptedAgentHarness` shares with production. Moved here with the function
/// in PR 2.2; the assertions are unchanged.
struct ClaudeCLIHarnessParseTests {
    private func parse(_ fixture: String) throws -> HarnessEvent? {
        var line = try Fixtures.data("stream-json/\(fixture).json", in: .module)
        // Fixtures are files with a trailing newline; the reader hands parse a
        // line with the newline already stripped.
        if line.last == 0x0A { line.removeLast() }
        return ClaudeCLIHarness.parse(line: line)
    }

    @Test("system/init becomes .ready with the session and resolved model")
    func systemInit() throws {
        guard case .ready(let session, let model)? = try parse("system-init") else {
            Issue.record("expected .ready"); return
        }
        #expect(session == "7c1c7d3e-5a1b-4f7e-9d2a-1234567890ab")
        #expect(model == "claude-sonnet-4-5-20250929")
    }

    @Test("a text_delta becomes .delta with its text")
    func textDelta() throws {
        guard case .delta(let text)? = try parse("text-delta") else {
            Issue.record("expected .delta"); return
        }
        #expect(text == "Hello there.")
    }

    @Test("a thinking_delta is not a text delta and yields nothing")
    func thinkingDeltaIgnored() throws {
        #expect(try parse("thinking-delta") == nil)
    }

    @Test("content_block_stop becomes .blockDone")
    func blockStop() throws {
        guard case .blockDone? = try parse("content-block-stop") else {
            Issue.record("expected .blockDone"); return
        }
    }

    /// Its `input` is always `{}` — the input streams afterwards — so a line
    /// built here could only ever name the tool (natter#167).
    @Test("a tool_use content_block_start yields nothing: its input has not streamed yet")
    func toolUseStartIgnored() throws {
        #expect(try parse("tool-use-start") == nil)
    }

    /// `assistant-tool-use.json` is a real line from CLI 2.1.267, captured
    /// 2026-09-24 (the call was denied; nothing ran).
    @Test("an assistant line's tool_use block becomes .toolUse with the finished input")
    func assistantToolUse() throws {
        guard case .toolUse(let name, let raw, let structured, let fileEdit)? = try parse("assistant-tool-use")
        else { Issue.record("expected .toolUse"); return }
        #expect(name == "Bash")
        #expect(raw == "ls -la /tmp/natter-capture-nonexistent")
        #expect(!structured)
        #expect(fileEdit == nil)
    }

    /// `assistant-mcp-display-tool-use.json` is a real line from CLI 2.1.274,
    /// captured 2026-09-28 while building the display channel (natter#202
    /// phase A/B; `Tests/NatterDisplayTests/Fixtures/README.md` describes the
    /// capture). The display tool is an ordinary `mcp__<server>__<tool>` call
    /// on this side of the wire — nothing display-specific about its shape —
    /// so it decodes exactly like any other tool_use, and `fileEdit` is nil
    /// because `ClaudeFileEdit.fileEdit` only recognizes Edit/MultiEdit/Write.
    /// The display tool shows up in the transcript as tool activity, never as
    /// a file edit.
    @Test("an mcp__natter-display__show_diff tool_use parses as ordinary tool activity, not a file edit")
    func mcpToolUseParsesAsOrdinaryToolActivity() throws {
        guard case .toolUse(let name, let raw, let structured, let fileEdit)?
            = try parse("assistant-mcp-display-tool-use")
        else { Issue.record("expected .toolUse"); return }
        #expect(name == "mcp__natter-display__show_diff")
        #expect(raw == "")   // an empty {} input: no recognized key, empty compact JSON falls back to ""
        #expect(!structured)
        #expect(fileEdit == nil)
    }

    /// The transcript line and the approval must describe one call from the
    /// same fields, or they can say different things about it. Both lines are
    /// from the same captured call.
    @Test("the tool line reads the same argument as the approval for the same call")
    func toolUseAndAskAgree() throws {
        guard case .toolUse(let name, let raw, let structured, _)? = try parse("assistant-tool-use"),
              case .permissionAsk(let ask)? = try parse("can-use-tool-same-call")
        else { Issue.record("expected .toolUse and .permissionAsk"); return }
        #expect(name == ask.toolName)
        #expect(raw == ask.rawArgument)
        #expect(structured == ask.rawArgumentIsStructured)
    }

    private func fileEdit(_ fixture: String) throws -> FileEdit? {
        guard case .toolUse(_, _, _, let edit)? = try parse(fixture) else {
            Issue.record("expected .toolUse"); return nil
        }
        return edit
    }

    /// `assistant-edit.json` and `assistant-write.json` are real lines from CLI
    /// 2.1.274, captured 2026-09-27 in a scratch folder (the edits ran there
    /// under `--permission-mode acceptEdits`). `assistant-multiedit.json` is
    /// hand-built from the tool's schema: that capture's model never chose
    /// MultiEdit, so its key names are unverified (ADR 0017).
    @Test("an Edit call carries its old and new strings as a file edit keyed by the tool_use id")
    func editCall() throws {
        let edit = try #require(try fileEdit("assistant-edit"))
        #expect(edit.id == "toolu_01F6CGwLWuh8fUxC4eDen7Dh")
        #expect(edit.kind == .edit)
        #expect(edit.filePath == "/private/tmp/claude-501/-Users-hevi-Projects-claude-code-speech-test--claude-worktrees-cool-raman-ab1a54/b29133fb-5344-47b0-a1be-0995a02c0bfa/scratchpad/capture/x.txt")
        #expect(edit.replacements == [
            FileEdit.Replacement(oldText: "hello\nworld", newText: "hello\nthere")])
    }

    @Test("a MultiEdit call carries every replacement, in order, with replace_all")
    func multiEditCall() throws {
        let edit = try #require(try fileEdit("assistant-multiedit"))
        #expect(edit.kind == .edit)
        #expect(edit.replacements == [
            FileEdit.Replacement(oldText: "let a = 1", newText: "let a = 2"),
            FileEdit.Replacement(oldText: "foo", newText: "bar", replaceAll: true),
        ])
    }

    @Test("a Write call is a whole-file edit from nothing to its content")
    func writeCall() throws {
        let edit = try #require(try fileEdit("assistant-write"))
        #expect(edit.id == "toolu_0174d9R9fhL8tsrUPBS5YyUo")
        #expect(edit.kind == .write)
        #expect(edit.fileName == "y.txt")
        #expect(edit.replacements == [FileEdit.Replacement(oldText: "", newText: "new file")])
    }

    @Test("a MultiEdit with a malformed replacement is not shown at all rather than in part")
    func multiEditPartialRejected() {
        let input: [String: Any] = [
            "file_path": "/x", "edits": [["old_string": "a", "new_string": "b"], ["old_string": "c"]],
        ]
        #expect(ClaudeFileEdit.fileEdit(id: "t", toolName: "MultiEdit", input: input) == nil)
    }

    @Test("a file edit without an id is dropped: the window could not address it later")
    func missingIDRejected() {
        let input: [String: Any] = ["file_path": "/x", "old_string": "a", "new_string": "b"]
        #expect(ClaudeFileEdit.fileEdit(id: nil, toolName: "Edit", input: input) == nil)
        #expect(ClaudeFileEdit.fileEdit(id: "t", toolName: "Edit", input: input) != nil)
    }

    @Test("a subagent's own tool call yields nothing")
    func subagentToolUseIgnored() throws {
        #expect(try parse("assistant-tool-use-subagent") == nil)
    }

    @Test("an assistant line with only text yields nothing; the deltas carried it")
    func assistantTextIgnored() throws {
        #expect(try parse("assistant-text") == nil)
    }

    @Test("a can_use_tool control_request becomes .permissionAsk carrying the raw argument")
    func canUseTool() throws {
        guard case .permissionAsk(let ask)? = try parse("can-use-tool") else {
            Issue.record("expected .permissionAsk"); return
        }
        #expect(ask.requestID == "req_42")
        #expect(ask.toolName == "Bash")
        #expect(ask.displayName == "Bash")
        // The summary prefers the CLI's description; the raw argument is the
        // command itself, which is what gets spoken and paraphrased.
        #expect(ask.inputSummary == "Show working tree status")
        #expect(ask.rawArgument == "git status")
        #expect(!ask.rawArgumentIsStructured)
    }

    @Test("a control_request of another subtype yields nothing")
    func otherControlRequestIgnored() throws {
        #expect(try parse("control-request-other") == nil)
    }

    @Test("control_cancel_request becomes .permissionCancelled with the id")
    func controlCancel() throws {
        guard case .permissionCancelled(let id)? = try parse("control-cancel") else {
            Issue.record("expected .permissionCancelled"); return
        }
        #expect(id == "req_42")
    }

    @Test("a successful result becomes .turnDone(isError: false)")
    func resultOK() throws {
        guard case .turnDone(let isError, let message)? = try parse("result-ok") else {
            Issue.record("expected .turnDone"); return
        }
        #expect(!isError)
        #expect(message == "Hello there.")
    }

    @Test("an error result becomes .turnDone(isError: true) with its message")
    func resultError() throws {
        guard case .turnDone(let isError, let message)? = try parse("result-error") else {
            Issue.record("expected .turnDone"); return
        }
        #expect(isError)
        #expect(message == "Not logged in")
    }

    @Test("an unknown type yields nothing")
    func unknownType() throws {
        #expect(try parse("unknown-type") == nil)
    }

    /// `tool-progress-heartbeat.json` is a real line from CLI 2.1.274,
    /// captured 2026-09-28 (natter#204's probe: a stub MCP server holding a
    /// `present` call for 150 s). While an MCP call is in flight the CLI
    /// writes one every 30 s; it carries `parent_tool_use_id` and the tool's
    /// name, and is not a turn event. It must stay harmless — nothing for the
    /// host to act on mid-presentation.
    @Test("the CLI's tool_progress heartbeat during a long MCP call yields nothing")
    func toolProgressHeartbeatIgnored() throws {
        let line = try Fixtures.data("stream-json/tool-progress-heartbeat.json", in: .module)
        let json = try #require(try JSONSerialization.jsonObject(with: line) as? [String: Any])
        #expect(json["type"] as? String == "tool_progress")
        #expect(json["heartbeat"] as? Bool == true)
        #expect(json["tool_name"] as? String == "mcp__natter-display__present")
        #expect(try parse("tool-progress-heartbeat") == nil)
    }

    /// The four lines CLI 2.1.274 wrote, in order, when an interrupt
    /// control_request arrived while a `present` MCP call was in flight
    /// (captured 2026-09-28, natter#204's probe): the interrupt's ack, the
    /// tool_result it synthesized ("The user doesn't want to proceed…",
    /// `is_error: true`) — the MCP server's own late answer never reaches the
    /// model — the "[Request interrupted by user for tool use]" text, and a
    /// `result` with `is_error: true`, `terminal_reason: aborted_tools` and no
    /// `result` string. Only the last is a turn event; natter reads it as the
    /// ack of its own interrupt.
    @Test("an interrupt mid-MCP-call: the ack, the synthesized tool_result and the text are silent; the result ends the turn as an error")
    func interruptedMCPCall() throws {
        #expect(try parse("interrupted-mcp-call-control-response") == nil)
        #expect(try parse("interrupted-mcp-call-tool-result") == nil)
        #expect(try parse("interrupted-mcp-call-user-text") == nil)
        guard case .turnDone(let isError, let message)? = try parse("interrupted-mcp-call-result") else {
            Issue.record("expected .turnDone"); return
        }
        #expect(isError)
        #expect(message == nil)
    }

    @Test("garbage and empty lines yield nothing", arguments: ["", "not json", "[1,2]", "{\"no\":\"type\"}"])
    func garbage(line: String) {
        #expect(ClaudeCLIHarness.parse(line: Data(line.utf8)) == nil)
    }
}
