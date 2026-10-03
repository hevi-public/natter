import DiffViewKit
import Foundation
import NatterCanvas
import NatterProtocol
import Testing
@testable import NatterApp
@testable import NatterComposition

/// A repository in a temp folder whose workspace holds a private folder
/// (natter#223): one commit, with the private folder's files in it, so a change
/// to one is a tracked change, a deletion or a rename, and a new one is
/// untracked. Every secret line says `PRIVATE`, so a test can look for the word
/// in everything the Workspace tab would show.
private struct PrivateRepo {
    let root: URL
    var path: String { root.path }
    /// The private folder, inside the workspace.
    var secrets: String { path + "/secrets" }

    /// `commit: false` leaves the repository with no HEAD, for the fallback
    /// `GitWorkspace` has for a fresh `git init`.
    init(commit: Bool = true) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("natter-private-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try git("init", "-q")
        guard commit else { return }
        let files = [
            "README.md": "the readme\n",
            "secrets/key.txt": "PRIVATE-KEY\n",
            "secrets/gone.txt": "PRIVATE-GONE\n",
            "secrets/nested/deep.txt": "PRIVATE-DEEP\n",
            "secrets/rename-me.txt": "PRIVATE-LINE-A\nshared one\nshared two\nshared three\nshared four\n",
            "secrets-public/a.txt": "public sibling\n",
            "docs/move-in.txt": "old one\nold two\nold three\nold four\nold five\n",
        ]
        for (file, text) in files { try write(file, text) }
        try commitAll()
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func write(_ file: String, _ text: String) throws {
        let url = root.appendingPathComponent(file)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func delete(_ file: String) throws { try FileManager.default.removeItem(at: root.appendingPathComponent(file)) }

    func commitAll() throws {
        try git("add", "-A")
        try git("-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "commit", "-q", "-m", "more")
    }

    func git(_ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", path] + arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "git \(arguments.joined(separator: " "))")
    }

    /// What the Workspace tab reads, with the private folder `secrets` unless
    /// the test names others. `home` is somewhere with nothing in it, so a
    /// `~` in a private folder never reaches the developer's own.
    func read(
        _ privateFolders: [String]? = nil, workspace: String? = nil, home: String = "/nonexistent-natter-home"
    ) -> (files: [FileDiff], fingerprint: Int) {
        guard case .diff(let files, let fingerprint) = GitWorkspace.read(
            directory: workspace ?? path, privateFolders: privateFolders ?? [secrets], home: home)
        else {
            Issue.record("expected a diff")
            return ([], 0)
        }
        return (files, fingerprint)
    }
}

private extension FileDiff {
    var isRename: Bool {
        if case .renamed = status { return true }
        return false
    }
}

/// The Workspace tab reads under the conversation's private folders
/// (natter#223, INV-DISPLAY-read-never-wider-than-agent): a file under one is
/// neither read, nor diffed, nor named, whether it is tracked, deleted,
/// renamed or untracked. Against a real repository in a temp folder, because
/// what is under test is what git hands over and what natter does with it.
///
/// The incident: ADR 0018 item 8 recorded on 2026-10-03 (natter#205) that
/// `show_diff` read through `git diff`, which does not apply the private
/// folders, so a file the agent's own Read tool is denied appeared verbatim
/// in the Display window's Workspace tab.
@Suite(.tags(.security))
struct WorkspacePrivateFoldersTests {
    static let gitAvailable = FileManager.default.isExecutableFile(atPath: "/usr/bin/git")

    @Test("a tracked file changed under a private folder contributes no hunks and no name; a changed file beside it still does",
          .enabled(if: gitAvailable, "needs /usr/bin/git"))
    func trackedChangesAreLeftOut() throws {
        let repo = try PrivateRepo()
        defer { repo.remove() }
        try repo.write("README.md", "the readme, edited\n")
        try repo.write("secrets/key.txt", "PRIVATE-KEY edited\n")
        try repo.write("secrets/nested/deep.txt", "PRIVATE-DEEP edited\n")
        try repo.write("secrets/staged.txt", "PRIVATE-STAGED\n")
        try repo.git("add", "secrets/staged.txt")

        let files = repo.read().files
        #expect(files.map(\.path) == ["README.md"])
        #expect(files.first?.lines.contains { $0.text == "the readme, edited" } == true, "the file beside it is still read")
        #expect(!"\(files)".contains("PRIVATE"))
        #expect(!"\(files)".contains("secrets"), "not even a name")
    }

    @Test("a tracked file deleted under a private folder shows none of its removed lines, nor does a private folder deleted outright",
          .enabled(if: gitAvailable, "needs /usr/bin/git"))
    func deletedFilesAreLeftOut() throws {
        let repo = try PrivateRepo()
        defer { repo.remove() }
        try repo.write("README.md", "the readme, edited\n")
        try repo.delete("secrets/gone.txt")
        let oneFile = repo.read().files
        #expect(oneFile.map(\.path) == ["README.md"])
        #expect(!"\(oneFile)".contains("PRIVATE"))

        try FileManager.default.removeItem(atPath: repo.secrets)
        let wholeFolder = repo.read().files
        #expect(wholeFolder.map(\.path) == ["README.md"])
        #expect(!"\(wholeFolder)".contains("PRIVATE"))
    }

    @Test("an untracked file under a private folder is neither read nor listed",
          .enabled(if: gitAvailable, "needs /usr/bin/git"))
    func untrackedFilesAreNeitherReadNorListed() throws {
        let repo = try PrivateRepo()
        defer { repo.remove() }
        try repo.write("secrets/new.txt", "PRIVATE-NEW\n")
        try repo.write("secrets/deeper/new2.txt", "PRIVATE-NEW-2\n")
        #expect(repo.read().files.isEmpty, "nothing else changed, and the private files are not there")

        try repo.write("notes.txt", "visible\n")
        let files = repo.read().files
        #expect(files.map(\.path) == ["notes.txt"])
        #expect(files.first?.status == .untracked && files.first?.lines.map(\.text) == ["visible"])
        #expect(!"\(files)".contains("PRIVATE"))
    }

    @Test("a change under a private folder leaves no trace in the refresh fingerprint, so it neither re-reads nor opens the window",
          .enabled(if: gitAvailable, "needs /usr/bin/git"))
    func privateChangesLeaveNoTraceInTheFingerprint() throws {
        let repo = try PrivateRepo()
        defer { repo.remove() }
        let before = repo.read().fingerprint
        try repo.write("secrets/key.txt", "PRIVATE-KEY edited\n")
        try repo.delete("secrets/gone.txt")
        try repo.write("secrets/new.txt", "PRIVATE-NEW\n")
        #expect(repo.read().fingerprint == before)

        try repo.write("README.md", "the readme, edited\n")
        #expect(repo.read().fingerprint != before, "a change beside it still moves it")
    }

    @Test("an untracked link in the workspace is not followed into a private folder, inside the workspace or outside it",
          .enabled(if: gitAvailable, "needs /usr/bin/git"))
    func linksAreNotFollowedIntoPrivateFolders() throws {
        let repo = try PrivateRepo()
        defer { repo.remove() }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("natter-home-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".ssh"), withIntermediateDirectories: true)
        try "PRIVATE-SSH\n".write(to: home.appendingPathComponent(".ssh/id_ed25519"), atomically: true, encoding: .utf8)
        let links = [
            "link-inside": repo.secrets + "/key.txt",
            "link-outside": home.path + "/.ssh/id_ed25519",
            "link-outside-folder": home.path + "/.ssh",
            "link-same-folder": repo.path + "/README.md",
        ]
        for (name, target) in links {
            try FileManager.default.createSymbolicLink(atPath: repo.path + "/" + name, withDestinationPath: target)
        }

        let files = repo.read([repo.secrets, "~/.ssh"], home: home.path).files
        #expect(!"\(files)".contains("PRIVATE"))
        for name in ["link-inside", "link-outside", "link-outside-folder"] {
            let entry = try #require(files.first { $0.path == name }, "\(name) is listed")
            #expect(entry.status == .binary && entry.hunks.isEmpty, "\(name) has no lines")
        }
        let same = try #require(files.first { $0.path == "link-same-folder" })
        #expect(same.lines.map(\.text) == ["the readme"], "a link that stays in the workspace is read as the file it names")
    }

    @Test("private untracked files do not use up the read limit: the visible one after fifty of them is still read",
          .enabled(if: gitAvailable, "needs /usr/bin/git"))
    func privateFilesDoNotCountTowardTheReadLimit() throws {
        let repo = try PrivateRepo()
        defer { repo.remove() }
        for index in 0..<(GitWorkspace.untrackedReadLimit + 1) { try repo.write("secrets/new-\(index).txt", "PRIVATE-\(index)\n") }
        try repo.write("zzz-visible.txt", "visible\n")
        let files = repo.read().files
        #expect(files.map(\.path) == ["zzz-visible.txt"])
        #expect(files.first?.lines.map(\.text) == ["visible"], "read, not listed as binary past the limit")
    }

    @Test("a folder that only shares a prefix with a private one is shown in full",
          .enabled(if: gitAvailable, "needs /usr/bin/git"))
    func prefixSiblingsAreShown() throws {
        let repo = try PrivateRepo()
        defer { repo.remove() }
        try repo.write("secrets-public/a.txt", "public sibling, edited\n")
        try repo.write("secrets-public/new.txt", "public and new\n")
        try repo.write("secrets2/new.txt", "also public\n")
        try repo.write("secrets/key.txt", "PRIVATE-KEY edited\n")

        let files = repo.read().files
        #expect(files.map(\.path).sorted() == ["secrets-public/a.txt", "secrets-public/new.txt", "secrets2/new.txt"])
        #expect(files.flatMap(\.lines).map(\.text).contains("public sibling, edited"))
        #expect(!"\(files)".contains("PRIVATE"))
    }

    @Test("a workspace inside a private folder still shows its own files; the other private folders still apply",
          .enabled(if: gitAvailable, "needs /usr/bin/git"))
    func workspaceInsideAPrivateFolderWins() throws {
        let repo = try PrivateRepo()
        defer { repo.remove() }
        try repo.write("README.md", "the readme, edited\n")
        try repo.write("secrets/key.txt", "PRIVATE-KEY edited\n")
        let parent = repo.root.deletingLastPathComponent().path

        #expect(repo.read([parent]).files.map(\.path) == ["README.md", "secrets/key.txt"], "the folder the workspace is in is skipped")
        #expect(repo.read([parent, repo.secrets]).files.map(\.path) == ["README.md"])
    }

    @Test("a rename out of a private folder shows its public side as an ordinary new file, with nothing of the private side",
          .enabled(if: gitAvailable, "needs /usr/bin/git"))
    func renameOutOfAPrivateFolder() throws {
        let repo = try PrivateRepo()
        defer { repo.remove() }
        try repo.git("mv", "secrets/rename-me.txt", "out.txt")
        try repo.write("out.txt", "visible replaced\nshared one\nshared two\nshared three\nshared four\n")

        let files = repo.read().files
        #expect(files.map(\.path) == ["out.txt"])
        #expect(files.first?.status == .added, "git no longer pairs it with the private file")
        #expect(files.first?.lines.map(\.text) == ["visible replaced", "shared one", "shared two", "shared three", "shared four"],
                "the file as it is now, readable where it is")
        #expect(files.filter(\.isRename).isEmpty, "no entry names the private path")
        #expect(!"\(files)".contains("PRIVATE-LINE-A"), "the old side's removed line is not shown")
        #expect(!"\(files)".contains("secrets"))
    }

    @Test("a rename into a private folder shows its old side as a deletion of public content, with nothing of the private side",
          .enabled(if: gitAvailable, "needs /usr/bin/git"))
    func renameIntoAPrivateFolder() throws {
        let repo = try PrivateRepo()
        defer { repo.remove() }
        try repo.git("mv", "docs/move-in.txt", "secrets/moved.txt")
        try repo.write("secrets/moved.txt", "old one\nold two\nold three\nold four\nPRIVATE-NEW-LINE\n")

        let files = repo.read().files
        #expect(files.map(\.path) == ["docs/move-in.txt"])
        #expect(files.first?.status == .deleted)
        #expect(files.first?.lines.map(\.text) == ["old one", "old two", "old three", "old four", "old five"],
                "what was committed at the public path")
        #expect(files.filter(\.isRename).isEmpty, "no entry names the private path")
        #expect(!"\(files)".contains("PRIVATE-NEW-LINE"))
        #expect(!"\(files)".contains("secrets"))
    }

    /// `Données` is a name git quotes in the `diff --git` line, which
    /// `UnifiedDiff` reads as the file's path when the file was deleted (there
    /// is no `+++` line to correct it): a deleted file there arrives under a
    /// path no private folder matches. `pri[v]ate` and `a*b` are folders as
    /// written and globs as a pathspec: the first would also match a file called
    /// `private`, the second a file called `axxb` (and `app/sub/b`, since a
    /// glob's `*` crosses a `/`).
    @Test("a private folder named with a glob character or a non-ASCII letter is left out too, and a name a glob would match is not",
          .enabled(if: gitAvailable, "needs /usr/bin/git"))
    func oddNamesAreLeftOutLiterally() throws {
        let repo = try PrivateRepo()
        defer { repo.remove() }
        try repo.write("Données/naïve.txt", "PRIVATE-ACCENT\n")
        try repo.write("pri[v]ate/g.txt", "PRIVATE-GLOB\n")
        try repo.write("a*b/x.txt", "PRIVATE-STAR\n")
        try repo.write("private", "public p\n")
        try repo.write("axxb", "public q\n")
        try repo.write("app/sub/b", "public r\n")
        try repo.commitAll()
        try repo.delete("Données/naïve.txt")
        try repo.write("pri[v]ate/g.txt", "PRIVATE-GLOB edited\n")
        try repo.write("a*b/x.txt", "PRIVATE-STAR edited\n")
        try repo.write("private", "public p, edited\n")
        try repo.write("axxb", "public q, edited\n")
        try repo.write("app/sub/b", "public r, edited\n")

        let folders = [repo.path + "/Données", repo.path + "/pri[v]ate", repo.path + "/a*b"]
        let files = repo.read(folders).files
        #expect(files.map(\.path).sorted() == ["app/sub/b", "axxb", "private"], "a glob would hide all three")
        #expect(!"\(files)".contains("PRIVATE"))
    }

    @Test("a private folder that is itself a git repository is left out, and not listed as the one directory entry git makes of it",
          .enabled(if: gitAvailable, "needs /usr/bin/git"))
    func privateNestedRepository() throws {
        let repo = try PrivateRepo()
        defer { repo.remove() }
        try repo.git("init", "-q", "notes")
        try repo.write("notes/diary.txt", "PRIVATE-DIARY\n")
        try repo.write("README.md", "the readme, edited\n")

        #expect(repo.read([]).files.map(\.path) == ["README.md", "notes/"], "git lists a nested repository as one entry")
        let files = repo.read([repo.path + "/notes"]).files
        #expect(files.map(\.path) == ["README.md"])
        #expect(!"\(files)".contains("notes"), "not even its name")
    }

    @Test("a workspace that is a folder in a larger repository leaves out its own private folder, and shows nothing of the rest",
          .enabled(if: gitAvailable, "needs /usr/bin/git"))
    func subfolderWorkspace() throws {
        let repo = try PrivateRepo()
        defer { repo.remove() }
        for file in ["inner/open/o.txt", "inner/secret/k.txt", "outer.txt"] { try repo.write(file, "PRIVATE-\(file)\n") }
        try repo.write("inner/open/o.txt", "open\n")
        try repo.commitAll()
        try repo.write("inner/open/o.txt", "open, edited\n")
        try repo.write("inner/secret/k.txt", "PRIVATE-K edited\n")
        try repo.write("outer.txt", "outside the workspace, edited\n")

        let files = repo.read([repo.path + "/inner/secret"], workspace: repo.path + "/inner").files
        #expect(files.map(\.path) == ["open/o.txt"], "relative to the workspace, as before")
        #expect(!"\(files)".contains("PRIVATE"))
    }

    @Test("a ~ in a private folder expands against the home it is given: what it names inside the workspace is left out, and a link into it is not followed",
          .enabled(if: gitAvailable, "needs /usr/bin/git"))
    func tildeExpandsAgainstTheGivenHome() throws {
        let repo = try PrivateRepo()
        defer { repo.remove() }
        try repo.write("README.md", "the readme, edited\n")
        try repo.write("secrets/key.txt", "PRIVATE-KEY edited\n")
        try repo.write("secrets/new.txt", "PRIVATE-NEW\n")
        // Not under the private folder by name, so only `resolve`, given the home, can refuse it.
        try FileManager.default.createSymbolicLink(
            atPath: repo.path + "/link-to-key", withDestinationPath: repo.path + "/secrets/key.txt")

        // The workspace is the home here, as it is when no project folder is found.
        let files = repo.read(["~/secrets"], home: repo.path).files
        #expect(files.map(\.path) == ["README.md", "link-to-key"])
        #expect(files.last?.status == .binary && files.last?.hunks.isEmpty == true, "the link is listed, its target is not read")
        #expect(!"\(files)".contains("PRIVATE"))
    }

    @Test("a private path that is a single file, like ~/.zsh_history, leaves out that file and nothing beside it",
          .enabled(if: gitAvailable, "needs /usr/bin/git"))
    func aPrivateFileIsLeftOutAlone() throws {
        let repo = try PrivateRepo()
        defer { repo.remove() }
        try repo.write("secrets/key.txt", "PRIVATE-KEY edited\n")
        try repo.write("secrets/nested/deep.txt", "beside it, edited\n")
        try repo.write("secrets/key.txt.bak", "beside it too\n")

        let files = repo.read([repo.secrets + "/key.txt"]).files
        #expect(files.map(\.path).sorted() == ["secrets/key.txt.bak", "secrets/nested/deep.txt"])
        #expect(!"\(files)".contains("PRIVATE-KEY"), "the file itself; its neighbours are not private here")
    }

    /// Both halves of the fallback have a file the parsed-entry check cannot
    /// name: the unstaged half sees a file staged and then deleted (a deletion,
    /// whose path git quotes), the staged half a binary file (no `+++` line),
    /// both under an accented private folder. So each half's pathspec is what
    /// keeps them out.
    @Test("before the first commit, a staged, deleted-after-staging, binary or untracked private file is left out as well",
          .enabled(if: gitAvailable, "needs /usr/bin/git"))
    func noHeadYet() throws {
        let repo = try PrivateRepo(commit: false)
        defer { repo.remove() }
        try repo.write("README.md", "the readme\n")
        try repo.write("secrets/staged.txt", "PRIVATE-STAGED\n")
        try repo.write("secrets/untracked.txt", "PRIVATE-UNTRACKED\n")
        try repo.write("Données/naïve.txt", "PRIVATE-ACCENT\n")
        try repo.write("Données/pic.bin", "PRIVATE\u{0}BINARY")
        try repo.git("add", "README.md", "secrets/staged.txt", "Données/naïve.txt", "Données/pic.bin")
        try repo.delete("Données/naïve.txt")

        let files = repo.read([repo.secrets, repo.path + "/Données"]).files
        #expect(files.map(\.path) == ["README.md"], "the staged public file is read from the index half")
        #expect(!"\(files)".contains("PRIVATE"))
        #expect(!"\(files)".contains("Donn"), "not even a misnamed entry")
    }

    static let caseInsensitiveVolume: Bool = {
        let values = try? FileManager.default.temporaryDirectory.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        return values?.volumeSupportsCaseSensitiveNames == false
    }()

    /// On a case-insensitive volume git keeps the case a file was first added
    /// with. The folder on disk can be renamed later (in Finder, say), and the
    /// private folder is written the way the disk has it.
    @Test("a private folder whose case differs from the one git recorded is left out as well",
          .enabled(if: gitAvailable && caseInsensitiveVolume, "needs git and a case-insensitive volume"))
    func caseDrift() throws {
        let repo = try PrivateRepo()
        defer { repo.remove() }
        try repo.write("Vault/key.txt", "PRIVATE-CASE\n")
        try repo.commitAll()
        try FileManager.default.moveItem(atPath: repo.path + "/Vault", toPath: repo.path + "/vault-moving")
        try FileManager.default.moveItem(atPath: repo.path + "/vault-moving", toPath: repo.path + "/vault")
        try repo.write("vault/key.txt", "PRIVATE-CASE edited\n")

        let before = repo.read([]).files
        #expect(before.map(\.path) == ["Vault/key.txt"], "git names it as it first recorded it")

        let files = repo.read([repo.path + "/vault"]).files
        #expect(files.isEmpty)
        #expect(!"\(files)".contains("PRIVATE"))
    }

    /// The claim in the card: natter's two ways of deciding what lies under a
    /// private folder, git's pathspec and `ReadScope`, are one rule. The
    /// expected set comes from `ReadScope` alone, over a corpus that has every
    /// kind of change in and out of the folder.
    @Test("what the tab shows is exactly the changed paths ReadScope does not cover",
          .enabled(if: gitAvailable, "needs /usr/bin/git"))
    func gitAndReadScopeAgree() throws {
        let repo = try PrivateRepo()
        defer { repo.remove() }
        try repo.write("Données/naïve.txt", "PRIVATE-ACCENT\n")
        try repo.commitAll()
        let changed: [String] = [
            "README.md", "secrets/key.txt", "secrets/nested/deep.txt", "secrets-public/a.txt", "docs/move-in.txt",
        ]
        for file in changed { try repo.write(file, "edited \(file)\n") }
        try repo.delete("secrets/gone.txt")
        try repo.delete("Données/naïve.txt")
        let untracked = ["secrets/new.txt", "secrets/deeper/new.txt", "secrets-public/new.txt", "notes.txt", "Données/new.txt"]
        for file in untracked { try repo.write(file, "PRIVATE-or-not \(file)\n") }
        let everything = changed + ["secrets/gone.txt", "Données/naïve.txt"] + untracked

        let folders = [repo.secrets, repo.path + "/Données"]
        let denied = ReadScope.DenyList(workspaceDirectory: repo.path, privateFolders: folders, home: "/nonexistent-natter-home")
        let expected = everything.filter { !denied.covers($0) }
        #expect(expected.contains("README.md") && !expected.contains("secrets/key.txt"), "the corpus has both kinds")
        #expect(repo.read(folders).files.map(\.path).sorted() == expected.sorted())
    }

    @Test("a parsed entry under a private folder, or renamed from one, is dropped even if git handed it over")
    func parsedEntriesAreCheckedToo() {
        let denied = ReadScope.DenyList(workspaceDirectory: "/ws", privateFolders: ["/ws/secrets"], home: "/nonexistent-natter-home")
        let hunks = [DiffHunk(id: 0, title: nil, lines: [DiffLine(kind: .added, text: "PRIVATE", oldNumber: nil, newNumber: 1)])]
        let files = [
            FileDiff(path: "README.md", status: .modified, hunks: hunks),
            FileDiff(path: "secrets/key.txt", status: .modified, hunks: hunks),
            FileDiff(path: "secrets/deep/key.txt", status: .deleted, hunks: hunks),
            FileDiff(path: "out.txt", status: .renamed(from: "secrets/rename-me.txt"), hunks: hunks),
            FileDiff(path: "secrets/in.txt", status: .renamed(from: "docs/in.txt"), hunks: hunks),
            FileDiff(path: "kept.txt", status: .renamed(from: "docs/kept.txt"), hunks: hunks),
            FileDiff(path: "secrets-public/a.txt", status: .modified, hunks: hunks),
        ]
        #expect(GitWorkspace.shown(files, hiding: denied).map(\.path) == ["README.md", "kept.txt", "secrets-public/a.txt"])
    }

    // MARK: the pieces around the read

    @MainActor
    private func wait(_ condition: @MainActor () -> Bool) async throws -> Bool {
        let deadline = Date().addingTimeInterval(10)
        while !condition(), Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        return condition()
    }

    @MainActor
    @Test("new private folders for the same workspace drop what was read under the old ones at once, and the next read leaves them out",
          .enabled(if: gitAvailable, "needs /usr/bin/git"))
    func changingTheFoldersStartsOver() async throws {
        let repo = try PrivateRepo()
        defer { repo.remove() }
        try repo.write("README.md", "the readme, edited\n")
        try repo.write("secrets/key.txt", "PRIVATE-KEY edited\n")
        let changes = WorkspaceChanges()

        changes.setDirectory(repo.path, privateFolders: [])
        #expect(try await wait { changes.hasLoadedDiff })
        #expect(changes.files.map(\.path) == ["README.md", "secrets/key.txt"])
        #expect(!changes.hidesPrivateFolders)

        changes.setDirectory(repo.path, privateFolders: [repo.secrets])
        #expect(changes.state == .idle, "nothing read under the old rule is kept")
        #expect(changes.hidesPrivateFolders, "so the empty state cannot call the tree clean")
        #expect(try await wait { changes.hasLoadedDiff })
        #expect(changes.files.map(\.path) == ["README.md"])
        #expect(!"\(changes.files)".contains("PRIVATE"))

        changes.setDirectory(repo.path, privateFolders: [repo.secrets])
        #expect(changes.hasLoadedDiff, "the same folders change nothing")
        changes.setDirectory(repo.path, privateFolders: [])
        #expect(changes.state == .idle)
        #expect(try await wait { changes.hasLoadedDiff })
        #expect(changes.files.map(\.path) == ["README.md", "secrets/key.txt"], "and a folder taken off the list is read again")
        #expect(!changes.hidesPrivateFolders)

        changes.setDirectory(repo.path, privateFolders: ["/nonexistent-natter-elsewhere", repo.path + "-sibling"])
        #expect(!changes.hidesPrivateFolders, "a private folder outside the workspace hides nothing from it")
    }

    @MainActor
    @Test("AppModel reads the Workspace tab under the conversation's private folders, rebinds them when settings change, and the page never gets the private lines",
          .enabled(if: gitAvailable, "needs /usr/bin/git"))
    func appModelBindsThePrivateFolders() async throws {
        let repo = try PrivateRepo()
        defer { repo.remove() }
        try repo.write("README.md", "the readme, edited\n")
        try repo.write("secrets/key.txt", "PRIVATE-KEY edited\n")
        var config = ChatConfig()
        config.workspaceDirectory = repo.path
        config.privateFolders = [repo.secrets]
        let made = StubCanvasHosts()
        let panel = StubCanvasHost.diffPanel("workspace", recording: made)

        try await TempAppSupport().withModel(config: config, workspaceDiffPanel: panel) { model, _ in
            model.workspaceDiffPanel.activate()
            #expect(try await wait { model.workspaceChanges.files.map(\.path) == ["README.md"] })
            await model.workspaceDiffPanel.settled()
            let rendered = String(describing: try #require(made.hosts.first).rendered)
            #expect(rendered.contains("README.md") && !rendered.contains("PRIVATE"), "what the page was handed")

            // Taken off the list in settings: the engine is rebuilt and bound again.
            var open = model.effectiveConfig
            open.privateFolders = []
            model.applyToSelectedChat(open)
            #expect(try await wait { model.workspaceChanges.files.map(\.path) == ["README.md", "secrets/key.txt"] })

            // And put back.
            var closed = model.effectiveConfig
            closed.privateFolders = [repo.secrets]
            model.applyToSelectedChat(closed)
            #expect(try await wait { model.workspaceChanges.files.map(\.path) == ["README.md"] })
            await model.workspaceDiffPanel.settled()
            let again = String(describing: try #require(made.hosts.first).rendered.last)
            #expect(!again.contains("PRIVATE"), "the page's latest document")
        }
    }
}
