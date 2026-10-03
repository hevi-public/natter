import Foundation
import NatterProtocol
import Testing
import Darwin
@testable import NatterDisplay

struct DisplayChannelTests {
    private func shortTempDirectory() throws -> String {
        let suffix = (0..<6).map { _ in "0123456789abcdef".randomElement()! }
        return "/private/tmp/ndc-\(String(suffix))"
    }

    @Test("the config file is mode 0600 and names the helper, socket and token")
    func configFileShape() throws {
        let directory = try shortTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let channel = try DisplayChannel(directory: directory, helperExecutablePath: "/usr/local/bin/natter-display-mcp")

        var info = stat()
        #expect(stat(channel.configFilePath, &info) == 0)
        #expect(info.st_mode & 0o777 == 0o600)

        let data = try Data(contentsOf: URL(fileURLWithPath: channel.configFilePath))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let servers = try #require(json["mcpServers"] as? [String: Any])
        let natterDisplay = try #require(servers[DisplayMCP.serverName] as? [String: Any])
        #expect(natterDisplay["command"] as? String == "/usr/local/bin/natter-display-mcp")
        let env = try #require(natterDisplay["env"] as? [String: String])
        #expect(env["NATTER_DISPLAY_SOCKET"] == channel.socketPath)
        #expect(env["NATTER_DISPLAY_TOKEN"] == channel.token.rawValue)
    }

    @Test("teardown removes the config file but the caller still owns the socket file")
    func teardownRemovesOnlyTheConfig() throws {
        let directory = try shortTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let channel = try DisplayChannel(directory: directory, helperExecutablePath: "/bin/true")
        #expect(FileManager.default.fileExists(atPath: channel.configFilePath))
        channel.teardown()
        #expect(!FileManager.default.fileExists(atPath: channel.configFilePath))
    }

    @Test("startServer wires the channel's own token and path")
    func startServerWiresItsOwnCredentials() throws {
        let directory = try shortTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let channel = try DisplayChannel(directory: directory, helperExecutablePath: "/bin/true")
        let server = try channel.startServer { _, _ in .success(PanelID(rawValue: "p1")) }
        defer { server.stop() }

        let client = DisplaySocketClient(socketPath: channel.socketPath, token: channel.token.rawValue)
        #expect(client.send(.showDiff(path: nil)) == .ok(PanelID(rawValue: "p1")))
    }
}
