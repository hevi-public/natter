import Foundation
import NatterProtocol
import Synchronization
import Testing
@testable import NatterAgent

/// Pins `CopilotCLIHarness.restrictionArguments`: the one function that turns
/// a capability level and the private-folder list into `copilot` launch flags
/// (ADR 0023 decision 5). Enforcement is Copilot's; this is the contract it is
/// handed. The flags' effect in `--acp` mode was checked against CLI 1.0.119
/// on 2026-12-02 (`mcp-allowed-by-rule.jsonl` and `view-denied-by-rule.jsonl`
/// are sessions launched with them).
@Suite(.tags(.security))
struct CopilotRestrictionArgumentsTests {
    static let privateFolders = ["/nowhere/private/Documents", "/nowhere/private/.ssh"]

    private func arguments(
        _ capability: CapabilityLevel,
        privateFolders: [String] = privateFolders,
        workspace: String? = nil,
        displayMCPConfigPath: String? = nil
    ) -> [String] {
        CopilotCLIHarness.restrictionArguments(
            capability: capability, privateFolders: privateFolders, workspaceDirectory: workspace,
            displayMCPConfigPath: displayMCPConfigPath)
    }

    @Test("the whole argv for each capability level, byte for byte")
    func goldenPerCapability() {
        let deny = [
            "--deny-tool=read(/nowhere/private/Documents)", "--deny-tool=read(/nowhere/private/Documents/**)",
            "--deny-tool=read(/nowhere/private/.ssh)", "--deny-tool=read(/nowhere/private/.ssh/**)",
        ]
        #expect(arguments(.readOnly) == ["--deny-tool=shell(rm)"] + deny)
        #expect(arguments(.editWorkspace) == ["--allow-tool=write", "--deny-tool=shell(rm)"] + deny)
        #expect(arguments(.fullAgent) == ["--allow-tool=write", "--deny-tool=shell(rm)"] + deny)
    }

    @Test("read-only pre-grants nothing")
    func readOnlyAllowsNothing() {
        #expect(!arguments(.readOnly).contains { $0.hasPrefix("--allow") })
    }

    /// The one allow rule a level may add is `write`. A shell rule, or any of
    /// Copilot's switches that turn asking off, would run commands unasked
    /// with no sandbox under them.
    @Test("no level allows the shell or turns asking off", arguments: CapabilityLevel.allCases)
    func noLevelAllowsTheShell(level: CapabilityLevel) {
        let args = arguments(level, displayMCPConfigPath: "/tmp/display.json")
        let allows = args.filter { $0.hasPrefix("--allow") }
        #expect(Set(allows).isSubset(of: ["--allow-tool=write", "--allow-tool=natter-display"]))
        for forbidden in ["--yolo", "--allow-all", "--allow-all-tools", "--allow-all-paths", "--autopilot",
                          "--assisted-approval", "--add-dir"] {
            #expect(!args.contains(forbidden))
        }
        // The one mention of the shell is the rule that refuses `rm`.
        #expect(args.filter { $0.contains("shell") } == ["--deny-tool=shell(rm)"])
    }

    /// Owner decision, 2026-12-02. Copilot's shell rules match the program,
    /// not its arguments (probed against CLI 1.0.119 that day: `shell(rm -rf)`
    /// matched nothing, `shell(rm)` refused every `rm` with no ask), so this
    /// is wider than Claude's `Bash(rm -rf *)`.
    @Test("rm is refused outright at every level, with or without private folders", arguments: CapabilityLevel.allCases)
    func rmIsRefusedAtEveryLevel(level: CapabilityLevel) {
        #expect(arguments(level).contains("--deny-tool=shell(rm)"))
        #expect(arguments(level, privateFolders: []).contains("--deny-tool=shell(rm)"))
        #expect(!arguments(level).contains { $0.hasPrefix("--allow") && $0.contains("rm") })
    }

    @Test("private folders are denied for reading at every level, the path and its subtree", arguments: CapabilityLevel.allCases)
    func privateFoldersDeniedAtEveryLevel(level: CapabilityLevel) {
        let args = arguments(level)
        for folder in Self.privateFolders {
            #expect(args.contains("--deny-tool=read(\(folder))"))
            #expect(args.contains("--deny-tool=read(\(folder)/**)"))
        }
    }

    @Test("the denied paths are ReadScope.denyPaths, so a workspace inside a private folder wins")
    func denyPathsAreReadScopes() {
        let folders = ["/nowhere/private/Documents", "/nowhere/private/.ssh", "~/Secrets"]
        let workspace = "/nowhere/private/Documents/project"
        let expected = ReadScope.denyPaths(privateFolders: folders, workspaceDirectory: workspace)
        let denied = arguments(.readOnly, privateFolders: folders, workspace: workspace)
            .filter { $0.hasPrefix("--deny-tool=read(") && !$0.hasSuffix("/**)") }
            .map { String($0.dropFirst("--deny-tool=read(".count).dropLast()) }
        #expect(denied == expected)
        #expect(!denied.contains("/nowhere/private/Documents"))
        #expect(denied.count == 2)
    }

    @Test("no private folders, no read rule")
    func noPrivateFolders() {
        #expect(arguments(.readOnly, privateFolders: []) == ["--deny-tool=shell(rm)"])
    }

    // INV-DISPLAY-no-approval-reach: see docs/invariants/INV-DISPLAY-no-approval-reach.md
    @Test("a display config adds its file and allows that one server, by name, at every level", arguments: CapabilityLevel.allCases)
    func displayConfig(level: CapabilityLevel) {
        let args = arguments(level, privateFolders: [], displayMCPConfigPath: "/tmp/natter/display.json")
        #expect(args.prefix(3) == ["--additional-mcp-config", "@/tmp/natter/display.json", "--allow-tool=natter-display"])
        #expect("--allow-tool=\(DisplayMCP.serverName)" == "--allow-tool=natter-display")
    }

    @Test("without a display config nothing about MCP is passed", arguments: CapabilityLevel.allCases)
    func nilDisplayConfigIsInvisible(level: CapabilityLevel) {
        let args = arguments(level)
        #expect(!args.contains("--additional-mcp-config"))
        #expect(!args.contains { $0.contains(DisplayMCP.serverName) })
    }
}

struct CopilotLaunchArgumentsTests {
    private func spec(model: String? = nil, resume: String? = nil) -> HarnessLaunchSpec {
        HarnessLaunchSpec(
            model: model, resumeSessionID: resume, workspaceDirectory: "/work", capability: .editWorkspace,
            privateFolders: ["/nowhere/private"], systemPrompt: "SPOKEN PROMPT")
    }

    @Test("the argv is --acp, the model, then the restriction flags")
    func argv() {
        #expect(CopilotCLIHarness.launchArguments(spec(model: "gpt-5.6-sol")) == [
            "--acp", "--model", "gpt-5.6-sol", "--allow-tool=write", "--deny-tool=shell(rm)",
            "--deny-tool=read(/nowhere/private)", "--deny-tool=read(/nowhere/private/**)",
        ])
        #expect(CopilotCLIHarness.launchArguments(spec()).prefix(2) == ["--acp", "--allow-tool=write"])
    }

    /// Both travel over ACP instead (`session/load`, the first prompt), which
    /// `CopilotACPSessionTests` pins.
    @Test("neither the system prompt nor the session to resume is a launch argument")
    func promptAndResumeAreNotArguments() {
        let args = CopilotCLIHarness.launchArguments(spec(resume: "abc-123"))
        #expect(!args.contains("SPOKEN PROMPT"))
        #expect(!args.contains("abc-123"))
        #expect(!args.contains("--resume"))
    }

    @Test("known install locations win over PATH, and no install is nil")
    func resolveExecutable() {
        let onPath = CopilotCLIHarness.resolveCopilotExecutable(
            home: "/Users/x", searchPath: ["/a/bin", "/b/bin"], isExecutable: { $0 == "/b/bin/copilot" })
        #expect(onPath == "/b/bin/copilot")
        let both = CopilotCLIHarness.resolveCopilotExecutable(
            home: "/Users/x", searchPath: ["/b/bin"],
            isExecutable: { $0 == "/b/bin/copilot" || $0 == "/opt/homebrew/bin/copilot" })
        #expect(both == "/opt/homebrew/bin/copilot")
        #expect(CopilotCLIHarness.resolveCopilotExecutable(
            home: "/Users/x", searchPath: ["/a/bin"], isExecutable: { _ in false }) == nil)
    }

    @Test("the factory says what Copilot can do: everything but a system prompt of its own")
    func factoryCapabilities() {
        let factory = CopilotCLIHarnessFactory()
        #expect(factory.kind == .copilotCLI)
        #expect(factory.capabilities == HarnessCapabilities(
            resumesSessions: true, interrupts: true, promptsForApproval: true, streamsDeltas: true,
            reportsToolUse: true, acceptsSystemPrompt: false, emitsArtifacts: false))
    }
}

/// The process half of `CopilotCLIHarness`, against a stand-in: `/bin/sh`
/// answering each line it reads with a canned ACP line. No Copilot, no
/// sign-in, no network.
struct CopilotHarnessLifecycleTests {
    /// Answers `initialize`, `session/new` and one `session/prompt`, then
    /// sits on stdin the way a parked agent does.
    static let script = #"""
        read -r line; echo '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentCapabilities":{"loadSession":true}}}'
        read -r line; echo '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"stand-in"}}'
        read -r line
        case "$line" in *'These are instructions from natter'*'SYSTEM\n"'*'"hello"'*) word=heard;; *) word=garbled;; esac
        echo '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"stand-in","update":{"sessionUpdate":"agent_message_chunk","messageId":"m1","content":{"type":"text","text":"'$word'"}}}}'
        echo '{"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn"}}'
        cat > /dev/null
        """#

    private static func collect(
        _ harness: CopilotCLIHarness, until done: @escaping @Sendable ([String]) -> Bool, within seconds: Double
    ) async -> [String] {
        let collected = Mutex<[String]>([])
        let finished = Mutex(false)
        Task.detached {
            for await event in harness.events {
                let text: String
                switch event {
                case .ready(let session, _): text = "ready \(session)"
                case .delta(let delta): text = "delta \(delta)"
                case .blockDone: text = "blockDone"
                case .turnDone(let isError, _): text = "turnDone \(isError)"
                case .died(let reason): text = "died \(reason)"
                default: text = "other"
                }
                collected.withLock { $0.append(text) }
            }
            finished.withLock { $0 = true }
        }
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if done(collected.withLock { $0 }) || finished.withLock({ $0 }) { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return collected.withLock { $0 }
    }

    @Test("a turn runs end to end over the pipes: handshake, prompt with its system prompt, reply, turnDone")
    func turnOverPipes() async throws {
        let harness = try CopilotCLIHarness(
            standIn: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", Self.script], systemPrompt: "SYSTEM")
        defer { harness.shutdown() }
        // Sent before the session is open: it must wait, not be lost.
        harness.send("hello")
        let events = await Self.collect(harness, until: { $0.contains("turnDone false") }, within: 10)
        #expect(events == ["ready stand-in", "delta heard", "blockDone", "turnDone false"])
    }

    @Test("shutdown() finishes the event stream, with a .died describing the exit")
    func shutdownFinishesTheStream() async throws {
        let harness = try CopilotCLIHarness(standIn: URL(fileURLWithPath: "/bin/cat"))
        harness.shutdown()
        let events = await Self.collect(harness, until: { _ in false }, within: 5)
        #expect(events.last?.hasPrefix("died exit status ") == true)
    }

    @Test("a peer that refuses the handshake ends the session with the reason, then the stream finishes")
    func refusedHandshake() async throws {
        let script = #"read -r line; echo '{"jsonrpc":"2.0","id":1,"error":{"code":-32600,"message":"no thanks"}}'; cat > /dev/null"#
        let harness = try CopilotCLIHarness(standIn: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script])
        let events = await Self.collect(harness, until: { _ in false }, within: 5)
        #expect(events.first == "died copilot refused to start: no thanks")
        #expect(events.count == 2)
    }
}
