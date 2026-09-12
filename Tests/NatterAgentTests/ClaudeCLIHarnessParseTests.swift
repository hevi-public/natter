import Foundation
import NatterAgent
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

    @Test("a tool_use content_block_start becomes .toolUse with the tool name")
    func toolUseStart() throws {
        guard case .toolUse(let name)? = try parse("tool-use-start") else {
            Issue.record("expected .toolUse"); return
        }
        #expect(name == "Bash")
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

    @Test("garbage and empty lines yield nothing", arguments: ["", "not json", "[1,2]", "{\"no\":\"type\"}"])
    func garbage(line: String) {
        #expect(ClaudeCLIHarness.parse(line: Data(line.utf8)) == nil)
    }
}
