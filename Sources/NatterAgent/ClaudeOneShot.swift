import Foundation
import NatterSupport

/// `OneShotModel` over a short-lived `claude -p --output-format json` process:
/// the invocation `ChatTitler` has always used, moved out of it in PR 2.3 so a
/// second caller (a summariser, a back-reference resolver) does not have to
/// copy a process spawn to get one answer.
///
/// Cost is NOT the few hundred tokens the prompt suggests: the CLI prepends its
/// own ~22k-token system preamble, most of which prompt caching then reads back
/// on later calls. Measured through the titler: ~$0.047 for the first call of an
/// hour, ~$0.015 for each one after it. That is the price of going through the
/// CLI rather than the API (no API key in this app), and it is why a one-shot is
/// something to ask once per chat and not once per turn.
public struct ClaudeOneShot: OneShotModel {
    /// Why a call returned nothing usable. `ChatTitler` discards these (a
    /// missing name is not worth telling the user about); a caller that wants
    /// to retry or explain can read them.
    public enum Failure: Error, CustomStringConvertible {
        case claudeNotFound
        case launchFailed(String)
        /// Non-zero exit, which includes the watchdog's `terminate()`.
        case exited(Int32)
        case unreadableOutput
        /// The CLI answered with `is_error`, or without a `result` string.
        case modelError

        public var description: String {
            switch self {
            case .claudeNotFound: return "no claude executable found"
            case .launchFailed(let why): return "could not launch claude: \(why)"
            case .exited(let status): return "claude exited with status \(status)"
            case .unreadableOutput: return "claude's output was not UTF-8"
            case .modelError: return "claude reported an error or no result"
            }
        }
    }

    /// Pinned by the caller, deliberately, rather than following a per-chat
    /// model picker: a chat set to an expensive model should not pay that rate
    /// for a side question, and pinning keeps quality from varying call to
    /// call. `--model` is not optional — headless `claude -p` otherwise
    /// inherits the user's configured default (fable-5 on this machine), which
    /// is the opposite of cheap.
    public let model: String

    /// A wedged one-shot must not outlive the moment it was useful.
    public let timeoutSeconds: TimeInterval

    /// Belt and braces. The prompt asks a question, but the text it carries is
    /// not fully trusted (a full-agent reply can quote file contents), so
    /// nothing is left reachable to act on.
    public let disallowedTools: String

    /// Runs in place of the resolved `claude` when set; nil in production.
    private let standIn: URL?

    public init(
        model: String,
        timeoutSeconds: TimeInterval = 20,
        disallowedTools: String =
            "Bash,Read,Edit,Write,Glob,Grep,WebFetch,WebSearch,Task,TodoWrite,NotebookEdit"
    ) {
        self.model = model
        self.timeoutSeconds = timeoutSeconds
        self.disallowedTools = disallowedTools
        standIn = nil
    }

    /// Runs `executable` in place of `claude`, with the same pipes and
    /// watchdog; it is handed the usual flags and may ignore them. Internal:
    /// exists so a test can drive the pipe plumbing against a script,
    /// mirroring `ClaudeCLIHarness.init(standIn:arguments:)`. No product code
    /// path can reach it.
    init(standIn executable: URL, timeoutSeconds: TimeInterval = 20) {
        model = "stand-in"
        self.timeoutSeconds = timeoutSeconds
        disallowedTools = ""
        standIn = executable
    }

    public func complete(system: String, user: String) async throws -> String {
        let raw = await withCheckedContinuation { continuation in
            // Everything below is blocking Process/FileHandle work on
            // non-Sendable types; keeping it inside one synchronous function on
            // a utility queue keeps all of it off any actor and out of the
            // concurrency checker's way.
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: Result { try run(system: system, user: user) })
            }
        }
        let output = try raw.get()
        guard let json = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any],
              json["is_error"] as? Bool != true,
              let result = json["result"] as? String
        else { throw Failure.modelError }
        return result
    }

    /// Runs the one-shot and returns its raw stdout. Blocking; call it off the
    /// main thread.
    private func run(system: String, user: String) throws -> String {
        guard let executable = standIn?.path ?? ClaudeCLIHarness.resolveClaudeExecutable() else {
            throw Failure.claudeNotFound
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        // Same reasoning as ClaudeCLIHarness: keep the executable's own
        // directory first so a launcher shelling out to `node` finds a match.
        var environment = ProcessEnvironment.inherited(
            prependingToPATH: URL(fileURLWithPath: executable).deletingLastPathComponent().path)
        // Extended thinking on a four-word label is pure waste: measured on
        // this CLI, Haiku spent 212 thinking tokens to emit a 3-word title and
        // took ~4s. With thinking off the same call answers in ~2s for 6-11
        // output tokens.
        environment["MAX_THINKING_TOKENS"] = "0"
        process.environment = environment
        process.arguments = [
            "-p",
            "--model", model,
            "--output-format", "json",
            // No MCP servers: a one-shot needs none, and loading the user's
            // costs seconds of startup for a four-word answer.
            "--strict-mcp-config",
            "--disallowedTools", disallowedTools,
            "--append-system-prompt", system,
        ]
        // The temp directory, not any conversation's workspace: a one-shot must
        // not pick up a project's CLAUDE.md, hooks, or settings.
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        let stdin = ChildStdin()
        let stdoutPipe = Pipe()
        process.standardInput = stdin.pipe
        process.standardOutput = stdoutPipe
        // Discarded rather than piped: nothing reads it, and an unread pipe
        // that fills would wedge the child.
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw Failure.launchFailed(error.localizedDescription)
        }

        // The prompt goes in on stdin, not argv — it is arbitrary text and
        // quoting it into arguments buys nothing. A prompt the child cannot
        // read is dropped: the child has exited, and the checks below report
        // how it ended, which the write error cannot (ADR 0020).
        try? stdin.write(Data(user.utf8))
        stdin.close()

        let handle = TerminableProcess(process)
        let watchdog = DispatchWorkItem { handle.terminate() }
        DispatchQueue.global(qos: .utility)
            .asyncAfter(deadline: .now() + timeoutSeconds, execute: watchdog)
        // Terminating the child closes the pipe, so this read always returns.
        let data = (try? stdoutPipe.fileHandleForReading.readToEnd()) ?? Data()
        process.waitUntilExit()
        watchdog.cancel()

        guard process.terminationStatus == 0 else {
            throw Failure.exited(process.terminationStatus)
        }
        guard let output = String(data: data, encoding: .utf8) else {
            throw Failure.unreadableOutput
        }
        return output
    }
}

/// The watchdog's half of a running process: the one thing a second thread is
/// allowed to do with it.
///
/// `@unchecked Sendable` because `Process` is not `Sendable`, and it is the
/// same budgeted Agent concession as `ClaudeCLIHarness`'s (plan §1.6, "one in
/// Agent (process session)") narrowed to a single call — `terminate()` sends a
/// signal and does not touch the Swift object's state, and the timer thread
/// does nothing else with the process. Before PR 2.3 the equivalent capture
/// was invisible: `ChatTitler` was a Swift 5 target, where a `DispatchWorkItem`
/// closing over a `Process` compiles silently.
private final class TerminableProcess: @unchecked Sendable {
    private let process: Process
    init(_ process: Process) { self.process = process }
    func terminate() { process.terminate() }
}
