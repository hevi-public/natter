import Darwin
import Foundation
import NatterProtocol
import NatterSupport
import Testing
@testable import NatterDisplay

/// The canvas `show` tool (ADR 0019 item 6, natter#206 phase B, 2026-10-03):
/// what the model reads in `tools/list`, what the helper refuses before the
/// socket, and what reaches the socket when it passes.
struct DisplayShowToolTests {
    private func call(_ arguments: [String: Any], id: Int = 7) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": id, "method": "tools/call",
            "params": ["name": "show", "arguments": arguments],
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

    static var markdown: [String: Any] { ["markdown": "# Notes"] }
    static var oversized: [String: Any] { ["markdown": String(repeating: "x", count: DisplayLimits.maxShowDataBytes)] }

    /// Every rule the helper enforces, each with the words the agent reads.
    static var refused: [(String, [String: Any], String)] { [
        ("unknown template", ["template": "html", "data": markdown], "unknown template \"html\""),
        ("missing template", ["data": markdown], "unknown template"),
        ("invalid panel name", ["template": "markdown", "data": markdown, "panel": "../etc"], "panel must be"),
        ("panel not a string", ["template": "markdown", "data": markdown, "panel": 3], "panel must be"),
        ("the Workspace panel", ["template": "markdown", "data": markdown, "panel": "changes"], "workspace diff"),
        ("title too long", ["template": "markdown", "data": markdown, "title": String(repeating: "t", count: 81)],
         "longer than 80"),
        ("data not an object", ["template": "markdown", "data": "# Notes"], "data must be a JSON object"),
        ("markdown not a string", ["template": "markdown", "data": ["markdown": 5]], "data.markdown must be a string"),
        ("data over 240 KiB", ["template": "markdown", "data": oversized], "the limit is 245760 bytes"),
    ] }

    @Test("a show the rules refuse is an isError result naming the rule, and nothing reaches the socket",
          .tags(.security), arguments: 0..<refused.count)
    func refusedBeforeTheSocket(_ index: Int) async throws {
        let (_, arguments, message) = Self.refused[index]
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

    @Test("a valid show reaches the socket with its panel, and the result tells the agent the panel to reuse")
    func validShowReachesTheSocket() async throws {
        let received = LockedBox<(DisplayCommand, PanelID?)?>(nil)
        let server = DisplayMCPServer(sender: { _ in .error("unused") }, shower: { command, panel in
            received.set((command, panel))
            return .ok(panel ?? PanelID(rawValue: "panel-0123abcd"))
        })
        let named = try await result(server.handle(line: call(
            ["template": "markdown", "data": Self.markdown, "panel": "notes", "title": "Meeting notes"])))
        #expect(named["isError"] == nil)
        #expect(received.get()?.0 == .show(
            template: .markdown, data: .object(["markdown": .string("# Notes")]), title: "Meeting notes"))
        #expect(received.get()?.1 == PanelID(rawValue: "notes"))
        #expect(text(named) == #"Showing it in panel "notes". To replace it later, call show with panel "notes"."#)

        let fresh = try await result(server.handle(line: call(["template": "markdown", "data": Self.markdown])))
        #expect(received.get()?.1 == nil, "no panel named: the socket server mints one")
        #expect(text(fresh)?.contains(#"panel "panel-0123abcd""#) == true)
    }

    @Test("a socket failure is a tool-level error, never a protocol error")
    func socketFailureIsToolError() async throws {
        let server = DisplayMCPServer(sender: { _ in .error("unused") }, shower: { _, _ in .error("unauthorized") })
        let result = try await result(server.handle(line: call(["template": "markdown", "data": Self.markdown])))
        #expect(result["isError"] as? Bool == true)
        #expect(text(result) == "display unavailable: unauthorized")
    }

    @Test("tools/list describes show: each template with its data shape, the panel alphabet, the limits")
    func toolsListDescribesShow() async throws {
        let server = DisplayMCPServer { _ in .error("unused") }
        let line = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "tools/list"])
        let tools = try #require(try await result(server.handle(line: line))["tools"] as? [[String: Any]])
        let show = try #require(tools.first { $0["name"] as? String == "show" })
        let description = try #require(show["description"] as? String)
        for phrase in [#"markdown: {"markdown": string}"#, "raw HTML in it is shown as text", "pass it as `panel`",
                       "At most 8 panels", "240 KiB", "at most 80 characters"] {
            #expect(description.contains(phrase), "description lacks \"\(phrase)\"")
        }
        // natter#215: every template the agent may choose, with its shape, comes from CanvasTemplateName, so a
        // new one needs no edit here. The ones natter feeds itself (`diff`, `code`) are not offered at all.
        for template in CanvasTemplateName.agentSelectable {
            #expect(description.contains("\(template.rawValue): \(template.dataDescription)"), "\(template)")
        }
        for phrase in [#"graph: {"nodes": [{"id": string, "label"?: string, "group"?: string}]"#,
                       "an edge points down from `from` to `to`", "at most 200 nodes and 800 edges",
                       #"chart: {"kind"?: "line" | "bar", "x"?: {"label": string}"#, #""series": [{"name": string, "points": [[x, y], ...]}]"#,
                       "bars treat every x as a category", "at most 8 series of 1000 points each",
                       #"timeline: {"events": [{"label": string, "start": t, "end"?: t, "lane"?: string}], "unit"?: string}"#,
                       #"an ISO-8601 time string like "2026-10-03T09:30:00Z" (UTC when it has no offset)"#,
                       "an event without `end` is an instant", "at most 1000 events"] {
            #expect(description.contains(phrase), "description lacks \"\(phrase)\"")
        }
        let schema = try #require(show["inputSchema"] as? [String: Any])
        #expect(schema["required"] as? [String] == ["template", "data"])
        let properties = try #require(schema["properties"] as? [String: Any])
        // The enum is the list of templates the agent may choose, in the enum's order (the description is built from
        // it, and `diff` and `code` are natter's own and never offered); these four are pinned by name.
        let templateEnum = (properties["template"] as? [String: Any])?["enum"] as? [String]
        #expect(templateEnum == CanvasTemplateName.agentSelectable.map(\.rawValue))
        for name in ["markdown", "graph", "chart", "timeline"] {
            #expect(templateEnum?.contains(name) == true, "\(name)")
        }
        #expect((properties["title"] as? [String: Any])?["maxLength"] as? Int == 80)
        #expect((properties["panel"] as? [String: Any])?["pattern"] as? String == "^[A-Za-z0-9_-][A-Za-z0-9_.-]{0,63}$")
    }
}

/// The socket server holds a `show` to the same rules as the helper, so a
/// token holder that skips `natter-display-mcp` gains nothing, and mints a
/// panel when the call names none.
struct DisplaySocketShowTests {
    private func shortTempDirectory() throws -> String {
        let suffix = (0..<6).map { _ in "0123456789abcdef".randomElement()! }
        let directory = "/private/tmp/nd-\(String(suffix))"
        try FileManager.default.createDirectory(
            atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return directory
    }

    static let markdown = JSONValue.object(["markdown": .string("# Notes")])

    /// Runs a blocking socket call on a GCD thread. Called from the test's
    /// own task it would hold a cooperative thread, and with enough tests in
    /// parallel the server's handler `Task` would wait behind them until the
    /// client timed out.
    private func offPool<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: body()) }
        }
    }

    static let refused: [(DisplayCommand, PanelID?)] = [
        (.show(template: .markdown, data: markdown), PanelID(rawValue: "changes")),
        (.show(template: .markdown, data: markdown), PanelID(rawValue: "a/b")),
        (.show(template: .markdown, data: markdown, title: String(repeating: "t", count: 81)), nil),
        (.show(template: .markdown, data: .object(["markdown": .string(String(
            repeating: "x", count: DisplayLimits.maxShowDataBytes))])), nil),
        (.showElided(template: .markdown), PanelID(rawValue: "notes")),
    ]

    @Test("a show the helper would refuse, or an elided show, is refused by the socket server before the handler",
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

    @Test("a show naming no panel reaches the handler with a freshly minted canvas panel; a named one keeps its name")
    func panelIsResolved() async throws {
        let directory = try shortTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let token = DisplayToken()
        let server = try DisplaySocketServer.bind(path: directory + "/d.sock", token: token) { _, panel in
            .success(panel ?? PanelID(rawValue: "none"))
        }
        defer { server.stop() }
        let client = DisplaySocketClient(socketPath: directory + "/d.sock", token: token.rawValue)

        guard case .ok(let minted) = await offPool({ client.send(.show(template: .markdown, data: Self.markdown)) }) else {
            Issue.record("expected a panel")
            return
        }
        #expect(minted.isCanvasPanel && minted.rawValue.hasPrefix("panel-"))
        let named = await offPool {
            client.send(.show(template: .markdown, data: Self.markdown), panel: PanelID(rawValue: "notes"))
        }
        #expect(named == .ok(PanelID(rawValue: "notes")))
        let diff = await offPool { client.send(.showDiff(path: nil)) }
        #expect(diff == .ok(PanelID(rawValue: "none")), "showDiff names no panel")
    }

    /// The largest `show` the helper accepts fits the socket's line, with the
    /// token, template, panel and title beside it.
    @Test("the largest show the rules allow, with an 80-character title and a 64-character panel, crosses the socket")
    func largestShowFits() async throws {
        let directory = try shortTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let token = DisplayToken()
        let server = try DisplaySocketServer.bind(path: directory + "/d.sock", token: token) { _, panel in
            .success(panel ?? PanelID(rawValue: "none"))
        }
        defer { server.stop() }
        let filler = DisplayLimits.maxShowDataBytes - #"{"markdown":""}"#.utf8.count
        let data = JSONValue.object(["markdown": .string(String(repeating: "x", count: filler))])
        #expect(try data.encodedByteCount() == DisplayLimits.maxShowDataBytes)
        let panel = PanelID(rawValue: String(repeating: "p", count: 64))
        let command = DisplayCommand.show(template: .markdown, data: data, title: String(repeating: "t", count: 80))
        let client = DisplaySocketClient(socketPath: directory + "/d.sock", token: token.rawValue)
        #expect(await offPool { client.send(command, panel: panel) } == .ok(panel))
    }
}

/// `DisplayLineCodec.maxLineBytes` rose from 64 KiB to 256 KiB for `show`
/// (ADR 0019 item 8).
struct DisplayLineCapTests {
    /// Writes `count` bytes and a newline from another thread (a pipe holds
    /// far less than this) and reads one line back.
    private func roundTrip(_ count: Int) -> Data? {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return nil }
        let (readFD, writeFD) = (fds[0], fds[1])
        defer { close(readFD) }
        let writer = Thread {
            DisplayLineCodec.writeLine(Data(repeating: 0x41, count: count), to: writeFD)
            close(writeFD)
        }
        writer.start()
        return DisplayLineCodec.readLine(fd: readFD)
    }

    @Test("the cap is 256 KiB")
    func capIs256KiB() {
        #expect(DisplayLineCodec.maxLineBytes == 256 * 1024)
    }

    @Test("a 200 KiB line passes whole")
    func twoHundredKiBPasses() {
        #expect(roundTrip(200 * 1024)?.count == 200 * 1024)
    }

    @Test("a line over 256 KiB is refused")
    func overCapIsRefused() {
        #expect(roundTrip(256 * 1024 + 1) == nil)
    }
}

// MARK: - the d3 templates (natter#215, 2026-10-03)

/// A `show` for a d3 template is held to the template's shape before the
/// socket: a page that refused its data later could only say "couldn't be
/// rendered", and the agent would never learn why.
extension DisplayShowToolTests {
    private func reaching(_ reached: LockedBox<Bool>) -> DisplayMCPServer {
        DisplayMCPServer(sender: { _ in .error("unused") }, shower: { _, _ in
            reached.set(true)
            return .ok(PanelID(rawValue: "panel-0123abcd"))
        })
    }

    @Test("data of the wrong shape is an isError that names the rule and restates the shape, and nothing reaches the socket",
          .tags(.security), arguments: ShowSamples.malformed)
    func malformedShapeIsRefusedBeforeTheSocket(_ sample: ShowCase) async throws {
        let reached = LockedBox(false)
        let result = try await result(reaching(reached).handle(line: call(
            ["template": sample.template.rawValue, "data": sample.arguments()])))
        #expect(result["isError"] as? Bool == true)
        let message = text(result) ?? ""
        #expect(message.hasPrefix(sample.message + ";"), "\(message)")
        #expect(message.hasSuffix("for \(sample.template.rawValue): \(sample.template.dataDescription)"))
        #expect(!reached.get())
    }

    @Test("a payload over the 240 KiB cap is an isError naming the limit for every template, and nothing reaches the socket",
          .tags(.security), arguments: ShowSamples.oversized)
    func oversizedIsRefusedBeforeTheSocket(_ sample: ShowCase) async throws {
        let reached = LockedBox(false)
        let result = try await result(reaching(reached).handle(line: call(
            ["template": sample.template.rawValue, "data": sample.arguments()])))
        #expect(result["isError"] as? Bool == true)
        #expect(text(result)?.contains(sample.message) == true, "\(text(result) ?? "nil")")
        #expect(!reached.get())
    }

    @Test("data of the right shape reaches the socket, with its template and data unchanged", arguments: ShowSamples.valid)
    func validShapeReachesTheSocket(_ sample: ShowCase) async throws {
        let received = LockedBox<DisplayCommand?>(nil)
        let server = DisplayMCPServer(sender: { _ in .error("unused") }, shower: { command, _ in
            received.set(command)
            return .ok(PanelID(rawValue: "panel-0123abcd"))
        })
        let result = try await result(server.handle(line: call(
            ["template": sample.template.rawValue, "data": sample.arguments()])))
        #expect(result["isError"] == nil, "\(text(result) ?? "")")
        #expect(received.get() == .show(template: sample.template, data: try sample.value(), title: nil))
    }

    @Test("every template has a malformed case, an oversized case and a valid case in the tables above")
    func everyTemplateIsCovered() {
        for template in CanvasTemplateName.agentSelectable where template != .markdown {
            #expect(ShowSamples.malformed.contains { $0.template == template }, "malformed: \(template)")
            #expect(ShowSamples.oversized.contains { $0.template == template }, "oversized: \(template)")
            #expect(ShowSamples.valid.contains { $0.template == template }, "valid: \(template)")
        }
    }
}

/// The socket server holds the d3 templates to the same shapes, so a token
/// holder that skips `natter-display-mcp` gains nothing.
extension DisplaySocketShowTests {
    @Test("malformed or oversized d3 data is refused by the socket server before the handler runs",
          .tags(.security), arguments: ShowSamples.malformed + ShowSamples.oversized)
    func d3DataRefusedBeforeTheHandler(_ sample: ShowCase) async throws {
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
        let command = DisplayCommand.show(template: sample.template, data: try sample.value())
        let response = await offPool { client.send(command, panel: nil) }
        guard case .error(let message) = response else {
            Issue.record("expected a refusal, got \(response)")
            return
        }
        #expect(message.contains(sample.message), "\(message)")
        try await Task.sleep(for: .milliseconds(100))
        #expect(!handlerCalled.get())
    }

    @Test("valid d3 data reaches the handler", arguments: ShowSamples.valid)
    func d3DataReachesTheHandler(_ sample: ShowCase) async throws {
        let directory = try shortTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let token = DisplayToken()
        let server = try DisplaySocketServer.bind(path: directory + "/d.sock", token: token) { _, panel in
            .success(panel ?? PanelID(rawValue: "none"))
        }
        defer { server.stop() }
        let client = DisplaySocketClient(socketPath: directory + "/d.sock", token: token.rawValue)
        let command = DisplayCommand.show(template: sample.template, data: try sample.value())
        guard case .ok(let panel) = await offPool({ client.send(command, panel: nil) }) else {
            Issue.record("expected a panel")
            return
        }
        #expect(panel.isCanvasPanel)
    }
}
