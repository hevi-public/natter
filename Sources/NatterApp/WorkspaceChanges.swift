import DiffViewKit
import Foundation
import NatterProtocol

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
///
/// Everything it reads obeys the conversation's private folders, as natter's
/// other reads for the display do (`GitWorkspace.read`, natter#223): the
/// folders arrive with the directory, and a change of either starts over.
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
    /// The conversation's private folders, for the read of `directory`
    /// (natter#223). Kept with it because they scope the same read.
    private var privateFolders: [String] = []
    /// Some private folder lies inside `directory`, so what is under it is
    /// left out of the diff. The empty state says so rather than claim the
    /// tree matches its last commit.
    @Published private(set) var hidesPrivateFolders = false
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

    /// A new workspace, or new private folders for it (another conversation, or
    /// a changed setting), starts over: no baseline, and no stale files from
    /// the previous one — least of all files read before a folder became
    /// private. A read still in flight is dropped with the generation, and
    /// the next one runs under the new folders.
    func setDirectory(_ path: String?, privateFolders: [String]) {
        guard path != directory || privateFolders != self.privateFolders else { return }
        directory = path
        self.privateFolders = privateFolders
        hidesPrivateFolders = path.map {
            !ReadScope.DenyList(workspaceDirectory: $0, privateFolders: privateFolders).insideWorkspace.isEmpty
        } ?? false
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
        let privateFolders = self.privateFolders
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                GitWorkspace.read(directory: directory, privateFolders: privateFolders)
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
///
/// What it shows obeys the conversation's private folders (natter#223,
/// INV-DISPLAY-read-never-wider-than-agent): a file under one is neither
/// read, nor diffed, nor named. Why it is left out rather than listed by
/// name is on the card, "Where it runs", item 4.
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

    /// INV-DISPLAY-read-never-wider-than-agent: see docs/invariants/INV-DISPLAY-read-never-wider-than-agent.md.
    /// The workspace's uncommitted changes, without anything under
    /// `privateFolders` (`~` against `home`). git leaves those folders out of
    /// what it diffs (`pathspecs`) and every parsed entry is checked once
    /// more (`shown`); an untracked name under one is dropped, and the rest
    /// are opened only through `WorkspaceFile.read`, which follows links and
    /// refuses one that leads out of the workspace or into a private folder.
    static func read(
        directory: String, privateFolders: [String],
        home: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> Result {
        guard run(["rev-parse", "--is-inside-work-tree"], in: directory)?.status == 0 else {
            return .notARepository
        }
        let denied = ReadScope.DenyList(workspaceDirectory: directory, privateFolders: privateFolders, home: home)
        let leaving = pathspecs(leaving: denied)
        guard var text = trackedDiff(in: directory, leaving: leaving) else {
            return .failed("git diff failed in \(directory)")
        }
        var files = shown(UnifiedDiff.parse(text), hiding: denied)

        // Names come from `-z`, so they are exact, which the parsed diff's are
        // not: a private one is dropped here, before anything opens it, and
        // does not count toward the read limit.
        let untracked = (run(["ls-files", "--others", "--exclude-standard", "-z"], in: directory)?
            .output.split(separator: "\0").map(String.init) ?? [])
            .filter { !denied.covers($0) }
        for (index, path) in untracked.enumerated() {
            files.append(untrackedFile(path, in: directory, read: index < untrackedReadLimit,
                                       privateFolders: privateFolders, home: home))
            text += "\u{0}untracked:\(path)"
        }
        return .diff(files, fingerprint: text.hashValue)
    }

    /// `git diff` of the working tree: `HEAD` shows staged and unstaged
    /// together; a repository with no commit yet has no HEAD, so fall back to
    /// the two halves. nil when git could not diff at all.
    private static func trackedDiff(in directory: String, leaving: [String]) -> String? {
        let base = ["diff", "--no-color", "--no-ext-diff", "--find-renames", "--relative"]
        if let withHead = run(base + ["HEAD"] + leaving, in: directory), withHead.status == 0 {
            return withHead.output
        }
        guard let unstaged = run(base + leaving, in: directory), unstaged.status == 0 else { return nil }
        return unstaged.output + (run(base + ["--cached"] + leaving, in: directory)?.output ?? "")
    }

    /// The pathspecs that make git leave the private folders inside the
    /// workspace out of what it diffs; none when there are none.
    /// git does the matching, not the parsed diff: `UnifiedDiff` can misname
    /// a file whose path git quotes (verified 2026-10-03, a deleted file
    /// under `Données/`). `literal`, so a folder called `pri[v]ate` is not a
    /// glob that also matches `private`; `icase`, so a folder renamed by
    /// case on disk still matches the case git recorded. A rename across a
    /// private folder's edge is no longer paired, so its public side shows as
    /// an ordinary added or deleted file and its private side not at all.
    /// The reasoning and what was verified are on the card.
    static func pathspecs(leaving denied: ReadScope.DenyList) -> [String] {
        let folders = denied.insideWorkspace
        guard !folders.isEmpty else { return [] }
        return ["--", "."] + folders.map { ":(exclude,literal,icase)\($0)" }
    }

    /// The parsed entries `denied` does not cover, whatever git handed over:
    /// a second check behind `pathspecs`. An entry renamed from a private
    /// folder is dropped whole, though its new name is public.
    static func shown(_ files: [FileDiff], hiding denied: ReadScope.DenyList) -> [FileDiff] {
        files.filter { file in
            if denied.covers(file.path) { return false }
            if case .renamed(let from) = file.status { return !denied.covers(from) }
            return true
        }
    }

    /// An untracked file as all-added lines, or listed as binary with no
    /// lines when it was not to be read (past the limit), is too large or not
    /// text, or `ReadScope` refuses it. Read by `WorkspaceFile.read`, the one
    /// reader that follows links and checks where they lead.
    private static func untrackedFile(
        _ path: String, in directory: String, read: Bool, privateFolders: [String], home: String
    ) -> FileDiff {
        guard read,
              case .text(let text) = WorkspaceFile.read(
                  path, workspaceDirectory: directory, privateFolders: privateFolders, home: home)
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
