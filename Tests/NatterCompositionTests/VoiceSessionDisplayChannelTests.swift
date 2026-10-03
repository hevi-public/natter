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

/// A real `DisplayChannel`/`DisplaySocketServer`, end to end through
/// `VoiceSession` (ADR 0018, natter#202 phase B): a `DisplaySocketClient`
/// authorized with the token `VoiceSession` minted reaches subscribers as
/// `ClientViewState.displayRequest`, and after `stop()` the socket file is
/// gone.
struct VoiceSessionDisplayChannelTests {
    /// A short directory: `sun_path` is 104 bytes on Darwin, so this cannot
    /// be `FileManager.default.temporaryDirectory` (see
    /// `DisplaySocketTests`'s same rule).
    private func shortTempDirectory() -> String {
        let suffix = (0..<6).map { _ in "0123456789abcdef".randomElement()! }
        return "/private/tmp/nd-vs-\(String(suffix))"
    }

    private func waitUntil(_ seconds: Double, _ predicate: () -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !predicate(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Reads the socket path and token back out of the `--mcp-config` file
    /// `DisplayChannel` wrote — the same thing `natter-display-mcp`'s own
    /// `main` would read from its environment, except here read from the
    /// file directly since the test never spawns that helper.
    private func readSocketCredentials(configPath: String) throws -> (socket: String, token: String) {
        let data = try Data(contentsOf: URL(fileURLWithPath: configPath))
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let servers = json?["mcpServers"] as? [String: Any]
        let natterDisplay = servers?[DisplayMCP.serverName] as? [String: Any]
        let env = natterDisplay?["env"] as? [String: String]
        let socket = try #require(env?["NATTER_DISPLAY_SOCKET"])
        let token = try #require(env?["NATTER_DISPLAY_TOKEN"])
        return (socket, token)
    }

    @Test("an authorized show_diff over the real socket reaches the client as a displayRequest")
    func showDiffReachesClient() async throws {
        let directory = shortTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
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
        config.displayOptions = DisplayOptions(
            socketDirectory: directory, helperExecutablePath: "/bin/true")
        let engine = VoiceSession(config: config, backends: backends)

        await engine.start()
        defer { Task { await engine.stop() } }

        let configPath = directory + "/mcp-config.json"
        await waitUntil(5) { FileManager.default.fileExists(atPath: configPath) }
        let credentials = try readSocketCredentials(configPath: configPath)

        let client = DisplaySocketClient(socketPath: credentials.socket, token: credentials.token)
        let response = client.send(.showDiff(path: "a.swift"))
        #expect(response == .ok(.changes))

        await waitUntil(5) { engine.latestSnapshot.get()?.displayRequest != nil }
        let request = engine.latestSnapshot.get()?.displayRequest
        #expect(request == DisplayRequest(panel: .changes, command: .showDiff(path: "a.swift")))
    }

    /// natter#204: the presenter half of the socket, end to end — the call is
    /// answered when the narration ends (NullAudioBackend really waits out
    /// each short silent line), and the steps' displays reach the client:
    /// step 1 with its lines, then step 2, which names no file, showing the
    /// script's file plain.
    @Test("an authorized present over the real socket plays through and answers with the result")
    func presentOverTheSocket() async throws {
        let directory = shortTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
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
        config.displayOptions = DisplayOptions(
            socketDirectory: directory, helperExecutablePath: "/bin/true")
        let engine = VoiceSession(config: config, backends: backends)

        await engine.start()
        defer { Task { await engine.stop() } }
        engine.sendText("walk me through it")
        await waitUntil(5) { harness.sent.count == 1 }

        let configPath = directory + "/mcp-config.json"
        await waitUntil(5) { FileManager.default.fileExists(atPath: configPath) }
        let credentials = try readSocketCredentials(configPath: configPath)
        let client = DisplaySocketClient(socketPath: credentials.socket, token: credentials.token)
        let script = PresentationScript(file: "a.swift", steps: [
            PresentationStep(say: "Here.", lines: LineRange(start: 3, end: 4)),
            PresentationStep(say: "Done."),
        ])
        let response = await Task.detached { client.present(script, timeout: 10) }.value
        #expect(response == .presented("completed: spoke all 2 steps"))
        #expect(engine.latestSnapshot.get()?.displayRequest
            == DisplayRequest(panel: .changes, command: .showDiff(path: "a.swift", lines: nil)))
    }

    /// natter#206 phase B: a canvas `show` end to end. The helper's request
    /// crosses the real socket with its panel, `SessionServer.showDisplay`
    /// broadcasts it, and the client sees it as `ServerMessage.display(panel,
    /// .show(...))` folded into `displayRequest` — the value `AppModel`
    /// turns into a tab (`AppModelCanvasTests`). A call naming no panel gets
    /// a minted one, and the agent is told which.
    @Test("an authorized show over the real socket reaches the client as a displayRequest for its panel")
    func showOverTheSocket() async throws {
        let directory = shortTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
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
        config.displayOptions = DisplayOptions(
            socketDirectory: directory, helperExecutablePath: "/bin/true")
        let engine = VoiceSession(config: config, backends: backends)

        await engine.start()
        defer { Task { await engine.stop() } }

        let configPath = directory + "/mcp-config.json"
        await waitUntil(5) { FileManager.default.fileExists(atPath: configPath) }
        let credentials = try readSocketCredentials(configPath: configPath)
        let client = DisplaySocketClient(socketPath: credentials.socket, token: credentials.token)
        let command = DisplayCommand.show(
            template: .markdown, data: .object(["markdown": .string("# Notes")]), title: "Notes")

        let named = await Task.detached { client.send(command, panel: PanelID(rawValue: "notes")) }.value
        #expect(named == .ok(PanelID(rawValue: "notes")))
        await waitUntil(5) { engine.latestSnapshot.get()?.displayRequest?.panel == PanelID(rawValue: "notes") }
        #expect(engine.latestSnapshot.get()?.displayRequest
            == DisplayRequest(panel: PanelID(rawValue: "notes"), command: command))

        let fresh = await Task.detached { client.send(command) }.value
        guard case .ok(let minted) = fresh else {
            Issue.record("expected a minted panel, got \(fresh)")
            return
        }
        #expect(minted.isCanvasPanel && minted != PanelID(rawValue: "notes"))
        await waitUntil(5) { engine.latestSnapshot.get()?.displayRequest?.panel == minted }
        #expect(engine.latestSnapshot.get()?.displayRequest == DisplayRequest(panel: minted, command: command))
    }

    @Test("a wrong token over the real socket is refused, and reaches nothing")
    func wrongTokenReachesNothing() async throws {
        let directory = shortTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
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
        config.displayOptions = DisplayOptions(
            socketDirectory: directory, helperExecutablePath: "/bin/true")
        let engine = VoiceSession(config: config, backends: backends)

        await engine.start()
        defer { Task { await engine.stop() } }

        let configPath = directory + "/mcp-config.json"
        await waitUntil(5) { FileManager.default.fileExists(atPath: configPath) }
        let credentials = try readSocketCredentials(configPath: configPath)

        let client = DisplaySocketClient(socketPath: credentials.socket, token: "wrong-token")
        #expect(client.send(.showDiff(path: nil)) == .error("unauthorized"))
        // Give the loop a moment it should not need, so a bug that let the
        // command through anyway would have had time to show up.
        try? await Task.sleep(for: .milliseconds(200))
        #expect(engine.latestSnapshot.get()?.displayRequest == nil)
    }

    @Test("stop() removes the socket file")
    func stopRemovesSocketFile() async throws {
        let directory = shortTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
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
        config.displayOptions = DisplayOptions(
            socketDirectory: directory, helperExecutablePath: "/bin/true")
        let engine = VoiceSession(config: config, backends: backends)

        await engine.start()
        let configPath = directory + "/mcp-config.json"
        await waitUntil(5) { FileManager.default.fileExists(atPath: configPath) }
        let credentials = try readSocketCredentials(configPath: configPath)
        #expect(FileManager.default.fileExists(atPath: credentials.socket))

        _ = await engine.stop()
        // `DisplaySocketServer.stop()` cancels its DispatchSource; the
        // cancel handler (which unlinks the socket) runs asynchronously on
        // the source's own queue, not synchronously inside `stop()` —
        // same reason `DisplaySocketTests` never asserts on the unlink
        // immediately either.
        await waitUntil(5) { !FileManager.default.fileExists(atPath: credentials.socket) }
        #expect(!FileManager.default.fileExists(atPath: credentials.socket))
        #expect(!FileManager.default.fileExists(atPath: configPath))
    }

    @Test("no displayOptions means no display channel and no --mcp-config file")
    func noDisplayOptionsMeansNoChannel() async throws {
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
        // displayOptions left nil, as the `natter` CLI leaves it.
        let engine = VoiceSession(config: config, backends: backends)
        await engine.start()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(engine.latestSnapshot.get()?.displayRequest == nil)
        _ = await engine.stop()
    }
}
