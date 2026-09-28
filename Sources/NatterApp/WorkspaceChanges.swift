import DiffViewKit
import Foundation

/// The selected conversation's workspace as `git diff` sees it: what the
/// Changes window's "Workspace" tab shows (ADR 0017, amended 2026-09-28).
///
/// Why the working tree and not only the tool calls: on 2026-09-28 the first
/// build showed an empty window after the agent rewrote a README with a Bash
/// command. Edit/Write inputs miss every change made through the shell, and
/// only the working tree records all of them.
///
/// Refreshed on demand, never polled: `AppModel` calls `refreshSoon()` as the
/// transcript moves (every tool call and reply lands there) and the window
/// calls it on appearing and from its refresh button. git runs off the main
/// actor with `--no-optional-locks`, so a refresh never takes `index.lock`
/// from under the agent's own git commands.
@MainActor
final class WorkspaceChanges: ObservableObject {
    enum State: Equatable {
        /// No workspace yet, or the first refresh has not finished.
        case idle
        case notARepository
        case failed(String)
        case loaded([FileDiff])
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var directory: String?
    /// Bumped each time the diff CHANGES after the first reading of a
    /// workspace — the auto-open trigger. The first reading is the baseline, so
    /// a tree that was already dirty when the chat was opened opens nothing.
    @Published private(set) var changeCount = 0

    private var baseline: Int?
    private var generation = 0
    private var inFlight = false
    private var refreshAgain = false
    private var debounce: Task<Void, Never>?

    var files: [FileDiff] {
        if case .loaded(let files) = state { return files }
        return []
    }

    /// A diff has been read for this directory — possibly an empty one. The
    /// agent display sink refreshes when this is false (natter#204 QA).
    var hasLoadedDiff: Bool {
        if case .loaded = state { return true }
        return false
    }

    /// How many refreshes were asked for, whether or not each ran git (one
    /// already in flight coalesces). Read by `AppModelDisplayRequestTests` to
    /// pin that a presentation's steps do not each re-read the diff.
    private(set) var refreshRequests = 0

    /// A new workspace (another conversation, or a changed setting) starts over:
    /// no baseline, no stale files from the previous one.
    func setDirectory(_ path: String?) {
        guard path != directory else { return }
        directory = path
        generation += 1
        baseline = nil
        state = .idle
        refreshNow()
    }

    /// Coalesces the burst of transcript updates a streaming reply produces into
    /// one git run shortly after it settles.
    func refreshSoon() {
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.refreshNow()
        }
    }

    func refreshNow() {
        refreshRequests += 1
        guard let directory else { return }
        guard !inFlight else { refreshAgain = true; return }
        inFlight = true
        let generation = self.generation
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                GitWorkspace.read(directory: directory)
            }.value
            guard let self else { return }
            self.inFlight = false
            if generation == self.generation { self.apply(result) }
            if self.refreshAgain {
                self.refreshAgain = false
                self.refreshNow()
            }
        }
    }

    private func apply(_ result: GitWorkspace.Result) {
        let newState: State
        switch result {
        case .notARepository: newState = .notARepository
        case .failed(let message): newState = .failed(message)
        case .diff(let files, let fingerprint):
            newState = .loaded(files)
            if let baseline, baseline != fingerprint, !files.isEmpty { changeCount += 1 }
            baseline = fingerprint
        }
        if newState != state { state = newState }
    }
}

/// The git half: synchronous, run off the main actor. Paths are relative to the
/// workspace (`--relative`), and a workspace inside a larger repository shows
/// only its own part.
enum GitWorkspace {
    enum Result: Sendable {
        case notARepository
        case failed(String)
        case diff([FileDiff], fingerprint: Int)
    }

    /// Untracked files beyond this many are not read, only listed as binary;
    /// a build folder someone forgot to ignore must not stall the window.
    static let untrackedReadLimit = 50
    static let untrackedByteLimit = 256 * 1024

    static func read(directory: String) -> Result {
        guard run(["rev-parse", "--is-inside-work-tree"], in: directory)?.status == 0 else {
            return .notARepository
        }
        let base = ["diff", "--no-color", "--no-ext-diff", "--find-renames", "--relative"]
        // `HEAD` shows staged and unstaged together; a repository with no
        // commit yet has no HEAD, so fall back to the two halves.
        var text: String
        if let withHead = run(base + ["HEAD"], in: directory), withHead.status == 0 {
            text = withHead.output
        } else if let unstaged = run(base, in: directory), unstaged.status == 0 {
            text = unstaged.output + (run(base + ["--cached"], in: directory)?.output ?? "")
        } else {
            return .failed("git diff failed in \(directory)")
        }
        var files = UnifiedDiff.parse(text)

        let untracked = run(["ls-files", "--others", "--exclude-standard", "-z"], in: directory)?
            .output.split(separator: "\0").map(String.init) ?? []
        for (index, path) in untracked.enumerated() {
            files.append(untrackedFile(path, in: directory, read: index < untrackedReadLimit))
            text += "\u{0}untracked:\(path)"
        }
        return .diff(files, fingerprint: text.hashValue)
    }

    private static func untrackedFile(_ path: String, in directory: String, read: Bool) -> FileDiff {
        let url = URL(fileURLWithPath: directory).appendingPathComponent(path)
        guard read,
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              (attributes[.size] as? Int ?? .max) <= untrackedByteLimit,
              let data = try? Data(contentsOf: url),
              !data.contains(0),
              let text = String(data: data, encoding: .utf8)
        else { return FileDiff(path: path, status: .binary, hunks: []) }
        return FileDiff(path: path, status: .untracked, hunks: [
            DiffHunk(id: 0, title: nil, lines: LineDiff.lines(old: "", new: text)),
        ])
    }

    private static func run(_ arguments: [String], in directory: String) -> (status: Int32, output: String)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        // `--no-optional-locks`: a refresh must never take `index.lock` from
        // under the agent's own git commands. No pager: stdout is a pipe.
        process.arguments = ["--no-optional-locks", "-C", directory] + arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        // Read before waiting: a diff larger than the pipe buffer would
        // otherwise block git on its write while we block on its exit.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
