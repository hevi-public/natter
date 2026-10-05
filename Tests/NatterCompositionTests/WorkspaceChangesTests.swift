import DiffViewKit
import Foundation
@testable import NatterApp
import Testing

/// The Changes window's Workspace tab (ADR 0017, amended 2026-09-28), against a
/// real git repository in a temp folder.
///
/// The incident it pins: on 2026-09-28 the agent rewrote a README with a Bash
/// command and the window stayed empty, because the first build showed only
/// Edit/Write calls. A change made by anything at all has to appear here.
struct GitWorkspaceTests {
    static let gitAvailable = FileManager.default.isExecutableFile(atPath: "/usr/bin/git")

    private func git(_ arguments: [String], in directory: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", directory.path] + arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "git \(arguments.joined(separator: " "))")
    }

    /// A repository with one committed README, and a clean identity so commit
    /// works on a machine with no global git config.
    private func repository() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("natter-workspace-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try git(["init", "-q"], in: directory)
        try "the first line\nthe second line\n".write(
            to: directory.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try git(["add", "README.md"], in: directory)
        try git(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "-m", "init"],
                in: directory)
        return directory
    }

    @Test("a file rewritten outside any edit tool shows as modified, with its lines",
          .enabled(if: gitAvailable, "needs /usr/bin/git"))
    func shellRewriteShows() throws {
        let directory = try repository()
        defer { try? FileManager.default.removeItem(at: directory) }
        // What `sed -i 's/the/train/'` did to the README in the field.
        try "train first line\ntrain second line\n".write(
            to: directory.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)

        guard case .diff(let files, _) = GitWorkspace.read(directory: directory.path, privateFolders: []) else {
            Issue.record("expected a diff"); return
        }
        let readme = try #require(files.first)
        #expect(files.map(\.path) == ["README.md"])
        #expect(readme.status == .modified)
        #expect(readme.lines.removedCount == 2)
        #expect(readme.lines.addedCount == 2)
        #expect(readme.lines.first { $0.kind == .added }?.text == "train first line")
    }

    @Test("an untracked text file shows as new, all lines added",
          .enabled(if: gitAvailable, "needs /usr/bin/git"))
    func untrackedShows() throws {
        let directory = try repository()
        defer { try? FileManager.default.removeItem(at: directory) }
        try "hello\n".write(
            to: directory.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)

        guard case .diff(let files, _) = GitWorkspace.read(directory: directory.path, privateFolders: []) else {
            Issue.record("expected a diff"); return
        }
        let notes = try #require(files.first { $0.path == "notes.txt" })
        #expect(notes.status == .untracked)
        #expect(notes.lines.map(\.text) == ["hello"])
    }

    @Test("a clean tree is an empty diff, and a folder outside git says so",
          .enabled(if: gitAvailable, "needs /usr/bin/git"))
    func cleanAndNotARepository() throws {
        let directory = try repository()
        defer { try? FileManager.default.removeItem(at: directory) }
        guard case .diff(let files, _) = GitWorkspace.read(directory: directory.path, privateFolders: []) else {
            Issue.record("expected a diff"); return
        }
        #expect(files.isEmpty)

        let plain = FileManager.default.temporaryDirectory
            .appendingPathComponent("natter-plain-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: plain) }
        guard case .notARepository = GitWorkspace.read(directory: plain.path, privateFolders: []) else {
            Issue.record("expected notARepository"); return
        }
    }

    /// The auto-open trigger: the first reading is the baseline, so a tree that
    /// was dirty before the chat opened opens nothing; a later change does.
    @MainActor
    @Test("the change counter ignores the first reading and counts a later change",
          .enabled(if: gitAvailable, "needs /usr/bin/git"))
    func changeCountSkipsBaseline() async throws {
        let directory = try repository()
        defer { try? FileManager.default.removeItem(at: directory) }
        try "dirty before\n".write(
            to: directory.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        let changes = WorkspaceChanges()
        changes.setDirectory(directory.path, privateFolders: [])
        try await waitUntil { if case .loaded = changes.state { true } else { false } }
        #expect(changes.changeCount == 0, "a tree already dirty is the baseline")

        try "changed by the agent\n".write(
            to: directory.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        changes.refreshNow()
        try await waitUntil { changes.changeCount == 1 }
        #expect(changes.files.first?.lines.first { $0.kind == .added }?.text == "changed by the agent")
    }

    @MainActor
    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(condition(), "timed out after 5s")
    }
}
