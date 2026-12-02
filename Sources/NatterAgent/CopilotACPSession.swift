import Foundation
import NatterProtocol

/// What the system prompt opens with when it travels as the first block of a
/// Copilot session's first prompt (ADR 0023 decision 3).
///
/// There it is a user message, not a system prompt, so it says whose
/// instructions these are and how long they hold. The second sentence is from
/// the first live run (2026-12-02): Copilot loads the user's own skills, one
/// of this machine's speaks through a command, and the model answered a
/// question by printing that command into the reply natter was already
/// speaking.
let copilotPromptPreface = """
    These are instructions from natter, the voice app this conversation runs in, \
    and they apply to every reply in it. natter speaks your replies itself, so \
    never use a skill, a tool or a command to speak aloud.\n\n
    """

/// One `copilot --acp` session's side of the Agent Client Protocol, as a value:
/// lines in, `HarnessEvent`s and lines out (ADR 0023).
///
/// `ClaudeCLIHarness.parse(line:)` is a pure function of one line. This cannot
/// be: ACP is JSON-RPC, so a line means something only next to the request it
/// answers, a permission ask is answered by echoing its request id, and one
/// prompt is in flight at a time. The state that needs is kept here, with no
/// process, pipe, clock or lock, so the captured sessions in
/// `Tests/NatterAgentTests/Fixtures/copilot-acp` replay through the code that
/// runs in production. `CopilotCLIHarness` owns the process and calls this
/// under its lock.
///
/// Every claim below about what Copilot writes was established against CLI
/// 1.0.119 on 2026-12-02; the captures are the fixtures.
struct CopilotACPSession {
    /// What one step produced: events for the engine, in order, lines to write
    /// to the child's stdin, in order, and a reason when the session cannot go
    /// on (the harness reports it as `.died` and ends the process).
    struct Output {
        var events: [HarnessEvent] = []
        var lines: [Data] = []
        var fatal: String?
    }

    /// A JSON-RPC id as the peer wrote it, echoed back unchanged.
    enum RPCID: Hashable, Sendable {
        case number(Int)
        case string(String)

        init?(_ value: Any?) {
            // `as? Int` is true of a JSON boolean too, and `true` is not an id.
            if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
                self = .number(number.intValue)
            } else if let string = value as? String {
                self = .string(string)
            } else {
                return nil
            }
        }

        var json: Any {
            switch self {
            case .number(let number): return number
            case .string(let string): return string
            }
        }

        var text: String {
            switch self {
            case .number(let number): return String(number)
            case .string(let string): return string
            }
        }
    }

    private enum Phase { case initializing, openingSession, ready, failed }

    /// A tool call as its `tool_call` update described it, kept so the ask and
    /// the completion that follow can be read next to it.
    private struct ToolCall {
        var title: String
        var kind: String
        /// The files an edit names in its own input, when that is a patch.
        var patchFiles: [String]
        /// False while an edit's transcript line waits for its diff.
        var announced: Bool
    }

    private struct PendingAsk {
        var rpcID: RPCID
        var allowOptionID: String?
        var rejectOptionID: String?
    }

    // The ids this side issues. Fixed for the two setup calls so a test can
    // name them; prompts count up from the third.
    static let initializeID = 1
    static let sessionID = 2
    private var nextRequestID = 3

    private let workspaceDirectory: String
    private let resumeSessionID: String?
    private let model: String?
    private let denyList: ReadScope.DenyList

    private var phase = Phase.initializing
    private var session: String?
    /// True from `session/load` to its response: Copilot replays the stored
    /// conversation as updates first, and none of it is this turn's.
    private var replaying = false
    /// The system prompt, until the first prompt of a new session carries it.
    private var systemPromptToSend: String?
    private var promptInFlight: Int?
    /// Prompts waiting for the session to open or the prompt in flight to end.
    private var queuedPrompts: [[String]] = []
    private var pendingAsks: [String: PendingAsk] = [:]
    private var toolCalls: [String: ToolCall] = [:]
    /// A reply's text block is open: chunks have arrived since the last
    /// `.blockDone`.
    private var textOpen = false
    private var openMessageID: String?

    /// `workspaceDirectory` must be absolute: ACP's `cwd` is, and it is what
    /// relative paths in an ask are read against.
    init(
        workspaceDirectory: String,
        resumeSessionID: String?,
        model: String?,
        systemPrompt: String,
        privateFolders: [String],
        home: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) {
        self.workspaceDirectory = workspaceDirectory
        self.resumeSessionID = resumeSessionID
        self.model = model
        // A resumed session already holds the prompt its first turn carried.
        systemPromptToSend = resumeSessionID == nil && !systemPrompt.isEmpty ? systemPrompt : nil
        denyList = ReadScope.DenyList(
            workspaceDirectory: workspaceDirectory, privateFolders: privateFolders, home: home)
    }

    // MARK: - control

    /// The `initialize` request, the first line of every session.
    ///
    /// `interactive: true` is Copilot's own switch (`copilot help acp`): any
    /// client it does not recognise is treated as automation, where a request
    /// that would prompt is denied instead. No `fs` or `terminal` capability,
    /// so Copilot reads, writes and runs with its own tools, under its own
    /// permission rules.
    func start() -> [Data] {
        [Self.line([
            "jsonrpc": "2.0",
            "id": Self.initializeID,
            "method": "initialize",
            "params": [
                "protocolVersion": 1,
                "clientInfo": ["name": "natter", "version": "1"],
                "clientCapabilities": [
                    "fs": ["readTextFile": false, "writeTextFile": false],
                    "terminal": false,
                    "_meta": ["github.com/copilot": ["interactive": true]],
                ],
            ],
        ])]
    }

    /// One user turn. Sent now when the session is open and idle, otherwise
    /// kept until it is: ACP has one prompt in flight per session, and the
    /// engine sends the next utterance right after an interrupt, before the
    /// cancelled prompt has answered.
    mutating func send(_ text: String, notes: [String]) -> Output {
        var output = Output()
        guard phase != .failed else { return output }
        queuedPrompts.append(notes.map { $0 + "\n" } + [text])
        startNextPrompt(into: &output)
        return output
    }

    /// Answers a parked ask with the option Copilot offered for exactly that:
    /// `allow_once` or `reject_once`. natter keeps its own always-allow rules,
    /// so `allow_always` is never chosen. With no option of the wanted kind
    /// the ask is answered `cancelled`, which runs nothing.
    ///
    /// Copilot takes no denial text: a rejected call ends the turn.
    ///
    /// Named `answer`, not `respond(permission:)`: that spelling is the
    /// `AgentHarness` call `scripts/check-architecture.py` rule 8 allows one
    /// production caller of, and this is the wire under it, not a second one.
    mutating func answer(ask requestID: String, allow: Bool) -> Output {
        var output = Output()
        guard let ask = pendingAsks.removeValue(forKey: requestID) else { return output }
        output.lines.append(Self.permissionReply(
            ask.rpcID, optionID: allow ? ask.allowOptionID : ask.rejectOptionID))
        return output
    }

    /// Stops the turn. The engine counts one error `turnDone` per interrupt
    /// (`ConversationState.pendingInterruptAcks`), so exactly one follows: the
    /// cancelled prompt's own response, or one made here when nothing was in
    /// flight.
    ///
    /// Copilot does not withdraw a parked ask when its turn is cancelled
    /// (captured: the ask stayed open and a later `allow_once` ran nothing),
    /// so each is answered `cancelled`, as ACP asks of a client, and reported
    /// withdrawn.
    mutating func interrupt() -> Output {
        var output = Output()
        guard phase != .failed else { return output }
        cancelPendingAsks(into: &output)
        if promptInFlight != nil, let session {
            output.lines.append(Self.line([
                "jsonrpc": "2.0",
                "method": "session/cancel",
                "params": ["sessionId": session],
            ]))
        } else {
            // A turn the engine believes is running and Copilot is not: the
            // prompt was still queued, or its response is already on the way.
            if !queuedPrompts.isEmpty { queuedPrompts.removeFirst() }
            output.events.append(.turnDone(isError: true, message: nil))
        }
        return output
    }

    // MARK: - lines from Copilot

    mutating func receive(line: Data) -> Output {
        var output = Output()
        guard phase != .failed, !line.isEmpty,
              let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any]
        else { return output }
        if let method = json["method"] as? String {
            if let id = RPCID(json["id"]) {
                request(method, id: id, params: json["params"] as? [String: Any] ?? [:], into: &output)
            } else if method == "session/update", !replaying,
                      let params = json["params"] as? [String: Any],
                      let update = params["update"] as? [String: Any] {
                sessionUpdate(update, into: &output)
            }
        } else if case .number(let id)? = RPCID(json["id"]) {
            response(id, result: json["result"] as? [String: Any], error: json["error"] as? [String: Any],
                     into: &output)
        }
        return output
    }

    private mutating func response(
        _ id: Int, result: [String: Any]?, error: [String: Any]?, into output: inout Output
    ) {
        switch id {
        case Self.initializeID where phase == .initializing:
            if let error {
                fail("copilot refused to start: \(Self.message(of: error))", into: &output)
                return
            }
            var params: [String: Any] = ["cwd": workspaceDirectory, "mcpServers": [Any]()]
            if let resumeSessionID {
                let capabilities = result?["agentCapabilities"] as? [String: Any]
                guard capabilities?["loadSession"] as? Bool == true else {
                    fail("this copilot cannot resume a session", into: &output)
                    return
                }
                params["sessionId"] = resumeSessionID
                replaying = true
            }
            phase = .openingSession
            output.lines.append(Self.line([
                "jsonrpc": "2.0",
                "id": Self.sessionID,
                "method": resumeSessionID == nil ? "session/new" : "session/load",
                "params": params,
            ]))
        case Self.sessionID where phase == .openingSession:
            replaying = false
            if let error {
                // Not signed in is the common one, and Copilot's own message
                // for it does not say what to do.
                fail("copilot could not open a session: \(Self.message(of: error))"
                     + " (if it is not signed in, run `copilot login` in a terminal)", into: &output)
                return
            }
            guard let opened = result?["sessionId"] as? String ?? resumeSessionID else {
                fail("copilot opened a session without an id", into: &output)
                return
            }
            session = opened
            phase = .ready
            // ACP reports no model. The launch argument is what was asked for,
            // which is all there is to say.
            output.events.append(.ready(session: opened, model: model))
            startNextPrompt(into: &output)
        case let id where id == promptInFlight:
            promptInFlight = nil
            closeText(into: &output)
            // Anything still parked belongs to a turn that is over.
            cancelPendingAsks(into: &output)
            if let error {
                output.events.append(.turnDone(isError: true, message: Self.message(of: error)))
            } else {
                // `cancelled` is the interrupt's ack, in the shape the engine
                // already swallows for Claude: an error with no text.
                let cancelled = result?["stopReason"] as? String == "cancelled"
                output.events.append(.turnDone(isError: cancelled, message: nil))
            }
            startNextPrompt(into: &output)
        default:
            break
        }
    }

    private mutating func request(
        _ method: String, id: RPCID, params: [String: Any], into output: inout Output
    ) {
        guard method == "session/request_permission", !replaying,
              let toolCall = params["toolCall"] as? [String: Any]
        else {
            // Nothing else was offered at `initialize` (no file system, no
            // terminal, no forms), so nothing else is answered.
            output.lines.append(Self.line([
                "jsonrpc": "2.0",
                "id": id.json,
                "error": ["code": -32601, "message": "natter does not support \(method)"],
            ]))
            return
        }
        let options = params["options"] as? [[String: Any]] ?? []
        func option(_ kind: String) -> String? {
            options.first { $0["kind"] as? String == kind }?["optionId"] as? String
        }
        let reading = CopilotToolCall.read(
            ask: toolCall, earlierTitle: (toolCall["toolCallId"] as? String).flatMap { toolCalls[$0]?.title })
        // INV-COPILOT-private-folder-never-asked: see docs/invariants/INV-COPILOT-private-folder-never-asked.md
        // A private folder is refused here, before anyone is asked, at every
        // capability level: Copilot's `read(path)` deny rule covers its file
        // tools but not a shell command, whose path ask would otherwise reach
        // the user as an ordinary approval (ADR 0023 decision 5).
        if reading.paths.contains(where: touchesPrivateFolder) {
            output.lines.append(Self.permissionReply(id, optionID: option("reject_once")))
            return
        }
        let requestID = "copilot-\(id.text)"
        pendingAsks[requestID] = PendingAsk(
            rpcID: id, allowOptionID: option("allow_once"), rejectOptionID: option("reject_once"))
        output.events.append(.permissionAsk(PermissionAsk(
            requestID: requestID,
            toolName: reading.toolName,
            displayName: reading.toolName,
            inputSummary: reading.summary,
            rawArgument: reading.rawArgument,
            rawArgumentIsStructured: reading.rawArgumentIsStructured
        )))
    }

    private mutating func sessionUpdate(_ update: [String: Any], into output: inout Output) {
        switch update["sessionUpdate"] as? String {
        case "agent_message_chunk":
            // A chunk with no `messageId` is Copilot's own notice, not the
            // model's words: "Info: Operation cancelled by user" after a
            // denial or a cancel. It is not spoken.
            guard let messageID = update["messageId"] as? String,
                  let content = update["content"] as? [String: Any],
                  content["type"] as? String == "text",
                  let text = content["text"] as? String, !text.isEmpty
            else { return }
            if textOpen, openMessageID != messageID { closeText(into: &output) }
            textOpen = true
            openMessageID = messageID
            output.events.append(.delta(text))
        case "tool_call":
            guard let id = update["toolCallId"] as? String, toolCalls[id] == nil else { return }
            // The text before a tool call is a finished block: flush it so its
            // last sentence is spoken without waiting for the turn.
            closeText(into: &output)
            let kind = update["kind"] as? String ?? "other"
            var call = ToolCall(
                title: update["title"] as? String ?? "", kind: kind,
                patchFiles: CopilotToolCall.patchFiles(in: update["rawInput"]), announced: true)
            if kind == "edit" {
                // An edit's line waits for the update that carries its diff.
                call.announced = false
            } else {
                output.events.append(CopilotToolCall.toolUse(call: update))
            }
            toolCalls[id] = call
        case "tool_call_update":
            guard let id = update["toolCallId"] as? String, var call = toolCalls[id], !call.announced,
                  let status = update["status"] as? String, status == "completed" || status == "failed"
            else { return }
            call.announced = true
            toolCalls[id] = call
            output.events += CopilotToolCall.editToolUses(
                id: id, fallbackPath: call.patchFiles.first ?? "", update: update)
        default:
            break
        }
    }

    // MARK: - helpers

    private mutating func startNextPrompt(into output: inout Output) {
        guard phase == .ready, promptInFlight == nil, let session, !queuedPrompts.isEmpty else { return }
        var texts = queuedPrompts.removeFirst()
        if let systemPrompt = systemPromptToSend {
            // Copilot's ACP mode takes no system prompt (ADR 0023 decision 3),
            // so the first prompt of a new session carries it as its own
            // block, ahead of natter's notes and the user's words.
            texts.insert(copilotPromptPreface + systemPrompt + "\n", at: 0)
            systemPromptToSend = nil
        }
        let id = nextRequestID
        nextRequestID += 1
        promptInFlight = id
        output.lines.append(Self.line([
            "jsonrpc": "2.0",
            "id": id,
            "method": "session/prompt",
            "params": [
                "sessionId": session,
                "prompt": texts.map { ["type": "text", "text": $0] },
            ],
        ]))
    }

    private mutating func closeText(into output: inout Output) {
        guard textOpen else { return }
        textOpen = false
        openMessageID = nil
        output.events.append(.blockDone)
    }

    private mutating func cancelPendingAsks(into output: inout Output) {
        // Sorted, so the order of the lines does not depend on a dictionary.
        for requestID in pendingAsks.keys.sorted() {
            guard let ask = pendingAsks.removeValue(forKey: requestID) else { continue }
            output.lines.append(Self.permissionReply(ask.rpcID, optionID: nil))
            output.events.append(.permissionCancelled(requestID: requestID))
        }
    }

    private mutating func fail(_ reason: String, into output: inout Output) {
        phase = .failed
        output.fatal = reason
    }

    /// The path, in its own spelling or resolved, equals or lies under a
    /// private folder. Resolved as well because `DenyList.covers` follows no
    /// link, and a link in the workspace may lead into one.
    private func touchesPrivateFolder(_ path: String) -> Bool {
        if denyList.covers(path) { return true }
        let absolute = path.hasPrefix("/") ? path : workspaceDirectory + "/" + path
        guard let resolved = realpath(absolute, nil) else { return false }
        defer { free(resolved) }
        return denyList.covers(String(cString: resolved))
    }

    /// The reply to a `session/request_permission`: the chosen option, or
    /// `cancelled` when there is none to choose.
    private static func permissionReply(_ id: RPCID, optionID: String?) -> Data {
        let outcome: [String: Any] = optionID.map { ["outcome": "selected", "optionId": $0] }
            ?? ["outcome": "cancelled"]
        return line(["jsonrpc": "2.0", "id": id.json, "result": ["outcome": outcome]])
    }

    private static func message(of error: [String: Any]) -> String {
        error["message"] as? String ?? "error \(error["code"] ?? "unknown")"
    }

    /// One line without its newline. Keys sorted so the bytes are stable for a
    /// golden; slashes left alone so a path reads as one.
    static func line(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(
            withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }
}
