import Foundation
import NatterProtocol
import NatterSupport

/// The base spoken-conversation prompt. A compiled constant for now, exactly
/// as it was in SpeechChatCore before PR 2.2; it becomes one entry of an
/// editable `PromptLibrary` with #52/#53 (design doc §D.1, §"Editable system
/// prompt"), which is also when composition stops being the caller's job.
///
/// A reply is shown and spoken (ADR 0021, 2026-10-09): its prose is both, word
/// for word; a fenced block or a table is only shown; `<say>…</say>` is only
/// spoken, and the chat bubble leaves it out (`ReplySay`, NatterSpeech). Before
/// that date the prompt banned markdown, lists and code blocks outright.
///
/// The tag is never put inside a sentence (added 2026-10-10, from the independent
/// review of part B): both halves read a `<say>` only where it opens a line (ADR
/// decision 3, block-level in v1; part A's filter and `ReplySay`), so one inside a
/// sentence would be shown, and spoken, as the text it is.
public let voiceSystemPrompt = """
You are in a spoken voice conversation, and your reply is both shown as text \
and spoken aloud. Its prose is both, word for word, so write it to be heard: \
one to three short sentences, no emoji; light Markdown is fine. Put code, \
commands, SQL and command output in a fenced code block, and tabular data in a \
table. These are shown and never spoken, so keep each one a short snippet. \
Right after one, on its own line, add <say>…</say> telling the user in plain \
words what they are looking at; it is spoken and never shown. Never put it \
inside a sentence. Never read code aloud; say what it does.
"""

/// Appended for full-agent conversations: the reply is still spoken aloud,
/// so tool work must be narrated, never dumped.
public let voiceCodingAddendum = """
 You may use your tools to read, edit, and run code in the working directory. \
Before a stretch of tool work, say in one short sentence what you are about \
to do. Never read code, file contents, or command output aloud — if the user \
needs to see some, put a short excerpt in a fenced block with a <say> after \
it; otherwise refer to files by name and summarize outcomes in plain words. \
After finishing, give a one or two sentence summary of what changed and \
whether it worked. If something fails, say the essence of the error in one \
sentence, not the full text.
"""

/// Rolling tail of the subprocess's stderr, kept so a dying claude can say
/// WHY in the failure report instead of a bare exit status (a bundled app
/// launch died with "exit status 1" and no clue — the reason was on the
/// discarded stderr).
private final class TailBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        if data.count > 600 { data = data.suffix(600) }
        lock.unlock()
    }

    func snapshot() -> String {
        lock.lock()
        defer { lock.unlock() }
        return String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " | ") ?? ""
    }
}

/// A persistent `claude -p` process speaking stream-json over stdin/stdout.
/// One instance = one conversation; context carries across turns.
///
/// `@unchecked Sendable` is the plan's budgeted Agent site (§1.6: "one in
/// Agent (process session)"): `Process` and `Pipe` are not `Sendable`, they
/// are touched only by the control methods and by `launch`, and the engine's
/// pump holds the harness from a detached task. The two pieces of state the
/// Dispatch-owned reader threads touch are both lock-protected
/// (`LineSplitter`, `TailBuffer`) rather than relying on that annotation.
public final class ClaudeCLIHarness: AgentHarness, @unchecked Sendable {
    public let events: AsyncStream<HarnessEvent>
    private let eventsBuilder: AsyncStream<HarnessEvent>.Continuation
    private let process = Process()
    private let childStdin = ChildStdin()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()

    public init(_ spec: HarnessLaunchSpec) throws {
        (events, eventsBuilder) = AsyncStream<HarnessEvent>.makeStream()
        // Launch a concrete claude executable resolved from known-good
        // install locations first — never `env claude` through PATH, where a
        // stale npm install under a version manager's old node shadowed the
        // real installation (observed: nvm v23 bin held a pre-stream-json
        // claude while the current one lived in /opt/homebrew/bin).
        let claudeExecutable = ClaudeCLIHarness.resolveClaudeExecutable()
        if let claudeExecutable {
            process.executableURL = URL(fileURLWithPath: claudeExecutable)
            // Keep the executable's own directory first in the child PATH so
            // a launcher that shells out to `node` finds a matching one.
            let binDirectory = URL(fileURLWithPath: claudeExecutable).deletingLastPathComponent().path
            process.environment = ProcessEnvironment.inherited(prependingToPATH: binDirectory)
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.environment = ProcessEnvironment.inherited
        }
        process.arguments = ClaudeCLIHarness.launchArguments(
            spec, resolvedExecutable: claudeExecutable != nil
        )
        if let workspaceDirectory = spec.workspaceDirectory {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: workspaceDirectory, isDirectory: &isDirectory),
                  isDirectory.boolValue
            else {
                throw CLIError("workspace directory does not exist: \(workspaceDirectory)")
            }
            // Existing is not enough: macOS allows the stat above even when
            // TCC denies READ access to the folder (iCloud Drive, Documents,
            // Desktop, Downloads). claude inherits this app as its TCC
            // responsible process, so spawning it into such a directory kills
            // it seconds later with an opaque "An internal error occurred
            // (EPERM)" and no indication that permission was the problem.
            // Reading the directory here fails loudly instead — and, done
            // in-process, is also what raises the permission prompt at all.
            do {
                _ = try FileManager.default.contentsOfDirectory(atPath: workspaceDirectory)
            } catch {
                throw CLIError(
                    "workspace is not readable: \(workspaceDirectory) — "
                    + "grant access in System Settings > Privacy & Security > Files and Folders "
                    + "(\(error.localizedDescription))"
                )
            }
            process.currentDirectoryURL = URL(fileURLWithPath: workspaceDirectory)
        }
        try launch()
    }

    /// Spawns an arbitrary executable under the same pipe/stream plumbing.
    /// Internal and argument-composing-free: it exists so a test can watch the
    /// lifecycle (`events` finishing after `shutdown()`) against a stand-in
    /// like `/bin/cat` instead of a live, authenticated claude. No product
    /// code path and nothing the agent writes can reach it — `launchArguments`
    /// and `restrictionArguments` are not consulted, so it cannot be used to
    /// widen a capability.
    init(standIn executableURL: URL, arguments: [String] = []) throws {
        (events, eventsBuilder) = AsyncStream<HarnessEvent>.makeStream()
        process.executableURL = executableURL
        process.arguments = arguments
        try launch()
    }

    /// Pipes, the stdout line reader, the stderr tail and the termination
    /// handler — everything after the decision of what to spawn.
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
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            for line in splitter.push(data) {
                if let event = ClaudeCLIHarness.parse(line: line) { builder.yield(event) }
            }
        }
        process.terminationHandler = { process in
            let tail = stderrTail.snapshot()
            builder.yield(.died("exit status \(process.terminationStatus)\(tail.isEmpty ? "" : " — \(tail)")"))
            // Before PR 2.2 the stream was never finished, so every consumer's
            // `for await` task outlived the process it was reading. The
            // engine's pump is cancelled on stop, but a stream that finishes is
            // the contract `AgentHarness.shutdown()` documents.
            //
            // Finishing is deferred by one bounded hop (plan §3 2.2) rather
            // than done inline: the stdout handler runs on its own Dispatch
            // queue and can still be holding the exiting process's last line —
            // a `result` written immediately before exit — and a finished
            // continuation drops everything yielded after it. The ORDER of
            // that last line against `.died` is not guaranteed either way;
            // no consumer depends on it (the engine stops on `.died`).
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.2) {
                builder.finish()
            }
        }
        try process.run()
    }

    /// The claude executable, preferring canonical install locations over
    /// PATH (where stale installs can shadow the real one).
    public static func resolveClaudeExecutable() -> String? {
        let home = NSHomeDirectory()
        var candidates = [
            "/opt/homebrew/bin/claude",
            home + "/.claude/local/claude",
            home + "/.local/bin/claude",
            "/usr/local/bin/claude",
        ]
        candidates += ProcessEnvironment.searchPath.map { $0 + "/claude" }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// The subprocess argv for `spec`, in the order it has always been built
    /// (extracted from the initialiser in PR 2.2 so a test can pin it without
    /// spawning anything): `claude` first when we are going through
    /// `/usr/bin/env`, then `-p`, the model, the resume id, the restriction
    /// flags, and the fixed stream-json tail carrying the system prompt.
    static func launchArguments(_ spec: HarnessLaunchSpec, resolvedExecutable: Bool) -> [String] {
        var arguments: [String] = resolvedExecutable ? ["-p"] : ["claude", "-p"]
        if let model = spec.model {
            arguments += ["--model", model]
        }
        if let resumeSessionID = spec.resumeSessionID {
            arguments += ["--resume", resumeSessionID]
        }
        arguments += ClaudeCLIHarness.restrictionArguments(
            capability: spec.capability,
            privateFolders: spec.privateFolders,
            workspaceDirectory: spec.workspaceDirectory,
            displayMCPConfigPath: spec.displayMCPConfigPath
        )
        arguments += [
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--include-partial-messages",
            "--verbose",
            "--append-system-prompt",
            spec.systemPrompt,
        ]
        return arguments
    }

    /// Maps a capability level + private-folder list to claude launch flags.
    /// Enforcement is done by Claude Code's permission engine and the macOS
    /// Seatbelt sandbox, not by prompt instructions. All restriction flags
    /// live in this one function.
    /// `displayMCPConfigPath` is natter#202/ADR 0018's one addition: the
    /// `--mcp-config` file `DisplayChannel` wrote for this session's display
    /// socket. nil (the default) adds NO flags at all — the byte-identity
    /// guarantee `goldenPerCapability` pins — so every existing call site is
    /// unaffected until a caller opts in.
    public static func restrictionArguments(
        capability: CapabilityLevel,
        privateFolders: [String],
        workspaceDirectory: String?,
        displayMCPConfigPath: String? = nil
    ) -> [String] {
        // Route every permission ASK to this app instead of letting the CLI
        // auto-deny it (the dead-end this flow exists to fix). This is the
        // same wire the Agent SDK's canUseTool rides on — the CLI refuses to
        // accept both at once — but it is NOT in `claude --help`. If a future
        // CLI drops it, asks revert to today's silent auto-deny: a behavior
        // regression, not a crash.
        var arguments: [String] = ["--permission-prompt-tool", "stdio"]
        if let displayMCPConfigPath {
            // ADR 0018 decision 1 (natter#202): the display server rides its
            // own `--mcp-config`, never `--strict-mcp-config` — verified
            // against CLI 2.1.274, 2026-09-28: `--strict-mcp-config` drops
            // every one of the user's OWN MCP servers, an unasked behavior
            // change this flow does not want (ClaudeOneShot keeps its strict
            // flag; that is a different, single-purpose context).
            arguments += ["--mcp-config", displayMCPConfigPath]
        }
        // `allowedTools` is built once and emitted after the switch (rather
        // than each case emitting its own `--allowedTools`) so folding in
        // the display server is one line instead of three — see the append
        // below.
        var allowedTools: [String] = []
        switch capability {
        case .readOnly:
            // Nothing is pre-granted: every permission-needing tool call
            // reaches the user as an approval prompt.
            break
        case .editWorkspace:
            // Auto-approve file edits inside the working directory only;
            // shell/web still denied.
            arguments += ["--permission-mode", "acceptEdits"]
        case .fullAgent:
            // Shell commands run inside the macOS Seatbelt sandbox: write
            // scope is the working directory + session temp dir, and
            // allowUnsandboxedCommands:false forbids escaping to an
            // unsandboxed shell. Destructive rm is belt-and-braces denied.
            arguments += ["--permission-mode", "acceptEdits"]
            allowedTools = ["Bash", "Read", "Edit", "Write", "Glob", "Grep"]
        }
        if displayMCPConfigPath != nil {
            // The SERVER-level form — `mcp__natter-display`, no per-tool
            // suffix — suppresses `can_use_tool` for every tool that server
            // exposes. Verified against CLI 2.1.274, 2026-09-28: a stub MCP
            // server driven through a real `claude` subprocess showed all
            // three allow-rule forms (server-level, exact tool name, `*`)
            // suppress the ask, a negative control with none of them still
            // asks, a repeated `--allowedTools` flag is additive, and
            // `--mcp-config`'s `env` reaches the server — the server-level
            // form is used here because ADR 0018 decision 5 wants every tool
            // this ONE server ever serves off the approval path, not a list
            // that has to grow with each new tool. Without
            // `--strict-mcp-config`, the user's own MCP servers stayed
            // loaded alongside it, and `tools/list` ran at startup, before
            // `system/init` — both load-bearing for `NatterDisplay`'s design
            // (see its README). ADR 0018 records the method; the request
            // side of the capture is `Tests/NatterDisplayTests/Fixtures/`,
            // the CLI's own stream-json side is
            // `Tests/NatterAgentTests/Fixtures/stream-json/` (pinned by
            // `ClaudeCLIHarnessParseTests.mcpToolUseParsesAsOrdinaryToolActivity`).
            // INV-DISPLAY: the allow-rule half of "display tool calls never
            // reach can_use_tool" — see docs/invariants/INV-DISPLAY-no-approval-reach.md.
            allowedTools.append("mcp__\(DisplayMCP.serverName)")
        }
        if !allowedTools.isEmpty {
            arguments += ["--allowedTools", allowedTools.joined(separator: ",")]
        }
        if capability == .fullAgent {
            arguments += ["--disallowedTools", "Bash(rm -rf *)"]
        }

        // Private folders: denied for reading at every level. A workspace
        // located inside a private folder wins — that folder is skipped so
        // the conversation isn't locked out of its own files. Computed by
        // `ReadScope.denyPaths` (NatterProtocol) since natter#205, so natter's
        // own reads for the display deny exactly these paths too.
        let denyPaths = ReadScope.denyPaths(
            privateFolders: privateFolders, workspaceDirectory: workspaceDirectory)

        var settings: [String: Any] = [:]
        if !denyPaths.isEmpty {
            // "Read(//abs/path/**)" — the double slash marks an absolute
            // pattern in Claude Code's permission-rule syntax. Both the exact
            // path and its subtree are denied so single files (~/.zsh_history)
            // are covered too.
            settings["permissions"] = ["deny": denyPaths.flatMap { ["Read(/\($0))", "Read(/\($0)/**)"] }]
        }
        if capability == .fullAgent {
            var sandbox: [String: Any] = ["enabled": true, "allowUnsandboxedCommands": false]
            if !denyPaths.isEmpty {
                sandbox["filesystem"] = ["denyRead": denyPaths]
            }
            settings["sandbox"] = sandbox
        }
        if !settings.isEmpty,
           let data = try? JSONSerialization.data(withJSONObject: settings),
           let json = String(data: data, encoding: .utf8) {
            arguments += ["--settings", json]
        }
        return arguments
    }

    /// One stream-json line to the event it carries, or nil for a line we
    /// do not act on. Pure, so recorded lines can be fed in by a test and a
    /// scripted harness can share the production decoder; a line carries at
    /// most one event.
    public static func parse(line: Data) -> HarnessEvent? {
        guard !line.isEmpty,
              let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = json["type"] as? String
        else { return nil }
        switch type {
        case "system":
            if json["subtype"] as? String == "init", let session = json["session_id"] as? String {
                return .ready(session: session, model: json["model"] as? String)
            }
        case "stream_event":
            guard let event = json["event"] as? [String: Any] else { break }
            switch event["type"] as? String {
            case "content_block_delta":
                if let delta = event["delta"] as? [String: Any],
                   delta["type"] as? String == "text_delta",
                   let text = delta["text"] as? String {
                    return .delta(text)
                }
            case "content_block_stop":
                // A text block can end mid-turn (e.g. before tool use); flush
                // so its trailing sentence gets spoken without waiting for
                // the whole turn.
                return .blockDone
            default:
                // `content_block_start` of a tool_use block is NOT the tool
                // line any more (natter#167): its `input` is always `{}`,
                // because the input streams afterwards as `input_json_delta`.
                // The `assistant` case below carries it whole.
                break
            }
        case "assistant":
            return toolUse(inAssistant: json)
        case "control_request":
            guard let request = json["request"] as? [String: Any],
                  request["subtype"] as? String == "can_use_tool",
                  let requestID = json["request_id"] as? String,
                  let toolName = request["tool_name"] as? String
            else { break }
            let input = request["input"] as? [String: Any] ?? [:]
            let argument = ClaudePermissionRequest.rawArgument(input: input, toolName: toolName)
            return .permissionAsk(PermissionAsk(
                requestID: requestID,
                toolName: toolName,
                displayName: request["display_name"] as? String ?? toolName,
                inputSummary: ClaudePermissionRequest.summarize(
                    description: request["description"] as? String,
                    input: input
                ),
                rawArgument: argument.text,
                rawArgumentIsStructured: argument.isStructured
            ))
        case "control_cancel_request":
            if let requestID = json["request_id"] as? String {
                return .permissionCancelled(requestID: requestID)
            }
        case "result":
            return .turnDone(
                isError: json["is_error"] as? Bool ?? false,
                message: json["result"] as? String
            )
        default:
            break
        }
        return nil
    }

    /// The tool call an `assistant` line carries, with its complete input.
    ///
    /// Established against CLI 2.1.267 on 2026-09-24 (a captured
    /// `--include-partial-messages` stream, the call denied, nothing run):
    /// the CLI writes one `assistant` line per content block, and a tool_use
    /// block's line carries the finished `input`. It arrives after the
    /// block's last `input_json_delta` and before both its
    /// `content_block_stop` and the `can_use_tool` request for the same call,
    /// whose `input` was the identical object. So the line still lands
    /// between the two halves of a split reply and above the approval
    /// notices. The fixture `assistant-tool-use.json` is that capture's line.
    ///
    /// A line with `parent_tool_use_id` set is a subagent's own call, and is
    /// skipped so this change adds no rows the transcript did not have.
    /// Whether the CLI ever streamed a subagent's `content_block_start` (the
    /// old source) was not checked, so "did not have" is a hypothesis; the
    /// capture had no subagent.
    ///
    /// The first tool_use block only, because `parse` yields at most one
    /// event per line and the capture put one block on each line. A CLI that
    /// batched blocks onto one line would lose the later calls' lines here
    /// (not their approvals, which arrive as their own requests).
    private static func toolUse(inAssistant json: [String: Any]) -> HarnessEvent? {
        guard json["parent_tool_use_id"] as? String == nil,
              let message = json["message"] as? [String: Any],
              let content = message["content"] as? [[String: Any]],
              let block = content.first(where: { $0["type"] as? String == "tool_use" }),
              let name = block["name"] as? String
        else { return nil }
        let input = block["input"] as? [String: Any] ?? [:]
        let argument = ClaudePermissionRequest.rawArgument(input: input, toolName: name)
        return .toolUse(
            name: name, rawArgument: argument.text, rawArgumentIsStructured: argument.isStructured,
            fileEdit: ClaudeFileEdit.fileEdit(
                id: block["id"] as? String, toolName: name, input: input))
    }

    public func send(_ text: String, notes: [String]) {
        guard let line = Self.userMessageLine(text, notes: notes) else { return }
        write(line: line)
    }

    /// One stream-json `user` line, without its newline: each of natter's
    /// `notes` as its own text block ending in a newline, then the user's
    /// words, unchanged, as the last block (natter#211). Keys sorted, so the
    /// bytes are stable for a golden.
    ///
    /// The CLI keeps the blocks apart in its transcript, but the model reads
    /// them joined with nothing between: verified against CLI 2.1.277 on
    /// 2026-10-03. Blocks "alpha" and "beta…" came back as "alphabeta" from
    /// both haiku and sonnet; with "alpha\n" they came back on two lines. Hence
    /// the newline.
    static func userMessageLine(_ text: String, notes: [String]) -> Data? {
        let blocks = (notes.map { $0 + "\n" } + [text]).map { ["type": "text", "text": $0] }
        let object: [String: Any] = [
            "type": "user",
            "message": ["role": "user", "content": blocks],
        ]
        return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// Answers a parked `can_use_tool` request. `allow` lets the tool run in
    /// the same turn; a denial hands `message` to the model as the tool
    /// result, which it acknowledges and continues from. Responding to an
    /// id the CLI already withdrew is a harmless no-op on its side.
    public func respond(permission requestID: String, allow: Bool, message: String? = nil) {
        var decision: [String: Any] = ["behavior": allow ? "allow" : "deny"]
        if !allow { decision["message"] = message ?? "The user denied this tool." }
        write([
            "type": "control_response",
            "response": [
                "subtype": "success",
                "request_id": requestID,
                "response": decision,
            ],
        ])
    }

    /// Asks Claude to stop generating the current turn (used on barge-in).
    ///
    /// The ack comes back as a `turnDone isError=true` for the cancelled turn,
    /// and swallowing it is the consumer's business today: the accounting
    /// stayed in `ChatEngine.pendingInterruptAcks` through PR 2.2 because the
    /// swallow is visible in the flight recorder as two lines — `clde turnDone
    /// err=true` then `interrupt ack consumed` — and the probes read them. It
    /// moves in here when `HarnessEvent` gains `turnDone(.interrupted)` and the
    /// conversation owns the trace line (plan §1.6, design doc §D.1).
    public func interrupt() {
        write([
            "type": "control_request",
            "request_id": UUID().uuidString,
            "request": ["subtype": "interrupt"],
        ])
    }

    private func write(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        write(line: data)
    }

    /// A line the child can no longer read is dropped: it exited (EPIPE), or
    /// `shutdown()` closed its stdin. Writes are fire-and-forget by the
    /// `AgentHarness` contract, and the exit reaches the engine as `.died`
    /// from the termination handler in `launch()` (ADR 0020).
    private func write(line data: Data) {
        try? childStdin.write(data)
        try? childStdin.write(Data([0x0A]))
    }

    /// Synchronous, because the engine calls it from `stopInternal()`, which
    /// has no awaits (G3). `events` finishes from the termination handler a
    /// moment later — see `launch()`.
    public func shutdown() {
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        childStdin.close()
        process.terminate()
    }
}

/// Spawns `ClaudeCLIHarness` sessions. The capability row is what the CLI
/// invocation in `launchArguments` actually asks for, verified against that
/// function: resume, interrupt, stdio approval prompts, partial messages,
/// tool_use blocks and `--append-system-prompt` are all in it; there is no
/// artifact tool yet.
public struct ClaudeCLIHarnessFactory: AgentHarnessFactory {
    public init() {}

    public var kind: HarnessKind { .claudeCLI }

    public var capabilities: HarnessCapabilities {
        HarnessCapabilities(
            resumesSessions: true,
            interrupts: true,
            promptsForApproval: true,
            streamsDeltas: true,
            reportsToolUse: true,
            acceptsSystemPrompt: true,
            emitsArtifacts: false
        )
    }

    public func launch(_ spec: HarnessLaunchSpec) throws -> any AgentHarness {
        try ClaudeCLIHarness(spec)
    }
}
