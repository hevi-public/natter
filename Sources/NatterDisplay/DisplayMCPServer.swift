import Foundation
import NatterProtocol

/// Newline-delimited JSON-RPC 2.0 MCP server logic — `initialize`,
/// `tools/list`, `tools/call` for the one tool this phase serves
/// (`show_diff`) — as a pure function from one line in to one line out, so it
/// is testable without a real stdio pipe. `natter-display-mcp`'s `main` is
/// the only place this is driven by real stdin/stdout.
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

    private let sender: Sender

    public init(sender: @escaping Sender) {
        self.sender = sender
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
            return encode(response(id: id, result: ["tools": [Self.showDiffTool()]]))

        case "tools/call":
            let params = json["params"] as? [String: Any] ?? [:]
            let result = await toolCallResult(params: params)
            return encode(response(id: id, result: result))

        default:
            return encode(errorResponse(id: id, code: -32601, message: "method not found: \(method)"))
        }
    }

    private func toolCallResult(params: [String: Any]) async -> [String: Any] {
        guard let name = params["name"] as? String, name == DisplayMCP.showDiffToolName else {
            let name = params["name"] as? String ?? "<missing>"
            return isErrorContent("unknown tool: \(name)")
        }
        let arguments = params["arguments"] as? [String: Any] ?? [:]
        switch await sender(.showDiff(path: arguments["path"] as? String)) {
        case .ok(let panel):
            return textContent("Showing the diff in panel \(panel.rawValue).")
        case .error(let message):
            return isErrorContent("display unavailable: \(message)")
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
