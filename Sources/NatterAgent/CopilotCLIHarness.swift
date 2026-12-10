import Foundation
import NatterProtocol
import NatterSupport
import Synchronization

/// A persistent `copilot --acp` process: GitHub Copilot CLI as the agent
/// behind a conversation, speaking the Agent Client Protocol over stdin and
/// stdout (ADR 0023). One instance = one conversation.
///
/// The protocol is `CopilotACPSession`'s, a value with no process in it; this
/// class is the process, the pipes and the lock around that value. A line from
/// Copilot and a control call from the engine arrive on different threads, and
/// each is one step of the session: the step, the lines it writes and the
/// events it yields all happen under the lock, so both stay in the order the
/// session produced them.
///
/// `@unchecked Sendable` for the reason `ClaudeCLIHarness` is: `Process` and
/// `Pipe` are not `Sendable`, and they are touched only by `launch` and
/// `shutdown`.
public final class CopilotCLIHarness: AgentHarness, @unchecked Sendable {
    public let events: AsyncStream<HarnessEvent>
    private let eventsBuilder: AsyncStream<HarnessEvent>.Continuation
    private let process = Process()
    private let childStdin = ChildStdin()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let session: Mutex<CopilotACPSession>

    public init(_ spec: HarnessLaunchSpec) throws {
        (events, eventsBuilder) = AsyncStream<HarnessEvent>.makeStream()
        guard let executable = CopilotCLIHarness.resolveCopilotExecutable() else {
            throw CLIError(
                "GitHub Copilot CLI is not installed: no `copilot` in the usual places or on PATH "
                + "(install it with `npm install -g @github/copilot`, then run `copilot login`)")
        }
        // ACP's `cwd` must be absolute, and it is the directory an ask's
        // relative paths are read against, so the default is resolved here.
        let workspace = spec.workspaceDirectory ?? FileManager.default.currentDirectoryPath
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: workspace, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            throw CLIError("workspace directory does not exist: \(workspace)")
        }
        // The same in-process read `ClaudeCLIHarness` does, for the same
        // reason: a folder TCC keeps from this app fails loudly here.
        do {
            _ = try FileManager.default.contentsOfDirectory(atPath: workspace)
        } catch {
            throw CLIError(
                "workspace is not readable: \(workspace) — "
                + "grant access in System Settings > Privacy & Security > Files and Folders "
                + "(\(error.localizedDescription))"
            )
        }
        session = Mutex(CopilotACPSession(
            workspaceDirectory: URL(fileURLWithPath: workspace).standardizedFileURL.path,
            resumeSessionID: spec.resumeSessionID,
            model: spec.model,
            systemPrompt: spec.systemPrompt,
            privateFolders: spec.privateFolders))
        process.executableURL = URL(fileURLWithPath: executable)
        // The npm launcher is a `#!/usr/bin/env node` script: its own
        // directory first on PATH is where the matching `node` is.
        process.environment = ProcessEnvironment.inherited(
            prependingToPATH: URL(fileURLWithPath: executable).deletingLastPathComponent().path)
        process.arguments = CopilotCLIHarness.launchArguments(spec)
        process.currentDirectoryURL = URL(fileURLWithPath: workspace)
        try launch()
    }

    /// Spawns an arbitrary executable under the same plumbing, with a session
    /// that has no private folders and no workspace of its own. For lifecycle
    /// tests against a stand-in, as `ClaudeCLIHarness.init(standIn:)` is:
    /// `launchArguments` is not consulted, so it cannot widen anything.
    init(standIn executableURL: URL, arguments: [String] = [], systemPrompt: String = "") throws {
        (events, eventsBuilder) = AsyncStream<HarnessEvent>.makeStream()
        session = Mutex(CopilotACPSession(
            workspaceDirectory: FileManager.default.currentDirectoryPath,
            resumeSessionID: nil, model: nil, systemPrompt: systemPrompt, privateFolders: []))
        process.executableURL = executableURL
        process.arguments = arguments
        try launch()
    }

    private func launch() throws {
        process.standardInput = childStdin.pipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        let stderrTail = TailBuffer()
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            stderrTail.append(data)
        }

        let splitter = LineSplitter()
        let builder = eventsBuilder
        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let self else { return }
            for line in splitter.push(data) {
                self.step { $0.receive(line: line) }
            }
        }
        process.terminationHandler = { process in
            let tail = stderrTail.snapshot()
            builder.yield(.died("exit status \(process.terminationStatus)\(tail.isEmpty ? "" : " — \(tail)")"))
            // Deferred by one bounded hop, as in `ClaudeCLIHarness.launch()`:
            // the stdout handler may still hold the exiting process's last line.
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.2) {
                builder.finish()
            }
        }
        try process.run()
        let opening = session.withLock { $0.start() }
        for line in opening { write(line: line) }
    }

    /// One step of the session, with its lines written and its events yielded
    /// before the lock is released.
    ///
    /// A write can block while the pipe is full. Copilot reads its stdin as
    /// lines arrive and the largest line is one prompt, far under a pipe's
    /// buffer, so this has not been made asynchronous.
    private func step(_ body: (inout CopilotACPSession) -> CopilotACPSession.Output) {
        let fatal: String? = session.withLock { session in
            let output = body(&session)
            for line in output.lines { write(line: line) }
            for event in output.events { eventsBuilder.yield(event) }
            return output.fatal
        }
        guard let fatal else { return }
        // A session that cannot open is over. The reason goes out first, so
        // the engine reports it and not the exit status that follows.
        eventsBuilder.yield(.died(fatal))
        shutdown()
    }

    /// A line the child can no longer read is dropped, as `ClaudeCLIHarness`
    /// drops one (ADR 0020): the exit reaches the engine as `.died`.
    private func write(line data: Data) {
        try? childStdin.write(data)
        try? childStdin.write(Data([0x0A]))
    }

    // MARK: - AgentHarness

    public func send(_ text: String, notes: [String]) {
        step { $0.send(text, notes: notes) }
    }

    /// `message` is not used: ACP's answer to a permission request is one of
    /// the options Copilot offered, and none carries text. A rejected call
    /// ends Copilot's turn (captured 2026-12-02), where Claude hands the
    /// message to the model and goes on.
    public func respond(permission requestID: String, allow: Bool, message: String? = nil) {
        step { $0.answer(ask: requestID, allow: allow) }
    }

    public func interrupt() {
        step { $0.interrupt() }
    }

    public func shutdown() {
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        childStdin.close()
        if process.isRunning { process.terminate() }
    }

    // MARK: - launch

    /// The `copilot` executable, preferring known install locations over PATH,
    /// as `resolveClaudeExecutable` does and for the same reason: an app
    /// launched from the Dock has a PATH with no version manager's directory
    /// on it. nil when there is none.
    public static func resolveCopilotExecutable(
        home: String = NSHomeDirectory(),
        searchPath: [String] = ProcessEnvironment.searchPath,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> String? {
        var candidates = [
            "/opt/homebrew/bin/copilot",
            home + "/.local/bin/copilot",
            "/usr/local/bin/copilot",
        ]
        candidates += searchPath.map { $0 + "/copilot" }
        return candidates.first(where: isExecutable)
    }

    /// The subprocess argv for `spec`: `--acp`, the model, then the
    /// restriction flags. The system prompt and the session to resume are not
    /// here: ACP has no launch flag for either, and `CopilotACPSession` sends
    /// them (`session/load`, and the first prompt's first block).
    static func launchArguments(_ spec: HarnessLaunchSpec) -> [String] {
        var arguments = ["--acp"]
        if let model = spec.model {
            arguments += ["--model", model]
        }
        arguments += restrictionArguments(
            capability: spec.capability,
            privateFolders: spec.privateFolders,
            workspaceDirectory: spec.workspaceDirectory,
            displayMCPConfigPath: spec.displayMCPConfigPath)
        return arguments
    }

    /// Maps a capability level + private-folder list to `copilot` launch
    /// flags. All of Copilot's restriction flags live in this one function, as
    /// Claude's do in `ClaudeCLIHarness.restrictionArguments`.
    ///
    /// Nothing here turns asking off. Without a rule a tool call that needs
    /// permission (an edit, a shell command that is not read-only, a path
    /// outside the workspace, a URL, an MCP tool) reaches natter as a
    /// `session/request_permission`, and each `--allow-tool` below removes
    /// exactly one kind from that. Verified against CLI 1.0.119 on 2026-12-02:
    /// `--allow-tool` and `--deny-tool` both apply in `--acp` mode.
    ///
    /// **No level allows the shell.** Claude's `.fullAgent` runs shell commands
    /// unasked inside the OS sandbox, with the private folders denied to it.
    /// Copilot has a sandbox too (`--sandbox`), but its policy is a settings
    /// file and not a flag, and under it the display's MCP server did not
    /// start (probed the same day). Until that is worked out, `.fullAgent`
    /// under Copilot is `.editWorkspace` plus what the user approves by voice:
    /// narrower than the name, never wider (ADR 0023 decision 5).
    static let deniedShellRule = "shell(rm)"

    public static func restrictionArguments(
        capability: CapabilityLevel,
        privateFolders: [String],
        workspaceDirectory: String?,
        displayMCPConfigPath: String? = nil
    ) -> [String] {
        var arguments: [String] = []
        if let displayMCPConfigPath {
            // The file `DisplayChannel` writes for `claude --mcp-config` is the
            // shape Copilot reads too (a top-level `mcpServers`), and it adds
            // to the user's own servers rather than replacing them.
            arguments += ["--additional-mcp-config", "@" + displayMCPConfigPath]
            // The server-level rule: every tool of this one server, and of no
            // other, runs without an ask.
            // INV-DISPLAY: see docs/invariants/INV-DISPLAY-no-approval-reach.md.
            arguments.append("--allow-tool=\(DisplayMCP.serverName)")
        }
        switch capability {
        case .readOnly:
            // Nothing is pre-granted.
            break
        case .editWorkspace, .fullAgent:
            // File edits run unasked. A write outside the workspace is still
            // asked about: that is Copilot's path check, which this rule does
            // not touch.
            arguments.append("--allow-tool=write")
        }
        // `rm` is refused outright, at every level, where Claude is passed
        // `Bash(rm -rf *)` (owner decision, 2026-12-02; ADR 0023 decision 5).
        // Wider than Claude's rule because Copilot's shell rules match the
        // program and not its arguments: probed against CLI 1.0.119 that day,
        // `shell(rm -rf)` matched nothing (`rm -rf junk` was asked, and ran
        // when allowed), while `shell(rm)` refused `rm single.txt` and
        // `ls junk && rm -rf junk` alike, with no ask. Belt and braces, as
        // for Claude: it does not stop `find -delete` or a file tool.
        arguments.append("--deny-tool=\(deniedShellRule)")
        // Private folders: denied to Copilot's file tools at every level, the
        // exact path and its subtree, from the same list Claude's rules are
        // built from. A shell command is not covered by a `read(path)` rule;
        // `CopilotACPSession` refuses the path ask Copilot raises for one.
        for path in ReadScope.denyPaths(privateFolders: privateFolders, workspaceDirectory: workspaceDirectory) {
            arguments.append("--deny-tool=read(\(path))")
            arguments.append("--deny-tool=read(\(path)/**)")
        }
        return arguments
    }
}

/// Spawns `CopilotCLIHarness` sessions. The capability row is what the
/// captures of 2026-12-02 showed (CLI 1.0.119): `session/load` resumes,
/// `session/cancel` interrupts, asks arrive as `session/request_permission`,
/// text streams as chunks and tool calls are reported. There is no system
/// prompt to append to: it rides the first prompt instead.
public struct CopilotCLIHarnessFactory: AgentHarnessFactory {
    public init() {}

    public var kind: HarnessKind { .copilotCLI }

    public var capabilities: HarnessCapabilities {
        HarnessCapabilities(
            resumesSessions: true,
            interrupts: true,
            promptsForApproval: true,
            streamsDeltas: true,
            reportsToolUse: true,
            acceptsSystemPrompt: false,
            emitsArtifacts: false
        )
    }

    public func launch(_ spec: HarnessLaunchSpec) throws -> any AgentHarness {
        try CopilotCLIHarness(spec)
    }
}
