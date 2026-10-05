import Foundation
import NatterProtocol
import NatterSupport
import Testing
@testable import NatterDisplay

/// Feeds `DisplayMCPServer` the CLI 2.1.274 request lines captured 2026-09-28
/// (`Fixtures/cli-requests.jsonl`, see its README for what is real vs. the
/// probe's stub). Asserts on THIS server's own output, not on anything the
/// stub replied during the capture.
struct DisplayMCPServerTests {
    static func loadFixtureLines() throws -> [Data] {
        let url = try #require(
            Bundle.module.url(forResource: "cli-requests", withExtension: "jsonl", subdirectory: "Fixtures"))
        let content = try String(contentsOf: url, encoding: .utf8)
        return content
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { Data($0.utf8) }
    }

    /// Parses a response line back into a dictionary rather than comparing
    /// bytes: `JSONSerialization.data(withJSONObject:)` makes no key-order
    /// promise, so a byte golden here would be flaky rather than meaningful.
    private func object(_ data: Data?) throws -> [String: Any] {
        let data = try #require(data)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("initialize echoes the id and the captured protocolVersion")
    func initializeEchoes() async throws {
        let lines = try Self.loadFixtureLines()
        let server = DisplayMCPServer { _ in .error("unused") }
        let response = try await object(server.handle(line: lines[0]))
        #expect(response["id"] as? Int == 0)
        let result = try #require(response["result"] as? [String: Any])
        #expect(result["protocolVersion"] as? String == "2025-11-25")
        let capabilities = try #require(result["capabilities"] as? [String: Any])
        #expect(capabilities["tools"] != nil)
        let serverInfo = try #require(result["serverInfo"] as? [String: Any])
        #expect(serverInfo["name"] as? String == "natter-display")
    }

    @Test("notifications/initialized gets no response, ever")
    func notificationIsIgnored() async throws {
        let lines = try Self.loadFixtureLines()
        let server = DisplayMCPServer { _ in .error("unused") }
        #expect(await server.handle(line: lines[1]) == nil)
    }

    /// natter#204 added `present` as the second tool and natter#206 phase B
    /// `show` as the third, so this finds `show_diff` by name instead of
    /// asserting it is the only one.
    @Test("tools/list describes show_diff for real, not the probe stub's placeholder")
    func toolsListDescribesShowDiff() async throws {
        let lines = try Self.loadFixtureLines()
        let server = DisplayMCPServer { _ in .error("unused") }
        let response = try await object(server.handle(line: lines[2]))
        #expect(response["id"] as? Int == 1)
        let result = try #require(response["result"] as? [String: Any])
        let tools = try #require(result["tools"] as? [[String: Any]])
        #expect(tools.map { $0["name"] as? String } == ["show_diff", "present", "show", "show_file"])
        let showDiff = tools[0]
        let description = try #require(showDiff["description"] as? String)
        #expect(description.contains("diff"))
        let schema = try #require(showDiff["inputSchema"] as? [String: Any])
        let properties = try #require(schema["properties"] as? [String: Any])
        let path = try #require(properties["path"] as? [String: Any])
        #expect(path["type"] as? String == "string")
    }

    @Test("tools/list describes present: steps with a required say, and the rules the validator enforces")
    func toolsListDescribesPresent() async throws {
        let lines = try Self.loadFixtureLines()
        let server = DisplayMCPServer { _ in .error("unused") }
        let result = try #require(try await object(server.handle(line: lines[2]))["result"] as? [String: Any])
        let tools = try #require(result["tools"] as? [[String: Any]])
        let present = try #require(tools.first { $0["name"] as? String == "present" })
        let description = try #require(present["description"] as? String)
        for phrase in ["highlighted in the Display window", "never read code aloud", "new-file line numbers",
                       "not an error", "top-level `file` when it names none", "changes nothing",
                       "returns when the narration ends", "At most 8 steps"] {
            #expect(description.contains(phrase), "description lacks \"\(phrase)\"")
        }
        let schema = try #require(present["inputSchema"] as? [String: Any])
        #expect(schema["required"] as? [String] == ["steps"])
        let steps = try #require((schema["properties"] as? [String: Any])?["steps"] as? [String: Any])
        #expect(steps["maxItems"] as? Int == 8)
        let item = try #require(steps["items"] as? [String: Any])
        #expect(item["required"] as? [String] == ["say"])
        let say = try #require((item["properties"] as? [String: Any])?["say"] as? [String: Any])
        #expect(say["maxLength"] as? Int == 240)
    }

    /// The owner's rule for where a highlighted range ends (2026-10-03): the
    /// model kept ending a range one line before the next declaration, which
    /// lit that declaration's blank line and doc comment.
    @Test("present's lines description says a range ends at its own last line, not the next declaration's start minus one")
    func linesDescriptionSaysWhereARangeEnds() async throws {
        let lines = try Self.loadFixtureLines()
        let server = DisplayMCPServer { _ in .error("unused") }
        let result = try #require(try await object(server.handle(line: lines[2]))["result"] as? [String: Any])
        let tools = try #require(result["tools"] as? [[String: Any]])
        let present = try #require(tools.first { $0["name"] as? String == "present" })
        let schema = try #require(present["inputSchema"] as? [String: Any])
        let steps = try #require((schema["properties"] as? [String: Any])?["steps"] as? [String: Any])
        let item = try #require(steps["items"] as? [String: Any])
        let linesProperty = try #require((item["properties"] as? [String: Any])?["lines"] as? [String: Any])
        let description = try #require(linesProperty["description"] as? String)
        #expect(description == """
            new-file line numbers to highlight while this step is spoken: "12" or "12-18". End a range at its \
            own last line, never at the next declaration's start minus one — the blank line and doc comment in \
            that gap belong to the declaration below them. Take a diff hunk's boundaries or a symbol's full \
            extent, and read the span when unsure.
            """)
        #expect(description.contains("next declaration's start minus one"))
    }

    /// Without `readOnlyHint` the CLI runs the other tool calls of the same
    /// assistant message only after a display call returns (verified
    /// 2026-09-28, CLI 2.1.274): an approval from that message cannot land in
    /// the middle of a presentation. Adding the hint would let it.
    @Test("no tool carries annotations.readOnlyHint, so the CLI serializes other calls behind a presentation")
    func noReadOnlyHint() async throws {
        let lines = try Self.loadFixtureLines()
        let server = DisplayMCPServer { _ in .error("unused") }
        let result = try #require(try await object(server.handle(line: lines[2]))["result"] as? [String: Any])
        let tools = try #require(result["tools"] as? [[String: Any]])
        #expect(tools.count == 4)
        for tool in tools {
            let annotations = tool["annotations"] as? [String: Any]
            #expect(annotations?["readOnlyHint"] == nil, "\(tool["name"] ?? "?") must not be read-only")
        }
    }

    // MARK: present (natter#204)

    static func loadPresentFixtureLines() throws -> [Data] {
        let url = try #require(
            Bundle.module.url(forResource: "cli-present-interrupt", withExtension: "jsonl", subdirectory: "Fixtures"))
        return try String(contentsOf: url, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { Data($0.utf8) }
    }

    /// The first line is a real `tools/call` from CLI 2.1.274, made against
    /// the probe's permissive stub schema, whose steps are bare strings.
    @Test("a real present call with bare-string steps gets an isError result and never reaches the app")
    func realBareStringCallIsRefused() async throws {
        let lines = try Self.loadPresentFixtureLines()
        let reached = LockedBox(false)
        let server = DisplayMCPServer(sender: { _ in .error("unused") }, presenter: { _ in
            reached.set(true)
            return .presented("should not happen")
        })
        let response = try await object(server.handle(line: lines[0]))
        #expect(response["id"] as? Int == 2)
        #expect(response["error"] == nil, "a refusal is a tool result, not a protocol error")
        let result = try #require(response["result"] as? [String: Any])
        #expect(result["isError"] as? Bool == true)
        let text = try #require((result["content"] as? [[String: Any]])?.first?["text"] as? String)
        #expect(text.contains("not a bare string"))
        #expect(!reached.get())
    }

    @Test("the CLI's notifications/cancelled after an interrupt gets no response")
    func cancelledNotificationIsIgnored() async throws {
        let lines = try Self.loadPresentFixtureLines()
        let server = DisplayMCPServer { _ in .error("unused") }
        #expect(await server.handle(line: lines[1]) == nil)
    }

    @Test("a valid present call forwards the parsed script and returns the result sentence as ordinary content")
    func validPresentForwards() async throws {
        let request = #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"present","arguments":{"file":"a.swift","steps":[{"say":"Look here.","lines":"3-5"}]}}}"#
        let forwarded = LockedBox<PresentationScript?>(nil)
        let server = DisplayMCPServer(sender: { _ in .error("unused") }, presenter: { script in
            forwarded.set(script)
            return .presented("stopped during step 1 of 1 (barge-in)")
        })
        let response = try await object(server.handle(line: Data(request.utf8)))
        #expect(forwarded.get() == PresentationScript(
            file: "a.swift", steps: [PresentationStep(say: "Look here.", lines: LineRange(start: 3, end: 5))]))
        let result = try #require(response["result"] as? [String: Any])
        #expect(result["isError"] == nil, "a stopped presentation is news, not a failure")
        let text = (result["content"] as? [[String: Any]])?.first?["text"] as? String
        #expect(text == "stopped during step 1 of 1 (barge-in)")
    }

    @Test("a present call the app refuses comes back as isError with the app's own message")
    func appRefusalIsToolLevelError() async throws {
        let request = #"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"present","arguments":{"steps":[{"say":"Hi."}]}}}"#
        let server = DisplayMCPServer(sender: { _ in .error("unused") }, presenter: { _ in .error("already presenting") })
        let result = try #require(try await object(server.handle(line: Data(request.utf8)))["result"] as? [String: Any])
        #expect(result["isError"] as? Bool == true)
        #expect((result["content"] as? [[String: Any]])?.first?["text"] as? String == "already presenting")
    }

    @Test("tools/call for show_diff with no path forwards path: nil and wraps a success")
    func toolsCallSuccessWrapsPanelID() async throws {
        let lines = try Self.loadFixtureLines()
        let forwarded = LockedBox<DisplayCommand?>(nil)
        let server = DisplayMCPServer { command in
            forwarded.set(command)
            return .ok(PanelID(rawValue: "p1"))
        }
        let response = try await object(server.handle(line: lines[3]))
        #expect(response["id"] as? Int == 2)
        #expect(forwarded.get() == .showDiff(path: nil))
        let result = try #require(response["result"] as? [String: Any])
        #expect(result["isError"] == nil)
        let content = try #require(result["content"] as? [[String: Any]])
        #expect(content.first?["text"] as? String == "Showing the diff in panel p1.")
    }

    @Test("tools/call reports a display failure as a tool-level error, not a protocol error")
    func toolsCallFailureIsToolLevel() async throws {
        let request = #"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"show_diff","arguments":{"path":"a.swift"}}}"#
        let server = DisplayMCPServer { _ in .error("no such socket") }
        let response = try await object(server.handle(line: Data(request.utf8)))
        // Still a well-formed JSON-RPC SUCCESS envelope: no "error" key at
        // the protocol level, so the harness does not treat this as the
        // call itself failing (ADR 0018: "a display failure must never
        // become a voice failure").
        #expect(response["error"] == nil)
        let result = try #require(response["result"] as? [String: Any])
        #expect(result["isError"] as? Bool == true)
        let content = try #require(result["content"] as? [[String: Any]])
        let text = try #require(content.first?["text"] as? String)
        #expect(text.contains("display unavailable"))
        #expect(text.contains("no such socket"))
    }

    @Test("an unknown tool name is a tool-level error naming it")
    func unknownToolIsToolLevelError() async throws {
        let request = #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"close","arguments":{}}}"#
        let server = DisplayMCPServer { _ in .error("should not be called") }
        let response = try await object(server.handle(line: Data(request.utf8)))
        let result = try #require(response["result"] as? [String: Any])
        #expect(result["isError"] as? Bool == true)
        let content = try #require(result["content"] as? [[String: Any]])
        #expect((content.first?["text"] as? String)?.contains("close") == true)
    }

    @Test("an unknown method is a JSON-RPC protocol error, -32601")
    func unknownMethodIsProtocolError() async throws {
        let request = #"{"jsonrpc":"2.0","id":7,"method":"resources/list"}"#
        let server = DisplayMCPServer { _ in .error("unused") }
        let response = try await object(server.handle(line: Data(request.utf8)))
        let error = try #require(response["error"] as? [String: Any])
        #expect(error["code"] as? Int == -32601)
    }
}
