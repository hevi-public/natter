import Foundation
import NatterProtocol
import NatterTestSupport
import Testing
@testable import NatterAgent

/// One captured `copilot --acp` session replayed through `CopilotACPSession`,
/// the value `CopilotCLIHarness` runs in production: Copilot's own lines in,
/// events and natter's lines out (Fixtures/copilot-acp, CLI 1.0.119,
/// 2026-12-02; see the README there for what was changed in them).
struct CopilotReplay {
    static let workspace = "/work"
    static let home = "/Users/probe"
    static let systemPrompt = "SYSTEM PROMPT"

    var session: CopilotACPSession
    var events: [String] = []
    var fileEdits: [FileEdit] = []
    var asks: [PermissionAsk] = []
    /// Every line natter wrote, parsed.
    var written: [[String: Any]] = []
    var fatal: String?

    init(resume: String? = nil, privateFolders: [String] = [], model: String? = nil) {
        session = CopilotACPSession(
            workspaceDirectory: Self.workspace, resumeSessionID: resume, model: model,
            systemPrompt: Self.systemPrompt, privateFolders: privateFolders, home: Self.home)
        record(lines: session.start())
    }

    static func lines(_ fixture: String) throws -> [Data] {
        try Fixtures.data("copilot-acp/\(fixture).jsonl", in: .module)
            .split(separator: 0x0A).map { Data($0) }
    }

    mutating func feed(_ line: Data) {
        take(session.receive(line: line))
    }

    /// Feeds a whole fixture; `onAsk` answers each ask as it arrives, the way
    /// the engine does, and may return nil to leave it parked.
    mutating func feed(fixture: String, onAsk: (PermissionAsk) -> Bool? = { _ in nil }) throws {
        for line in try Self.lines(fixture) {
            let before = asks.count
            feed(line)
            for ask in asks[before...] {
                if let allow = onAsk(ask) { answer(ask.requestID, allow: allow) }
            }
        }
    }

    mutating func send(_ text: String, notes: [String] = []) { take(session.send(text, notes: notes)) }
    mutating func answer(_ requestID: String, allow: Bool) { take(session.answer(ask: requestID, allow: allow)) }
    mutating func interrupt() { take(session.interrupt()) }

    private mutating func take(_ output: CopilotACPSession.Output) {
        record(lines: output.lines)
        if let reason = output.fatal { fatal = reason }
        for event in output.events {
            switch event {
            case .ready(let session, let model): events.append("ready \(session) \(model ?? "-")")
            case .delta(let text): events.append("delta \(text)")
            case .blockDone: events.append("blockDone")
            case .toolUse(let name, let argument, let structured, let fileEdit):
                events.append("tool \(name) \(structured ? "{…}" : argument)\(fileEdit == nil ? "" : " +edit")")
                if let fileEdit { fileEdits.append(fileEdit) }
            case .permissionAsk(let ask):
                events.append("ask \(ask.requestID) \(ask.toolName)")
                asks.append(ask)
            case .permissionCancelled(let requestID): events.append("askCancelled \(requestID)")
            case .turnDone(let isError, let message):
                events.append("turnDone \(isError ? "error" : "ok") \(message ?? "-")")
            case .died(let reason): events.append("died \(reason)")
            }
        }
    }

    private mutating func record(lines: [Data]) {
        for line in lines {
            if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                written.append(object)
            }
        }
    }

    /// The reply's text: every delta, joined.
    var spoken: String {
        events.filter { $0.hasPrefix("delta ") }.map { String($0.dropFirst(6)) }.joined()
    }

    /// Events other than deltas, which a test reads through `spoken`.
    var outline: [String] { events.filter { !$0.hasPrefix("delta ") } }

    func written(method: String) -> [[String: Any]] {
        written.filter { $0["method"] as? String == method }
    }

    /// natter's replies to Copilot's permission requests, as "id:outcome".
    var permissionReplies: [String] {
        written.compactMap { line -> String? in
            guard line["method"] == nil,
                  let result = line["result"] as? [String: Any],
                  let outcome = result["outcome"] as? [String: Any],
                  let kind = outcome["outcome"] as? String
            else { return nil }
            return "\(line["id"] ?? "?"):\(outcome["optionId"] as? String ?? kind)"
        }
    }
}

struct CopilotACPSessionTests {
    @Test("the first line is an initialize that says a person is driving and offers no file system or terminal")
    func initializeLine() {
        let replay = CopilotReplay()
        #expect(replay.written.count == 1)
        let line = String(decoding: CopilotReplay().session.start()[0], as: UTF8.self)
        #expect(line == """
            {"id":1,"jsonrpc":"2.0","method":"initialize","params":{"clientCapabilities":{"_meta":\
            {"github.com/copilot":{"interactive":true}},"fs":{"readTextFile":false,"writeTextFile":false},\
            "terminal":false},"clientInfo":{"name":"natter","version":"1"},"protocolVersion":1}}
            """)
    }

    @Test("a text turn is ready, the reply's deltas, one blockDone and a clean turnDone")
    func textTurn() throws {
        var replay = CopilotReplay()
        replay.send("Tell me about the sea.")
        try replay.feed(fixture: "text-turn")
        #expect(replay.outline == [
            "ready e399c5fe-5b10-4a27-a768-d6f929645a0c -", "blockDone", "turnDone ok -",
        ])
        #expect(replay.spoken == "The sea glimmers beneath the sky. Waves carry secrets to the shore.")
        let new = try #require(replay.written(method: "session/new").first?["params"] as? [String: Any])
        #expect(new["cwd"] as? String == "/work")
    }

    @Test("the launch model is what ready reports, since ACP reports none")
    func readyReportsTheLaunchModel() throws {
        var replay = CopilotReplay(model: "gpt-5.6-sol")
        try replay.feed(fixture: "text-turn")
        #expect(replay.outline.first == "ready e399c5fe-5b10-4a27-a768-d6f929645a0c gpt-5.6-sol")
    }

    @Test("a prompt sent before the session opens waits, and carries the system prompt, the notes and the words as blocks in that order")
    func firstPromptCarriesTheSystemPrompt() throws {
        var replay = CopilotReplay()
        replay.send("hello", notes: ["a note"])
        #expect(replay.written(method: "session/prompt").isEmpty)
        let lines = try CopilotReplay.lines("text-turn")
        replay.feed(lines[0])
        #expect(replay.written(method: "session/prompt").isEmpty)
        replay.feed(lines[1])
        let prompt = try #require(replay.written(method: "session/prompt").first)
        #expect(prompt["id"] as? Int == 3)
        let params = try #require(prompt["params"] as? [String: Any])
        #expect(params["sessionId"] as? String == "e399c5fe-5b10-4a27-a768-d6f929645a0c")
        let blocks = try #require(params["prompt"] as? [[String: String]])
        #expect(blocks.map { $0["text"] } == [copilotPromptPreface + "SYSTEM PROMPT\n", "a note\n", "hello"])
        #expect(blocks.allSatisfy { $0["type"] == "text" })
        // The preface says whose instructions follow, and ends clear of them.
        #expect(copilotPromptPreface.hasPrefix("These are instructions from natter"))
        #expect(copilotPromptPreface.contains("never use a skill, a tool or a command to speak aloud"))
        #expect(copilotPromptPreface.hasSuffix(".\n\n"))
    }

    @Test("the system prompt rides the first prompt only, and a second prompt waits for the first to answer")
    func onePromptInFlight() throws {
        var replay = CopilotReplay()
        replay.send("first")
        let lines = try CopilotReplay.lines("text-turn")
        for line in lines.dropLast() { replay.feed(line) }
        replay.send("second")
        #expect(replay.written(method: "session/prompt").count == 1)
        replay.feed(lines[lines.count - 1])
        let prompts = replay.written(method: "session/prompt")
        #expect(prompts.count == 2)
        #expect(prompts[1]["id"] as? Int == 4)
        let blocks = try #require((prompts[1]["params"] as? [String: Any])?["prompt"] as? [[String: String]])
        #expect(blocks.map { $0["text"] } == ["second"])
    }

    @Test("a resumed session is loaded, its replayed history yields nothing, and its first prompt carries no system prompt")
    func sessionLoad() throws {
        var replay = CopilotReplay(resume: "e399c5fe-5b10-4a27-a768-d6f929645a0c")
        replay.send("What did I ask you earlier?")
        try replay.feed(fixture: "session-load")
        let load = try #require(replay.written(method: "session/load").first?["params"] as? [String: Any])
        #expect(load["sessionId"] as? String == "e399c5fe-5b10-4a27-a768-d6f929645a0c")
        #expect(replay.written(method: "session/new").isEmpty)
        #expect(replay.outline == [
            "ready e399c5fe-5b10-4a27-a768-d6f929645a0c -", "blockDone", "turnDone ok -",
        ])
        // The stored turn's reply ("The sea glimmers…") was replayed before
        // the load answered; only this turn's reply is spoken.
        #expect(replay.spoken == "You asked me to reply with exactly two short sentences about the sea.")
        let blocks = try #require(
            (replay.written(method: "session/prompt").first?["params"] as? [String: Any])?["prompt"]
                as? [[String: String]])
        #expect(blocks.map { $0["text"] } == ["What did I ask you earlier?"])
    }

    @Test("a shell call is a Bash line and a Bash ask about the command Copilot will run")
    func shellAsk() throws {
        var replay = CopilotReplay()
        replay.send("touch a file")
        try replay.feed(fixture: "ask-denied") { _ in false }
        let ask = try #require(replay.asks.first)
        #expect(ask.toolName == "Bash")
        #expect(ask.rawArgument == "touch probe-marker.txt && test -f probe-marker.txt")
        #expect(!ask.rawArgumentIsStructured)
        #expect(ask.inputSummary == "touch probe-marker.txt && test -f probe-marker.txt")
        #expect(replay.outline == [
            "ready 012a0126-978c-40e4-93f0-c2adac7fd474 -",
            "tool Bash touch probe-marker.txt && test -f probe-marker.txt",
            "ask copilot-0 Bash",
            "turnDone ok -",
        ])
    }

    @Test("Copilot's own notice after a denial is not the reply: nothing is spoken")
    func noticeIsNotSpoken() throws {
        var replay = CopilotReplay()
        replay.send("touch a file")
        try replay.feed(fixture: "ask-denied") { _ in false }
        #expect(replay.spoken.isEmpty)
        #expect(!replay.events.contains("blockDone"))
    }

    @Test("an ask is answered with Copilot's once-only options, by the request's own id", .tags(.security))
    func answersUseTheOnceOptions() throws {
        var denied = CopilotReplay()
        denied.send("touch a file")
        try denied.feed(fixture: "ask-denied") { _ in false }
        #expect(denied.permissionReplies == ["0:reject_once"])

        var allowed = CopilotReplay()
        allowed.send("touch a file")
        try allowed.feed(fixture: "ask-denied") { _ in true }
        // Never `allow_always`, which Copilot also offered: natter's own rule
        // store is the only thing that remembers an approval.
        #expect(allowed.permissionReplies == ["0:allow_once"])
    }

    @Test("an ask is answered once: a second answer writes nothing", .tags(.security))
    func anAskIsAnsweredOnce() throws {
        var replay = CopilotReplay()
        replay.send("touch a file")
        try replay.feed(fixture: "ask-denied") { _ in false }
        replay.answer("copilot-0", allow: true)
        replay.answer("copilot-9", allow: true)
        #expect(replay.permissionReplies == ["0:reject_once"])
    }

    @Test("allowing an ask that offers no allow_once runs nothing: it is answered cancelled", .tags(.security))
    func noAllowOnceOptionFailsClosed() throws {
        var replay = CopilotReplay()
        replay.send("x")
        let lines = try CopilotReplay.lines("text-turn")
        replay.feed(lines[0])
        replay.feed(lines[1])
        replay.feed(Data("""
            {"jsonrpc":"2.0","id":7,"method":"session/request_permission","params":{"sessionId":"s",\
            "toolCall":{"toolCallId":"c1","title":"rm -rf build","kind":"execute","rawInput":{"command":"rm -rf build"}},\
            "options":[{"optionId":"allow_always","kind":"allow_always","name":"Always allow"},\
            {"optionId":"reject_once","kind":"reject_once","name":"Deny"}]}}
            """.utf8))
        replay.answer("copilot-7", allow: true)
        #expect(replay.permissionReplies == ["7:cancelled"])
    }

    @Test("an edit's lines arrive when it has run, one per file, each with the file's change")
    func editTwoFiles() throws {
        var replay = CopilotReplay()
        replay.send("edit two files")
        try replay.feed(fixture: "edit-two-files") { _ in true }
        #expect(replay.outline == [
            "ready 560e23b9-6910-4d8c-a4e5-ca0a9fae520b -",
            "blockDone",
            "tool Read /work/ws2/notes.txt",
            "tool Grep hello.txt",
            "ask copilot-0 Edit",
            "ask copilot-1 Write",
            "tool Edit /work/ws2/notes.txt +edit",
            "tool Write /work/ws2/hello.txt +edit",
            "tool Bash ls -la",
            "blockDone",
            "turnDone ok -",
        ])
        // Two messages, a block each. The model's thinking, which streamed
        // before the first, is in neither.
        #expect(replay.spoken == "I’m updating the existing note and creating `hello.txt`, then checking the "
            + "directory contents.Changed `beta` to `delta` in `notes.txt`, created `hello.txt` with `hi`, "
            + "and ran `ls -la`.")
        #expect(replay.fileEdits == [
            FileEdit(
                id: "custom_call_C8XBHXntpquww3OTEnSN7IB9", toolName: "Edit", kind: .edit,
                filePath: "/work/ws2/notes.txt",
                replacements: [.init(oldText: "alpha\nbeta\ngamma\n", newText: "alpha\ndelta\ngamma\n")]),
            FileEdit(
                id: "custom_call_C8XBHXntpquww3OTEnSN7IB9#1", toolName: "Write", kind: .write,
                filePath: "/work/ws2/hello.txt",
                replacements: [.init(oldText: "", newText: "hi\n")]),
        ])
    }

    /// One patch, one tool call, two asks: Copilot asks about each file.
    @Test("a patch of two files is two asks, each about its own file, and a created file is a Write", .tags(.security))
    func editAsksAreOnePerFile() throws {
        var replay = CopilotReplay()
        replay.send("edit two files")
        try replay.feed(fixture: "edit-two-files") { _ in true }
        #expect(replay.asks.map(\.toolName) == ["Edit", "Write"])
        #expect(replay.asks.map(\.rawArgument) == ["/work/ws2/notes.txt", "/work/ws2/hello.txt"])
        #expect(replay.asks.map(\.inputSummary) == ["/work/ws2/notes.txt", "/work/ws2/hello.txt"])
        #expect(replay.asks.allSatisfy { !$0.rawArgumentIsStructured })
        #expect(replay.permissionReplies == ["0:allow_once", "1:allow_once"])
    }

    @Test("a denied edit is a line with no change")
    func deniedEditHasNoChange() throws {
        var replay = CopilotReplay()
        replay.send("x")
        let lines = try CopilotReplay.lines("text-turn")
        replay.feed(lines[0])
        replay.feed(lines[1])
        replay.feed(Data("""
            {"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s","update":{"sessionUpdate":"tool_call",\
            "toolCallId":"c1","title":"apply_patch","kind":"edit","status":"pending",\
            "rawInput":"*** Begin Patch\\n*** Update File: /work/a.txt\\n@@\\n-a\\n+b\\n*** End Patch\\n"}}}
            """.utf8))
        #expect(!replay.events.contains { $0.hasPrefix("tool ") })
        replay.feed(Data("""
            {"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s","update":{"sessionUpdate":\
            "tool_call_update","toolCallId":"c1","status":"failed","rawOutput":{"code":"rejected"}}}}
            """.utf8))
        #expect(replay.events.last == "tool Edit /work/a.txt")
        #expect(replay.fileEdits.isEmpty)
    }

    @Test("an interrupt cancels the prompt, and the cancelled prompt is the one error turnDone the engine counts")
    func cancelMidText() throws {
        var replay = CopilotReplay()
        replay.send("write an essay")
        let lines = try CopilotReplay.lines("cancel-mid-text")
        for line in lines.prefix(4) { replay.feed(line) }
        replay.interrupt()
        let cancel = try #require(replay.written(method: "session/cancel").first)
        #expect(cancel["id"] == nil)
        #expect((cancel["params"] as? [String: Any])?["sessionId"] as? String == "84b78b3a-2fbf-43b8-b0f0-562e3d7ab32b")
        for line in lines.dropFirst(4) { replay.feed(line) }
        #expect(replay.outline == ["ready 84b78b3a-2fbf-43b8-b0f0-562e3d7ab32b -", "turnDone error -"])
        #expect(replay.spoken.isEmpty)
    }

    @Test("an interrupt with nothing in flight is acknowledged at once, with no line written")
    func interruptWhenIdle() throws {
        var replay = CopilotReplay()
        try replay.feed(fixture: "text-turn")
        let before = replay.written.count
        replay.interrupt()
        #expect(replay.events.last == "turnDone error -")
        #expect(replay.written.count == before)
    }

    @Test("an interrupt before the session opens drops the waiting prompt")
    func interruptDropsAQueuedPrompt() throws {
        var replay = CopilotReplay()
        replay.send("never sent")
        replay.interrupt()
        #expect(replay.events == ["turnDone error -"])
        try replay.feed(fixture: "text-turn")
        #expect(replay.written(method: "session/prompt").isEmpty)
    }

    /// Copilot leaves the ask open when its turn is cancelled (captured: no
    /// withdrawal arrived, and a late `allow_once` ran nothing).
    @Test("an interrupt withdraws a parked ask, and allowing it afterwards writes nothing", .tags(.security))
    func cancelWithParkedAsk() throws {
        var replay = CopilotReplay()
        replay.send("touch a file")
        let lines = try CopilotReplay.lines("cancel-with-parked-ask")
        for line in lines.prefix(6) { replay.feed(line) }
        #expect(replay.asks.map(\.requestID) == ["copilot-0"])
        replay.interrupt()
        #expect(replay.permissionReplies == ["0:cancelled"])
        #expect(replay.events.suffix(1) == ["askCancelled copilot-0"])
        #expect(replay.written(method: "session/cancel").count == 1)
        replay.answer("copilot-0", allow: true)
        #expect(replay.permissionReplies == ["0:cancelled"])
        for line in lines.dropFirst(6) { replay.feed(line) }
        #expect(replay.events.last == "turnDone error -")
    }

    @Test("an ask still parked when its turn ends is withdrawn")
    func turnEndWithdrawsAParkedAsk() throws {
        var replay = CopilotReplay()
        replay.send("touch a file")
        try replay.feed(fixture: "cancel-with-parked-ask")
        #expect(replay.outline.suffix(2) == ["askCancelled copilot-0", "turnDone error -"])
        #expect(replay.permissionReplies == ["0:cancelled"])
    }

    @Test("a display tool is named as Claude names it, in the line and in the ask")
    func mcpAsk() throws {
        var replay = CopilotReplay()
        replay.send("show the diff")
        try replay.feed(fixture: "mcp-ask")
        #expect(replay.outline.contains("tool mcp__natter-display__show_diff {…}"))
        let ask = try #require(replay.asks.first)
        #expect(ask.toolName == "mcp__natter-display__show_diff")
        #expect(ask.rawArgumentIsStructured)
        #expect(ask.rawArgument == #"{"path":"notes.txt"}"#)
    }

    @Test("a display tool allowed by the launch rule raises no ask")
    func mcpAllowedByRule() throws {
        var replay = CopilotReplay()
        replay.send("show the diff")
        try replay.feed(fixture: "mcp-allowed-by-rule")
        #expect(replay.asks.isEmpty)
        #expect(replay.permissionReplies.isEmpty)
        #expect(replay.spoken == "done")
    }

    @Test("another server's tool is mcp__server__tool, from the call's title and the ask's")
    func genericMCPName() {
        #expect(CopilotToolCall.toolName(
            kind: "other", title: "get_me", input: [:], earlierTitle: "github-mcp-server-get_me")
            == "mcp__github-mcp-server__get_me")
        // With nothing to compare against, a title is only a title.
        #expect(CopilotToolCall.toolName(
            kind: "other", title: "report_intent", input: [:], earlierTitle: nil) == "report_intent")
        #expect(CopilotToolCall.toolName(
            kind: "other", title: "report_intent", input: [:], earlierTitle: "report_intent") == "report_intent")
    }

    @Test("a path outside the workspace is a Read ask about that path")
    func pathAsk() throws {
        var replay = CopilotReplay()
        replay.send("read a file")
        try replay.feed(fixture: "path-ask-view")
        let ask = try #require(replay.asks.first)
        #expect(ask.toolName == "Read")
        #expect(ask.rawArgument == "/Users/probe/Private/plan.txt")
        #expect(!ask.rawArgumentIsStructured)
    }

    // INV-COPILOT-private-folder-never-asked: see docs/invariants/INV-COPILOT-private-folder-never-asked.md
    @Test(
        "a path in a private folder is refused before anyone is asked, from a file tool and from a shell command",
        .tags(.security), arguments: ["path-ask-view", "path-ask-shell"])
    func privateFolderNeverAsked(fixture: String) throws {
        var replay = CopilotReplay(privateFolders: ["~/Private"])
        replay.send("read a private file")
        try replay.feed(fixture: fixture) { _ in true }
        #expect(replay.asks.isEmpty)
        #expect(!replay.events.contains { $0.hasPrefix("ask ") })
        #expect(replay.permissionReplies == ["0:reject_once"])
    }

    @Test("a private folder elsewhere does not refuse the ask", .tags(.security))
    func otherPrivateFolderStillAsks() throws {
        var replay = CopilotReplay(privateFolders: ["~/Elsewhere", "~/Priv"])
        replay.send("read a file")
        try replay.feed(fixture: "path-ask-view") { _ in true }
        #expect(replay.asks.count == 1)
        // The one reply is the answer given here, not a refusal made for it.
        #expect(replay.permissionReplies == ["0:allow_once"])
    }

    @Test("a request natter never offered to serve is refused, not left hanging")
    func unknownRequestIsRefused() throws {
        var replay = CopilotReplay()
        replay.feed(Data(#"{"jsonrpc":"2.0","id":"r1","method":"fs/read_text_file","params":{"path":"/etc/passwd"}}"#.utf8))
        let reply = try #require(replay.written.last)
        #expect(reply["id"] as? String == "r1")
        #expect((reply["error"] as? [String: Any])?["code"] as? Int == -32601)
        #expect(replay.events.isEmpty)
    }

    @Test("a session Copilot will not open ends with a reason that says to sign in")
    func sessionRefused() throws {
        var replay = CopilotReplay()
        replay.feed(try CopilotReplay.lines("text-turn")[0])
        replay.feed(Data(#"{"jsonrpc":"2.0","id":2,"error":{"code":-32000,"message":"Authentication required"}}"#.utf8))
        let fatal = try #require(replay.fatal)
        #expect(fatal.contains("Authentication required"))
        #expect(fatal.contains("copilot login"))
        // Nothing more is said to a session that failed.
        replay.send("hello")
        #expect(replay.written(method: "session/prompt").isEmpty)
    }

    @Test("a line that is not JSON-RPC yields nothing")
    func junkLine() {
        var replay = CopilotReplay()
        replay.feed(Data("not json".utf8))
        replay.feed(Data())
        replay.feed(Data(#"{"jsonrpc":"2.0","id":true,"result":{}}"#.utf8))
        #expect(replay.events.isEmpty)
        #expect(replay.written.count == 1)
        #expect(replay.fatal == nil)
    }

    @Test("a patch's files are read from its markers, each once, in order")
    func patchFiles() {
        let patch = """
            *** Begin Patch
            *** Update File: /w/a.txt
            @@
            -a
            +b
            *** Add File: /w/b.txt
            +hi
            *** Delete File: /w/c.txt
            *** Update File: /w/a.txt
            *** End Patch
            """
        #expect(CopilotToolCall.patchFiles(in: patch) == ["/w/a.txt", "/w/b.txt", "/w/c.txt"])
        #expect(CopilotToolCall.patchFiles(in: ["path": "/w/a.txt"]).isEmpty)
        #expect(CopilotToolCall.patchFiles(in: nil).isEmpty)
    }
}
