import Foundation
import NatterAgent
import NatterAudio
import NatterDisplay
import NatterProtocol
import NatterSpeech
import NatterSupport
import NatterTestSupport
import Testing
@testable import NatterComposition

/// `show_file` end to end over the real display socket (natter#205): the
/// handler in `VoiceSession` checks the path against the conversation's
/// workspace and private folders before anything reaches `SessionServer`.
/// A refused path is the agent's tool error, the same words for a missing
/// file as for a forbidden one, and no display request is broadcast; an
/// allowed one reaches the client with its path relative to the resolved
/// workspace (INV-DISPLAY-read-never-wider-than-agent).
@Suite(.tags(.security))
struct VoiceSessionShowFileTests {
    private func shortTempDirectory() -> String {
        let suffix = (0..<6).map { _ in "0123456789abcdef".randomElement()! }
        return "/private/tmp/nd-sf-\(String(suffix))"
    }

    private func waitUntil(_ seconds: Double, _ predicate: () -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !predicate(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// A workspace with a readable file, a private folder inside it, a link
    /// into that folder and a link out of the workspace.
    private func makeWorkspace() throws -> (root: String, workspace: String) {
        let root = FileManager.default.temporaryDirectory.path + "/natter-sf-" + UUID().uuidString.prefix(8)
        let workspace = root + "/ws"
        for file in ["ws/Sources/a.swift", "ws/secrets/key", "outside/file.txt"] {
            let path = root + "/" + file
            try FileManager.default.createDirectory(
                atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try Data("x\n".utf8).write(to: URL(fileURLWithPath: path))
        }
        try FileManager.default.createSymbolicLink(atPath: workspace + "/key-link", withDestinationPath: workspace + "/secrets/key")
        try FileManager.default.createSymbolicLink(atPath: workspace + "/out-link", withDestinationPath: root + "/outside/file.txt")
        return (root, workspace)
    }

    private func session(socketDirectory: String, workspace: String) -> VoiceSession {
        let harness = ScriptedHarness { _, _ in [] }
        let backends = PipelineBackends(
            microphoneAuthorization: {},
            provisionsLocalVoices: false,
            speechSource: { _ in NullSpeechSource() },
            audio: { NullAudioBackend() },
            harness: { _ in harness },
            synthesizer: { _ in NullSynthesizer(secondsPerWord: 0, silentDuration: 0.05) }
        )
        var config = ChatConfig()
        config.auditoryCues = false
        config.workspaceDirectory = workspace
        config.privateFolders = [workspace + "/secrets"]
        config.displayOptions = DisplayOptions(socketDirectory: socketDirectory, helperExecutablePath: "/bin/true")
        return VoiceSession(config: config, backends: backends)
    }

    private func client(socketDirectory: String) async throws -> DisplaySocketClient {
        let configPath = socketDirectory + "/mcp-config.json"
        await waitUntil(5) { FileManager.default.fileExists(atPath: configPath) }
        let data = try Data(contentsOf: URL(fileURLWithPath: configPath))
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let env = ((json?["mcpServers"] as? [String: Any])?[DisplayMCP.serverName] as? [String: Any])?["env"]
            as? [String: String]
        return DisplaySocketClient(
            socketPath: try #require(env?["NATTER_DISPLAY_SOCKET"]), token: try #require(env?["NATTER_DISPLAY_TOKEN"]))
    }

    @Test("a forbidden or missing show_file is refused with one message, and nothing reaches SessionServer")
    func forbiddenNeverReachesTheServer() async throws {
        let (root, workspace) = try makeWorkspace()
        let directory = shortTempDirectory()
        defer {
            try? FileManager.default.removeItem(atPath: root)
            try? FileManager.default.removeItem(atPath: directory)
        }
        let engine = session(socketDirectory: directory, workspace: workspace)
        await engine.start()
        defer { Task { await engine.stop() } }
        let client = try await client(socketDirectory: directory)

        for path in ["secrets/key", "key-link", "out-link", "../outside/file.txt", root + "/outside/file.txt",
                     "Sources/missing.swift", "/etc/hosts"] {
            let response = await Task.detached { client.send(.showFile(path: path)) }.value
            #expect(response == .error(ReadScope.refusalMessage), "\(path)")
        }
        try? await Task.sleep(for: .milliseconds(200))
        #expect(engine.latestSnapshot.get()?.displayRequest == nil, "no refused path was broadcast")
    }

    @Test("an allowed show_file reaches the client as showFile with its path relative to the workspace")
    func allowedReachesTheClient() async throws {
        let (root, workspace) = try makeWorkspace()
        let directory = shortTempDirectory()
        defer {
            try? FileManager.default.removeItem(atPath: root)
            try? FileManager.default.removeItem(atPath: directory)
        }
        let engine = session(socketDirectory: directory, workspace: workspace)
        await engine.start()
        defer { Task { await engine.stop() } }
        let client = try await client(socketDirectory: directory)

        let lines = LineRange(start: 1, end: 1)
        let response = await Task.detached {
            client.send(.showFile(path: workspace + "/Sources/../Sources/a.swift", lines: lines), panel: PanelID(rawValue: "src"))
        }.value
        #expect(response == .ok(PanelID(rawValue: "src")))
        await waitUntil(5) { engine.latestSnapshot.get()?.displayRequest != nil }
        #expect(engine.latestSnapshot.get()?.displayRequest
            == DisplayRequest(panel: PanelID(rawValue: "src"), command: .showFile(path: "Sources/a.swift", lines: lines)))
    }

    @Test("with no workspace configured, every show_file is refused")
    func noWorkspaceRefuses() {
        #expect(VoiceSession.checkedForDisplay(
            command: .showFile(path: "a.swift"), workspaceDirectory: nil, privateFolders: [])
            == .failure(.failed(ReadScope.refusalMessage)))
        let other = DisplayCommand.showDiff(path: "a.swift")
        #expect(VoiceSession.checkedForDisplay(command: other, workspaceDirectory: nil, privateFolders: []) == .success(other))
    }
}
