import Foundation
import NatterProtocol

public enum DisplayChannelError: Error, Sendable, Equatable {
    case writeFailed(String)
}

/// Everything `NatterAgent`'s launch flags need to point `claude` at the
/// display channel for one session, and everything `NatterDisplay` needs to
/// serve it — bundled so a caller does not have to know the shape of the MCP
/// config JSON or where the socket lives.
///
/// Creates a fresh `DisplayToken` and a socket path under `directory` — a
/// SHORT, per-session directory the caller owns (`sun_path` is 104 bytes on
/// Darwin, so this cannot live under a long-lived Application Support path;
/// see `DisplaySocketServer`'s doc comment) — and writes the MCP config JSON
/// `claude --mcp-config` reads, mode 0600. `directory` itself is created
/// mode 0700 if it does not already exist, so the socket `bind` verifies
/// against is not depending on umask alone for the directory either.
public struct DisplayChannel: Sendable {
    public let configFilePath: String
    public let socketPath: String
    public let token: DisplayToken

    /// `helperExecutablePath` is the built `natter-display-mcp` binary —
    /// the value the config's `mcpServers.natter-display.command` becomes.
    public init(directory: String, helperExecutablePath: String) throws {
        var isDirectory: ObjCBool = false
        if !FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory) {
            try FileManager.default.createDirectory(
                atPath: directory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        }
        self.token = DisplayToken()
        self.socketPath = directory + "/display.sock"
        self.configFilePath = directory + "/mcp-config.json"

        let config: [String: Any] = [
            "mcpServers": [
                DisplayMCP.serverName: [
                    "command": helperExecutablePath,
                    "args": [String](),
                    "env": [
                        "NATTER_DISPLAY_SOCKET": socketPath,
                        "NATTER_DISPLAY_TOKEN": token.rawValue,
                    ],
                ],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys])
        guard FileManager.default.createFile(
            atPath: configFilePath, contents: data,
            attributes: [.posixPermissions: 0o600])
        else {
            throw DisplayChannelError.writeFailed(configFilePath)
        }
    }

    /// Starts the socket server, wired with this channel's own token and
    /// path. `presenter` answers `present` calls (natter#204).
    public func startServer(
        handler: @escaping DisplaySocketServer.Handler,
        presenter: @escaping DisplaySocketServer.Presenter = DisplaySocketServer.noPresenter
    ) throws -> DisplaySocketServer {
        try DisplaySocketServer.bind(
            path: socketPath, token: token, handler: handler, presenter: presenter)
    }

    /// Removes the config file. The socket file is removed by
    /// `DisplaySocketServer.stop()`, not here — a caller whose launch failed
    /// before the server ever started should not try to unlink a socket
    /// that was never created.
    public func teardown() {
        try? FileManager.default.removeItem(atPath: configFilePath)
    }
}
