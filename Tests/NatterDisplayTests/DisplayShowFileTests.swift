import Foundation
import NatterProtocol
import NatterSupport
import Testing
@testable import NatterDisplay

/// The `show_file` tool (natter#205): what the model reads in `tools/list`,
/// the shape rules the helper and the socket both apply, and that a
/// refusal's words reach the agent unchanged. Whether a path may be READ is
/// not decided here: that is `ReadScope.resolve`, run by the socket's
/// handler in `VoiceSession` (`VoiceSessionShowFileTests`).
struct DisplayShowFileToolTests {
    private func call(_ arguments: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": 9, "method": "tools/call",
            "params": ["name": "show_file", "arguments": arguments],
        ] as [String: Any])
    }

    private func result(_ line: Data?) throws -> [String: Any] {
        let data = try #require(line)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require(object["result"] as? [String: Any])
    }

    private func text(_ result: [String: Any]) -> String? {
        (result["content"] as? [[String: Any]])?.first?["text"] as? String
    }

    static var refused: [([String: Any], String)] { [
        ([:], "show_file needs `path`"),
        (["path": ""], "show_file needs `path`"),
        (["path": 3], "show_file needs `path`"),
        (["path": "a\u{0}b"], "show_file needs `path`"),
        (["path": String(repeating: "a", count: 1025)], "longer than 1024 bytes"),
        (["path": "a.swift", "lines": "0"], "`lines` must be"),
        (["path": "a.swift", "lines": "9-3"], "`lines` must be"),
        (["path": "a.swift", "lines": 12], "`lines` must be"),
        (["path": "a.swift", "panel": "../x"], "panel must be"),
        (["path": "a.swift", "panel": "changes"], "workspace diff"),
    ] }

    @Test("a show_file of the wrong shape is an isError naming the rule, and nothing reaches the socket",
          .tags(.security), arguments: 0..<refused.count)
    func refusedBeforeTheSocket(_ index: Int) async throws {
        let (arguments, message) = Self.refused[index]
        let reached = LockedBox(false)
        let server = DisplayMCPServer(sender: { _ in .error("unused") }, shower: { _, _ in
            reached.set(true)
            return .ok(PanelID(rawValue: "should-not-happen"))
        })
        let result = try await result(server.handle(line: call(arguments)))
        #expect(result["isError"] as? Bool == true)
        #expect(text(result)?.contains(message) == true, "\(text(result) ?? "nil") lacks \(message)")
        #expect(!reached.get())
    }

    @Test("a valid show_file reaches the socket as showFile with its panel, and the result names the panel")
    func validCallReachesTheSocket() async throws {
        let received = LockedBox<(DisplayCommand, PanelID?)?>(nil)
        let server = DisplayMCPServer(sender: { _ in .error("unused") }, shower: { command, panel in
            received.set((command, panel))
            return .ok(panel ?? PanelID(rawValue: "panel-0123abcd"))
        })
        let named = try await result(server.handle(line: call(["path": "Sources/a.swift", "lines": "3-4", "panel": "src"])))
        #expect(named["isError"] == nil)
        #expect(received.get()?.0 == .showFile(path: "Sources/a.swift", lines: LineRange(start: 3, end: 4)))
        #expect(received.get()?.1 == PanelID(rawValue: "src"))
        #expect(text(named)?.contains(#"call show_file with panel "src""#) == true)
        #expect(text(named)?.contains(#"give present steps panel "src" and focus {"lines": "12-18"}"#) == true)
    }

    @Test("the app's refusal reaches the agent verbatim, the same words for a missing file as a forbidden one")
    func refusalIsVerbatim() async throws {
        let server = DisplayMCPServer(sender: { _ in .error("unused") }, shower: { _, _ in
            .error(ReadScope.refusalMessage)
        })
        for path in ["missing.swift", "../../.ssh/id_ed25519"] {
            let result = try await result(server.handle(line: call(["path": path])))
            #expect(result["isError"] as? Bool == true)
            #expect(text(result) == ReadScope.refusalMessage)
        }
    }

    @Test("tools/list describes show_file: a path, never content, and the read rules")
    func toolsListDescribesShowFile() async throws {
        let server = DisplayMCPServer { _ in .error("unused") }
        let line = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "tools/list"])
        let tools = try #require(try await result(server.handle(line: line))["tools"] as? [[String: Any]])
        let tool = try #require(tools.first { $0["name"] as? String == "show_file" })
        let description = try #require(tool["description"] as? String)
        for phrase in ["natter reads the file itself", "private folders", "exactly as you would be refused",
                       "256 KiB", "pass it as `panel`", "present's steps"] {
            #expect(description.contains(phrase), "description lacks \"\(phrase)\"")
        }
        #expect(tool["annotations"] == nil, "no readOnlyHint, like the other display tools")
        let schema = try #require(tool["inputSchema"] as? [String: Any])
        #expect(schema["required"] as? [String] == ["path"])
        let properties = try #require(schema["properties"] as? [String: Any])
        #expect(Set(properties.keys) == ["path", "lines", "panel"])
    }

    @Test("show refuses the code template, pointing at show_file, and never offers it", .tags(.security))
    func codeTemplateIsRefusedByShow() async throws {
        let data = JSONValue.object(["path": .string("a.swift"), "text": .string("let fake = 1")])
        #expect(ShowCall.validate(.show(template: .code, data: data), panel: nil) == .reservedTemplate(.code))
        #expect(ShowCall.parse(arguments: ["template": "code", "data": ["path": "a.swift", "text": "x"]])
            == .failure(.reservedTemplate(.code)))
        #expect(ShowCall.Problem.reservedTemplate(.code).message.contains("use show_file"))
        #expect(!CanvasTemplateName.agentSelectable.contains(.code))
        #expect(!ShowCall.Problem.unknownTemplate("x").message.contains("code"))
    }
}

/// The socket server holds a `show_file` to the helper's shape rules and
/// refuses a panel `step` outright: a step comes only from a presentation's
/// scheduler, after `present`'s own validation, never from a token holder.
struct DisplaySocketShowFileTests {
    private func shortTempDirectory() throws -> String {
        let suffix = (0..<6).map { _ in "0123456789abcdef".randomElement()! }
        let directory = "/private/tmp/nf-\(String(suffix))"
        try FileManager.default.createDirectory(
            atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return directory
    }

    private func offPool<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: body()) }
        }
    }

    static let refused: [(DisplayCommand, PanelID?)] = [
        (.showFile(path: ""), nil),
        (.showFile(path: String(repeating: "a", count: 1025)), nil),
        (.showFile(path: "a.swift"), PanelID(rawValue: "changes")),
        (.showFile(path: "a.swift"), PanelID(rawValue: "a/b")),
        (.step(panel: PanelID(rawValue: "notes"), focus: .object(["lines": .string("1")])), nil),
        (.step(panel: PanelID(rawValue: "notes"), focus: .object([:])), PanelID(rawValue: "notes")),
    ]

    @Test("a malformed show_file, or any step, is refused by the socket server before the handler",
          .tags(.security), arguments: 0..<refused.count)
    func refusedBeforeTheHandler(_ index: Int) async throws {
        let (command, panel) = Self.refused[index]
        let directory = try shortTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let token = DisplayToken()
        let handlerCalled = LockedBox(false)
        let server = try DisplaySocketServer.bind(path: directory + "/d.sock", token: token) { _, _ in
            handlerCalled.set(true)
            return .success(PanelID(rawValue: "should-not-happen"))
        }
        defer { server.stop() }
        let client = DisplaySocketClient(socketPath: directory + "/d.sock", token: token.rawValue)
        let response = await offPool { client.send(command, panel: panel) }
        guard case .error = response else {
            Issue.record("expected a refusal, got \(response)")
            return
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(!handlerCalled.get())
    }

    @Test("a show_file naming no panel reaches the handler with a minted canvas panel")
    func panelIsMinted() async throws {
        let directory = try shortTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let token = DisplayToken()
        let server = try DisplaySocketServer.bind(path: directory + "/d.sock", token: token) { _, panel in
            .success(panel ?? PanelID(rawValue: "none"))
        }
        defer { server.stop() }
        let client = DisplaySocketClient(socketPath: directory + "/d.sock", token: token.rawValue)
        guard case .ok(let minted) = await offPool({ client.send(.showFile(path: "a.swift")) }) else {
            Issue.record("expected a panel")
            return
        }
        #expect(minted.isCanvasPanel && minted.rawValue.hasPrefix("panel-"))
    }
}
