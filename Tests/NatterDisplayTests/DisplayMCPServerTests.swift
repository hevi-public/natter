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

    @Test("tools/list describes show_diff for real, not the probe stub's placeholder")
    func toolsListDescribesShowDiff() async throws {
        let lines = try Self.loadFixtureLines()
        let server = DisplayMCPServer { _ in .error("unused") }
        let response = try await object(server.handle(line: lines[2]))
        #expect(response["id"] as? Int == 1)
        let result = try #require(response["result"] as? [String: Any])
        let tools = try #require(result["tools"] as? [[String: Any]])
        #expect(tools.count == 1)
        #expect(tools[0]["name"] as? String == "show_diff")
        let description = try #require(tools[0]["description"] as? String)
        #expect(description.contains("diff"))
        let schema = try #require(tools[0]["inputSchema"] as? [String: Any])
        let properties = try #require(schema["properties"] as? [String: Any])
        let path = try #require(properties["path"] as? [String: Any])
        #expect(path["type"] as? String == "string")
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
