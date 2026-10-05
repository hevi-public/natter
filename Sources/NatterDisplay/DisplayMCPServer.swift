import Foundation
import NatterProtocol

/// Newline-delimited JSON-RPC 2.0 MCP server logic — `initialize`,
/// `tools/list`, `tools/call` for the tools it serves (`show_diff`, since
/// natter#204 `present`, since natter#206 phase B `show`, since natter#205
/// `show_file`) — as a pure function from one line in to one line
/// out, so it is testable without a real stdio pipe. `natter-display-mcp`'s
/// `main` is the only place this is driven by real stdin/stdout.
///
/// Verified against a real capture of CLI 2.1.274, 2026-09-28
/// (`Tests/NatterDisplayTests/Fixtures/`, see its README): the CLI sends
/// `initialize`, `notifications/initialized`, `tools/list`, then
/// `tools/call` — in that order, before the session is otherwise ready. So
/// `initialize`/`tools/list` must answer without ever touching the socket
/// (the empirical fact ADR 0018 records for this phase).
public struct DisplayMCPServer: Sendable {
    /// Forwards one authorized command to the app and reports what came
    /// back. The production value is `DisplaySocketClient.send`; tests
    /// inject a stand-in that never touches a real socket.
    public typealias Sender = @Sendable (DisplayCommand) async -> DisplayResponse
    /// Forwards one validated presentation and waits for its result — the
    /// production value is `DisplaySocketClient.present`, with the long
    /// helper timeout (`PresentationLimits.helperSocketTimeout`).
    public typealias Presenter = @Sendable (PresentationScript) async -> DisplayResponse
    /// Forwards one validated canvas `show` and the panel it named, if any
    /// (natter#206 phase B) — the production value is `DisplaySocketClient
    /// .send(_:panel:)`.
    public typealias Shower = @Sendable (DisplayCommand, PanelID?) async -> DisplayResponse

    private let sender: Sender
    private let presenter: Presenter
    private let shower: Shower

    public init(
        sender: @escaping Sender,
        presenter: @escaping Presenter = { _ in .error("display unavailable: not configured") },
        shower: @escaping Shower = { _, _ in .error("display unavailable: not configured") }
    ) {
        self.sender = sender
        self.presenter = presenter
        self.shower = shower
    }

    /// Every tool this server lists, in order.
    ///
    /// None carries `annotations.readOnlyHint`, and that is load-bearing
    /// (natter#204, decided 2026-09-28): without the hint the CLI runs other
    /// tool calls from the same assistant message only AFTER the display call
    /// returns — a Bash approval from that message waits until a presentation
    /// has finished — while with it they run concurrently (both verified
    /// against CLI 2.1.274 with a stub server). Serialized is what the
    /// presentation's approval rule wants: an ask from the same message cannot
    /// land in the middle of the narration. `DisplayMCPServerTests` pins the
    /// hint's absence.
    static func tools() -> [[String: Any]] {
        [showDiffTool(), presentTool(), showTool(), showFileTool()]
    }

    /// A function, not a stored `static let`: `[String: Any]` is not
    /// `Sendable`, and a computed value sidesteps that rather than papering
    /// over it — this is rebuilt fresh on the rare `tools/list` call, not
    /// shared mutable state.
    private static func showDiffTool() -> [String: Any] {
        [
            "name": DisplayMCP.showDiffToolName,
            "description": """
            Show the user the workspace's git diff, or one file's diff, in a \
            panel shown alongside the voice conversation. Use this when the \
            user wants to SEE the changes or the diff, not only hear about \
            them.
            """,
            "inputSchema": [
                "type": "object",
                "properties": [
                    "path": [
                        "type": "string",
                        "description":
                            "file path relative to the workspace; omit for the whole workspace",
                    ],
                ],
            ],
        ]
    }

    /// `present` (ADR 0018 decision 6, natter#204). The description is what
    /// the model reads when it decides to call it, so it states the rules the
    /// validator enforces rather than leaving them to a refusal. Its first
    /// sentence names panels, not only the diff's lines: in the owner's live
    /// check of 2026-10-03 (natter#215, ADR 0019 item 6) a model read `present`
    /// as lines-only and declined to narrate a graph.
    private static func presentTool() -> [String: Any] {
        let maxSteps = PresentationLimits.maxSteps
        let maxSay = PresentationLimits.maxSayCharacters
        return [
            "name": DisplayMCP.presentToolName,
            "description": """
            Walk the user through changes in the workspace diff, or through a \
            panel you showed: each step is spoken aloud while its lines, or the \
            panel's node, series or range, are highlighted in the Display window \
            beside the voice conversation. Keep each `say` to one or two short \
            plain sentences, and never read code aloud — say what the lines do. \
            `lines` are new-file line numbers in the diff, "12" or "12-18"; \
            lines outside a changed hunk show the file without a highlight, \
            which is not an error. Each step shows its own `file`, or the \
            top-level `file` when it names none, with its `lines` \
            highlighted if it gives any; a step that would show the same \
            file and lines as the step before it changes nothing. Every step \
            must have a `say`. At most \(maxSteps) steps of at most \(maxSay) \
            characters each. The call returns when the narration ends, and \
            says whether every step was spoken. A step may instead name a \
            `panel` you got back from show or show_file, with a `focus` for \
            that panel's template (for show_file, {"lines": "12-18"}; for a \
            graph, {"node": id}; a chart, {"series": name}; a timeline, \
            {"start": t, "end"?: t}); such a step names no `file` or `lines`, \
            and a panel no longer open is ignored.
            """,
            "inputSchema": [
                "type": "object",
                "properties": [
                    "file": [
                        "type": "string",
                        "description":
                            "file path relative to the workspace, shown by every step that names no file of its own",
                    ],
                    "steps": [
                        "type": "array",
                        "minItems": 1,
                        "maxItems": maxSteps,
                        "items": [
                            "type": "object",
                            "properties": [
                                "say": [
                                    "type": "string",
                                    "minLength": 1,
                                    "maxLength": maxSay,
                                    "description": "one or two short plain sentences, spoken aloud",
                                ],
                                "file": [
                                    "type": "string",
                                    "description": "file path relative to the workspace",
                                ],
                                "lines": [
                                    "type": "string",
                                    "pattern": "^[0-9]+(-[0-9]+)?$",
                                    // Where a range ends (owner rule, 2026-10-03): a range
                                    // that runs to the next declaration's start minus one
                                    // lights that declaration's blank line and doc comment.
                                    "description": """
                                        new-file line numbers to highlight while this step is spoken: \
                                        "12" or "12-18". End a range at its own last line, never at the \
                                        next declaration's start minus one — the blank line and doc \
                                        comment in that gap belong to the declaration below them. Take a \
                                        diff hunk's boundaries or a symbol's full extent, and read the \
                                        span when unsure.
                                        """,
                                ],
                                "panel": [
                                    "type": "string",
                                    "pattern": "^[A-Za-z0-9_-][A-Za-z0-9_.-]{0,63}$",
                                    "description":
                                        "a panel show or show_file returned; this step drives it instead of the diff",
                                ],
                                "focus": [
                                    "type": "object",
                                    // natter#215: the shapes the templates' own `step` reads.
                                    "description": #"what the panel highlights, in its template's own shape: {"lines": "12-18"} for show_file, {"node": id} for a graph, {"series": name} for a chart, {"start": t, "end"?: t} for a timeline (t as in its data)"#,
                                ],
                            ],
                            "required": ["say"],
                        ] as [String: Any],
                    ] as [String: Any],
                ],
                "required": ["steps"],
            ] as [String: Any],
        ]
    }

    /// `show` (ADR 0019 item 6, natter#206 phase B, decided 2026-10-03): one
    /// generic tool, a template and its data. The description lists every
    /// template with its data shape, from `CanvasTemplateName`, so a new
    /// template describes itself here without editing this function.
    private static func showTool() -> [String: Any] {
        // Only what the agent may choose (natter#214): `diff` is natter's own.
        let templates = CanvasTemplateName.agentSelectable
        let shapes = templates.map { "\($0.rawValue): \($0.dataDescription)" }.joined(separator: "; ")
        return [
            "name": DisplayMCP.showToolName,
            "description": """
            Show the user something to read in a panel of its own in the Display \
            window beside the voice conversation, rendered by a bundled template. \
            Templates and their data: \(shapes). The result names the panel; pass \
            it as `panel` to replace that panel's content later, or omit `panel` \
            for a new one. At most \(DisplayLimits.maxCanvasPanels) panels stay \
            open; showing another closes the one shown least recently. `data` is \
            at most 240 KiB as JSON. `title` is plain text, at most \
            \(DisplayLimits.maxTitleCharacters) characters.
            """,
            "inputSchema": [
                "type": "object",
                "properties": [
                    "template": ["type": "string", "enum": templates.map(\.rawValue)],
                    "data": ["type": "object", "description": "the template's data, as listed above"],
                    "panel": [
                        "type": "string",
                        "pattern": "^[A-Za-z0-9_-][A-Za-z0-9_.-]{0,63}$",
                        "description": "a panel this conversation showed before, to replace; omit for a new panel",
                    ],
                    "title": [
                        "type": "string", "maxLength": DisplayLimits.maxTitleCharacters,
                        "description": "the panel's tab title; defaults to the template's name",
                    ] as [String: Any],
                ] as [String: Any],
                "required": ["template", "data"],
            ] as [String: Any],
        ]
    }

    /// `show_file` (natter#205): a path, never content — natter reads the file
    /// itself, under the conversation's read rules (ADR 0018 item 8).
    private static func showFileTool() -> [String: Any] {
        [
            "name": DisplayMCP.showFileToolName,
            "description": """
            Show the user a file from the workspace in a panel of its own in the \
            Display window beside the voice conversation, with line numbers and \
            syntax colouring. natter reads the file itself: a path outside the \
            workspace, in one of this conversation's private folders, or that does \
            not exist is refused, exactly as you would be refused reading it. A \
            file over 256 KiB, or one that is not text, shows a note instead of its \
            content. The result names the panel; pass it as `panel` to replace that \
            panel later, or give it to present's steps to highlight lines while you \
            narrate.
            """,
            "inputSchema": [
                "type": "object",
                "properties": [
                    "path": [
                        "type": "string", "minLength": 1,
                        "description": "file path relative to the workspace",
                    ] as [String: Any],
                    "lines": [
                        "type": "string",
                        "pattern": "^[0-9]+(-[0-9]+)?$",
                        "description": #"line numbers to highlight and scroll to: "12" or "12-18""#,
                    ],
                    "panel": [
                        "type": "string",
                        "pattern": "^[A-Za-z0-9_-][A-Za-z0-9_.-]{0,63}$",
                        "description": "a panel this conversation showed before, to replace; omit for a new panel",
                    ],
                ] as [String: Any],
                "required": ["path"],
            ] as [String: Any],
        ]
    }

    /// One JSON-RPC line in, one line out — or nil for a notification (no
    /// `id`, so JSON-RPC has no response to send) or a line this server
    /// could not even parse as an object with a `method`.
    public func handle(line: Data) async -> Data? {
        guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let method = json["method"] as? String,
              let id = json["id"]
        else { return nil }

        switch method {
        case "initialize":
            let params = json["params"] as? [String: Any] ?? [:]
            let protocolVersion = params["protocolVersion"] as? String ?? "2025-11-25"
            return encode(response(id: id, result: [
                "protocolVersion": protocolVersion,
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": DisplayMCP.serverName, "version": "0"],
            ]))

        case "tools/list":
            return encode(response(id: id, result: ["tools": Self.tools()]))

        case "tools/call":
            let params = json["params"] as? [String: Any] ?? [:]
            let result = await toolCallResult(params: params)
            return encode(response(id: id, result: result))

        default:
            return encode(errorResponse(id: id, code: -32601, message: "method not found: \(method)"))
        }
    }

    private func toolCallResult(params: [String: Any]) async -> [String: Any] {
        let name = params["name"] as? String ?? "<missing>"
        let arguments = params["arguments"] as? [String: Any] ?? [:]
        switch name {
        case DisplayMCP.showDiffToolName:
            switch await sender(.showDiff(path: arguments["path"] as? String)) {
            case .ok(let panel):
                return textContent("Showing the diff in panel \(panel.rawValue).")
            case .error(let message):
                return isErrorContent("display unavailable: \(message)")
            case .presented:
                return isErrorContent("display unavailable: unexpected response")
            }
        case DisplayMCP.presentToolName:
            return await presentResult(arguments: arguments)
        case DisplayMCP.showToolName:
            return await showResult(arguments: arguments)
        case DisplayMCP.showFileToolName:
            return await showFileResult(arguments: arguments)
        default:
            return isErrorContent("unknown tool: \(name)")
        }
    }

    /// A malformed or over-limit call is refused here, before the socket, as
    /// an `isError` result naming what was wrong — never a JSON-RPC protocol
    /// error, which the CLI would treat as the server failing. A finished
    /// presentation, completed or stopped, is an ordinary result: stopping is
    /// news for the agent, not a fault.
    private func presentResult(arguments: [String: Any]) async -> [String: Any] {
        switch PresentationScript.parse(arguments: arguments) {
        case .failure(let problem):
            return isErrorContent(problem.message)
        case .success(let script):
            switch await presenter(script) {
            case .presented(let result):
                return textContent(result)
            case .error(let message):
                // Already worded for the agent: "already presenting", or a
                // transport failure the client prefixed "display unavailable".
                return isErrorContent(message)
            case .ok:
                return isErrorContent("display unavailable: unexpected response")
            }
        }
    }

    /// A call that breaks a rule (unknown template, bad panel, `changes`, a
    /// long title, data of the wrong shape or over 240 KiB) is refused here,
    /// before the socket, as an `isError` result naming the rule.
    private func showResult(arguments: [String: Any]) async -> [String: Any] {
        switch ShowCall.parse(arguments: arguments) {
        case .failure(let problem):
            return isErrorContent(problem.message)
        case .success(let call):
            switch await shower(call.command, call.panel) {
            case .ok(let panel):
                return textContent(
                    "Showing it in panel \"\(panel.rawValue)\". To replace it later, call show with panel \"\(panel.rawValue)\".")
            case .error(let message):
                return isErrorContent(message.hasPrefix("display unavailable") ? message : "display unavailable: \(message)")
            case .presented:
                return isErrorContent("display unavailable: unexpected response")
            }
        }
    }

    /// A call of the wrong shape is refused here, before the socket. A path
    /// natter may not read is refused by the app's handler; its message
    /// (`ReadScope.refusalMessage`) reaches the agent verbatim, the same for
    /// a missing file as for a forbidden one.
    private func showFileResult(arguments: [String: Any]) async -> [String: Any] {
        switch ShowFileCall.parse(arguments: arguments) {
        case .failure(let problem):
            return isErrorContent(problem.message)
        case .success(let call):
            switch await shower(call.command, call.panel) {
            case .ok(let panel):
                return textContent("""
                    Showing the file in panel "\(panel.rawValue)". To replace it later, call show_file with \
                    panel "\(panel.rawValue)"; to highlight lines while you narrate, give present steps \
                    panel "\(panel.rawValue)" and focus {"lines": "12-18"}.
                    """)
            case .error(let message):
                return isErrorContent(message)
            case .presented:
                return isErrorContent("display unavailable: unexpected response")
            }
        }
    }

    private func textContent(_ text: String) -> [String: Any] {
        ["content": [["type": "text", "text": text]]]
    }

    /// A tool-LEVEL error (ADR 0018 consequences: "a display failure must
    /// never become a voice failure") — the JSON-RPC call still succeeds,
    /// the model sees `isError: true` on the result and carries on, rather
    /// than the harness treating this as a protocol failure.
    private func isErrorContent(_ text: String) -> [String: Any] {
        ["content": [["type": "text", "text": text]], "isError": true]
    }

    private func response(id: Any, result: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    private func errorResponse(id: Any, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    private func encode(_ object: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: object)
    }
}
