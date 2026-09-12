import Foundation
import NatterAgent

let voiceSystemPrompt = """
You are in a spoken voice conversation. Reply in one to three short sentences \
of plain conversational text. No markdown, no lists, no code blocks, no emoji.
"""

/// Appended for full-agent conversations: the reply is still spoken aloud,
/// so tool work must be narrated, never dumped.
let voiceCodingAddendum = """
 You may use your tools to read, edit, and run code in the working directory. \
Before a stretch of tool work, say in one short sentence what you are about \
to do. Never read code, file contents, or command output aloud — refer to \
files by name and summarize outcomes in plain words. After finishing, give a \
one or two sentence summary of what changed and whether it worked. If \
something fails, say the essence of the error in one sentence, not the full \
text.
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
/// Conforms to the provisional `AgentHarness` (PR 0.6) with its own
/// `StreamEvent` as the event type; PR 2.2 turns it into `ClaudeCLIHarness`.
/// `@unchecked Sendable` is the plan's budgeted Agent site (§1.6: "one in
/// Agent (process session)"): `Process`/`Pipe` are not `Sendable`, and the
/// engine's pump holds the harness from a detached task.
final class ClaudeStream: AgentHarness, @unchecked Sendable {
    enum StreamEvent {
        /// The session's init event. `model` is what the CLI actually
        /// resolved the launch argument to — the only way to learn what an
        /// alias like "sonnet" means today.
        case ready(session: String, model: String?)
        case delta(String)
        case blockDone
        case toolUse(name: String)
        /// A tool needs the user's permission. The subprocess PARKS the turn
        /// until `respond(permission:...)` answers — verified: an ask held
        /// for 20s then allowed still ran the tool in the same turn.
        case permissionAsk(PermissionAsk)
        /// The CLI withdrew a pending ask (its turn was interrupted).
        case permissionCancelled(requestID: String)
        case turnDone(isError: Bool, message: String?)
        case died(String)
    }

    let events: AsyncStream<StreamEvent>
    private let eventsBuilder: AsyncStream<StreamEvent>.Continuation
    private let process = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()

    init(
        model: String? = nil,
        resumeSessionID: String? = nil,
        workspaceDirectory: String? = nil,
        capability: CapabilityLevel = .readOnly,
        privateFolders: [String] = ChatConfig.defaultPrivateFolders
    ) throws {
        (events, eventsBuilder) = AsyncStream<StreamEvent>.makeStream()
        // Launch a concrete claude executable resolved from known-good
        // install locations first — never `env claude` through PATH, where a
        // stale npm install under a version manager's old node shadowed the
        // real installation (observed: nvm v23 bin held a pre-stream-json
        // claude while the current one lived in /opt/homebrew/bin).
        var environment = ProcessInfo.processInfo.environment
        var arguments: [String]
        if let claudeExecutable = ClaudeStream.resolveClaudeExecutable() {
            process.executableURL = URL(fileURLWithPath: claudeExecutable)
            arguments = ["-p"]
            // Keep the executable's own directory first in the child PATH so
            // a launcher that shells out to `node` finds a matching one.
            let binDirectory = URL(fileURLWithPath: claudeExecutable).deletingLastPathComponent().path
            environment["PATH"] = binDirectory + ":" + (environment["PATH"] ?? "")
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            arguments = ["claude", "-p"]
        }
        process.environment = environment
        if let model {
            arguments += ["--model", model]
        }
        if let resumeSessionID {
            arguments += ["--resume", resumeSessionID]
        }
        arguments += ClaudeStream.restrictionArguments(
            capability: capability,
            privateFolders: privateFolders,
            workspaceDirectory: workspaceDirectory
        )
        arguments += [
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--include-partial-messages",
            "--verbose",
            "--append-system-prompt",
            capability == .fullAgent ? voiceSystemPrompt + voiceCodingAddendum : voiceSystemPrompt,
        ]
        process.arguments = arguments
        if let workspaceDirectory {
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
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        let stderrTail = TailBuffer()
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            stderrTail.append(data)
        }

        var buffer = Data()
        let builder = eventsBuilder
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            buffer.append(data)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<newline])
                buffer = Data(buffer[buffer.index(after: newline)...])
                ClaudeStream.parse(line: line, into: builder)
            }
        }
        process.terminationHandler = { process in
            let tail = stderrTail.snapshot()
            builder.yield(.died("exit status \(process.terminationStatus)\(tail.isEmpty ? "" : " — \(tail)")"))
        }
        try process.run()
    }

    /// The claude executable, preferring canonical install locations over
    /// PATH (where stale installs can shadow the real one).
    static func resolveClaudeExecutable() -> String? {
        let home = NSHomeDirectory()
        var candidates = [
            "/opt/homebrew/bin/claude",
            home + "/.claude/local/claude",
            home + "/.local/bin/claude",
            "/usr/local/bin/claude",
        ]
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        candidates += path.split(separator: ":").map { String($0) + "/claude" }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Maps a capability level + private-folder list to claude launch flags.
    /// Enforcement is done by Claude Code's permission engine and the macOS
    /// Seatbelt sandbox, not by prompt instructions. All restriction flags
    /// live in this one function.
    static func restrictionArguments(
        capability: CapabilityLevel,
        privateFolders: [String],
        workspaceDirectory: String?
    ) -> [String] {
        // Route every permission ASK to this app instead of letting the CLI
        // auto-deny it (the dead-end this flow exists to fix). This is the
        // same wire the Agent SDK's canUseTool rides on — the CLI refuses to
        // accept both at once — but it is NOT in `claude --help`. If a future
        // CLI drops it, asks revert to today's silent auto-deny: a behavior
        // regression, not a crash.
        var arguments: [String] = ["--permission-prompt-tool", "stdio"]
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
            arguments += [
                "--permission-mode", "acceptEdits",
                "--allowedTools", "Bash,Read,Edit,Write,Glob,Grep",
                "--disallowedTools", "Bash(rm -rf *)",
            ]
        }

        // Private folders: denied for reading at every level. A workspace
        // located inside a private folder wins — that folder is skipped so
        // the conversation isn't locked out of its own files.
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let workspace = workspaceDirectory.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        var denyPaths: [String] = []
        for folder in privateFolders {
            var path = folder.hasPrefix("~") ? home + folder.dropFirst() : folder
            path = URL(fileURLWithPath: path).standardizedFileURL.path
            if let workspace, workspace == path || workspace.hasPrefix(path + "/") { continue }
            denyPaths.append(path)
        }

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

    private static func parse(line: Data, into builder: AsyncStream<StreamEvent>.Continuation) {
        if let event = parse(line: line) { builder.yield(event) }
    }

    /// One stream-json line to the event it carries, or nil for a line we
    /// do not act on. Pure and internal so recorded lines can be fed in by
    /// a test; a line carries at most one event.
    static func parse(line: Data) -> StreamEvent? {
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
            case "content_block_start":
                if let block = event["content_block"] as? [String: Any],
                   block["type"] as? String == "tool_use",
                   let name = block["name"] as? String {
                    return .toolUse(name: name)
                }
            default:
                break
            }
        case "control_request":
            guard let request = json["request"] as? [String: Any],
                  request["subtype"] as? String == "can_use_tool",
                  let requestID = json["request_id"] as? String,
                  let toolName = request["tool_name"] as? String
            else { break }
            let input = request["input"] as? [String: Any] ?? [:]
            let argument = PermissionAsk.rawArgument(input: input)
            return .permissionAsk(PermissionAsk(
                requestID: requestID,
                toolName: toolName,
                displayName: request["display_name"] as? String ?? toolName,
                inputSummary: PermissionAsk.summarize(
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

    func send(_ text: String) {
        write([
            "type": "user",
            "message": ["role": "user", "content": [["type": "text", "text": text]]],
        ])
    }

    /// Answers a parked `can_use_tool` request. `allow` lets the tool run in
    /// the same turn; a denial hands `message` to the model as the tool
    /// result, which it acknowledges and continues from. Responding to an
    /// id the CLI already withdrew is a harmless no-op on its side.
    func respond(permission requestID: String, allow: Bool, message: String? = nil) {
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
    func interrupt() {
        write([
            "type": "control_request",
            "request_id": UUID().uuidString,
            "request": ["subtype": "interrupt"],
        ])
    }

    private func write(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        stdinPipe.fileHandleForWriting.write(data)
        stdinPipe.fileHandleForWriting.write(Data([0x0A]))
    }

    func shutdown() {
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        try? stdinPipe.fileHandleForWriting.close()
        process.terminate()
    }
}
