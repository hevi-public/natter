import Foundation
import NatterProtocol
import Testing

/// A scratch tree on disk for `ReadScope.resolve`: a fake home with private
/// folders, a workspace, siblings that share a prefix, and the symlinks the
/// escapes need. Under `FileManager.default.temporaryDirectory`, which is
/// `/var/folders/…` spelled and `/private/var/folders/…` resolved, so every
/// case also crosses the `/private` spelling that `standardizedFileURL` and
/// `realpath` disagree on.
struct ReadScopeTree {
    let root: String
    var home: String { root + "/home" }
    var workspace: String { root + "/ws" }
    /// What every case passes as `privateFolders`.
    static let privateFolders = ["~/.ssh", "~/Documents"]

    init() throws {
        let base = FileManager.default.temporaryDirectory.path
        root = base + "/natter-readscope-" + UUID().uuidString.prefix(8)
        let files = [
            "home/.ssh/id_ed25519", "home/.sshx/key", "home/Documents/secret.txt",
            "home/Documents/inside-ws/notes.md", "home/notes.txt",
            "ws/a.swift", "ws/sub/b.swift", "ws/~/note.txt",
            "ws-other/c.swift", "outside/file.txt",
        ]
        for file in files {
            let path = root + "/" + file
            try FileManager.default.createDirectory(
                atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try Data("contents of \(file)\n".utf8).write(to: URL(fileURLWithPath: path))
        }
        let links = [
            "ws/link-out": "outside/file.txt",
            "ws/link-private": "home/.ssh/id_ed25519",
            "ws/link-private-dir": "home/.ssh",
            "ws/link-in": "ws/a.swift",
            "ws/link-out-dir": "outside",
            "home/Documents/back": "ws/a.swift",
        ]
        for (link, target) in links {
            try FileManager.default.createSymbolicLink(atPath: root + "/" + link, withDestinationPath: root + "/" + target)
        }
    }

    func remove() { try? FileManager.default.removeItem(atPath: root) }

    func resolve(
        _ path: String, workspace: String? = nil, privateFolders: [String] = privateFolders
    ) -> Result<ReadScope.ResolvedFile, ReadScope.Refused> {
        ReadScope.resolve(
            path, workspaceDirectory: workspace ?? self.workspace, privateFolders: privateFolders, home: home)
    }

    func allows(_ path: String, workspace: String? = nil, privateFolders: [String] = privateFolders) -> Bool {
        if case .success = resolve(path, workspace: workspace, privateFolders: privateFolders) { return true }
        return false
    }
}

/// Pins `ReadScope.resolve`, the read natter does for the display
/// (`show_file`, natter#205): natter never reads for display what the agent
/// could not read (INV-DISPLAY-read-never-wider-than-agent). The corpus is
/// `RestrictionArgumentsTests`' shape — private folder, its subtree, a
/// workspace inside a private folder, a sibling that only shares a prefix —
/// plus what a read on disk adds: `..`, symlink escapes of both kinds,
/// absolute paths, and a refusal that never says whether the file exists.
@Suite(.tags(.security))
struct ReadScopeTests {
    @Test("a file in the workspace is readable by relative path, absolute path or a link that stays inside")
    func insideIsReadable() throws {
        let tree = try ReadScopeTree()
        defer { tree.remove() }
        for path in ["a.swift", "sub/b.swift", "./sub/../a.swift", tree.workspace + "/a.swift", "link-in"] {
            let resolved = try #require(try? tree.resolve(path).get(), "\(path) should be readable")
            #expect(resolved.relativePath == (path.hasSuffix("b.swift") ? "sub/b.swift" : "a.swift"), "\(path)")
            #expect(resolved.path.hasSuffix("/ws/" + resolved.relativePath))
            #expect(resolved.path.hasPrefix("/private/"), "the path is realpath's own spelling")
        }
    }

    @Test("a private folder and everything under it are refused, by relative or absolute path")
    func privateFolderAndSubtreeRefused() throws {
        let tree = try ReadScopeTree()
        defer { tree.remove() }
        // The home as the workspace: the private folders are inside it.
        for path in [".ssh/id_ed25519", ".ssh", "Documents/secret.txt", tree.home + "/.ssh/id_ed25519",
                     "./Documents/../.ssh/id_ed25519"] {
            #expect(!tree.allows(path, workspace: tree.home), "\(path) is private")
        }
        #expect(tree.allows("notes.txt", workspace: tree.home), "a file beside the private folders is not")
    }

    @Test("a .. escape out of the workspace is refused")
    func dotDotEscapeRefused() throws {
        let tree = try ReadScopeTree()
        defer { tree.remove() }
        for path in ["../outside/file.txt", "sub/../../outside/file.txt", "../home/.ssh/id_ed25519", "..",
                     tree.workspace + "/../outside/file.txt"] {
            #expect(!tree.allows(path), "\(path) escapes")
        }
    }

    @Test("a link inside the workspace that points outside it is refused, as a file or as a folder on the way")
    func symlinkOutRefused() throws {
        let tree = try ReadScopeTree()
        defer { tree.remove() }
        #expect(!tree.allows("link-out"))
        #expect(!tree.allows("link-out-dir/file.txt"))
    }

    @Test("a link that points into a private folder is refused, even when the workspace holds the folder")
    func symlinkIntoPrivateRefused() throws {
        let tree = try ReadScopeTree()
        defer { tree.remove() }
        // The workspace is the home here, so the link's target is inside it:
        // only the private-folder rule can refuse it.
        try FileManager.default.createSymbolicLink(
            atPath: tree.home + "/key-link", withDestinationPath: tree.home + "/.ssh/id_ed25519")
        #expect(!tree.allows("key-link", workspace: tree.home))
        // From the ordinary workspace, both the file link and the folder link.
        #expect(!tree.allows("link-private"))
        #expect(!tree.allows("link-private-dir/id_ed25519"))
    }

    @Test("a private folder's own path is refused even when it leads back into the workspace")
    func privatePathBackIntoWorkspaceRefused() throws {
        let tree = try ReadScopeTree()
        defer { tree.remove() }
        // home/Documents/back -> ws/a.swift: the agent's Read rule denies the
        // path it is given, so natter does too.
        #expect(!tree.allows(tree.home + "/Documents/back"))
        #expect(tree.allows("a.swift"), "the file itself, by its own path, is fine")
    }

    @Test("a sibling that only shares a prefix is neither inside the workspace nor inside the private folder")
    func prefixSiblings() throws {
        let tree = try ReadScopeTree()
        defer { tree.remove() }
        // /ws vs /ws-other: outside the workspace.
        #expect(!tree.allows("../ws-other/c.swift"))
        #expect(!tree.allows(tree.root + "/ws-other/c.swift"))
        // ~/.ssh vs ~/.sshx: not private, so readable from a workspace holding it.
        #expect(tree.allows(".sshx/key", workspace: tree.home))
        #expect(!tree.allows(".ssh/id_ed25519", workspace: tree.home))
    }

    @Test("an absolute path outside the workspace is refused")
    func absoluteOutsideRefused() throws {
        let tree = try ReadScopeTree()
        defer { tree.remove() }
        for path in [tree.root + "/outside/file.txt", "/etc/hosts", "/private/etc/hosts", tree.home + "/notes.txt"] {
            #expect(!tree.allows(path), "\(path)")
        }
    }

    @Test("a workspace inside a private folder wins: its files are readable, the other private folders are not")
    func workspaceInsidePrivateFolderWins() throws {
        let tree = try ReadScopeTree()
        defer { tree.remove() }
        let workspace = tree.home + "/Documents/inside-ws"
        #expect(tree.allows("notes.md", workspace: workspace))
        #expect(!tree.allows("../secret.txt", workspace: workspace), "still outside the workspace")
        // A link from that workspace into the other private folder.
        try FileManager.default.createSymbolicLink(
            atPath: workspace + "/key", withDestinationPath: tree.home + "/.ssh/id_ed25519")
        #expect(!tree.allows("key", workspace: workspace))
    }

    @Test("a missing file and a forbidden one are refused alike, with the same message")
    func missingAndForbiddenAlike() throws {
        let tree = try ReadScopeTree()
        defer { tree.remove() }
        let refusals = ["no-such-file.swift", "../outside/no-such-file", "link-private", ".ssh/id_ed25519",
                        tree.home + "/.ssh/missing"]
            .map { tree.resolve($0, workspace: $0.hasPrefix(".ssh") ? tree.home : nil) }
        for refusal in refusals {
            #expect(refusal == .failure(ReadScope.Refused()))
        }
        #expect(ReadScope.Refused().message == "that path is outside what this conversation may read")
        #expect(!ReadScope.refusalMessage.contains("exist"))
    }

    @Test("a private folder spelled with or without /private is denied either way")
    func privateSpellingsAgree() throws {
        let tree = try ReadScopeTree()
        defer { tree.remove() }
        // The temp root resolves under /private; spell the private folder both ways.
        let resolvedRoot = try #require(realpath(tree.root, nil).map { pointer in
            defer { free(pointer) }
            return String(cString: pointer)
        })
        #expect(resolvedRoot.hasPrefix("/private/"), "the scratch tree sits under /private")
        let plain = String(resolvedRoot.dropFirst("/private".count))
        for spelling in [plain, resolvedRoot] {
            #expect(!tree.allows("sub/b.swift", privateFolders: [spelling + "/ws/sub"]), "denied as \(spelling)")
            #expect(tree.allows("a.swift", privateFolders: [spelling + "/ws/sub"]), "only the subtree")
        }
        // A private folder that does not exist denies nothing it could not.
        #expect(tree.allows("a.swift", privateFolders: ["/nowhere/private"]))
    }

    @Test("no workspace, a folder, an empty path or a NUL refuses; a leading ~ is a folder in the workspace")
    func edgesRefuse() throws {
        let tree = try ReadScopeTree()
        defer { tree.remove() }
        #expect(ReadScope.resolve("a.swift", workspaceDirectory: nil, privateFolders: [], home: tree.home)
            == .failure(ReadScope.Refused()))
        #expect(!tree.allows("sub"))
        #expect(!tree.allows("."))
        #expect(!tree.allows(""))
        #expect(!tree.allows("a.swift\u{0}.png"))
        // `~` is not expanded: it is the workspace's own folder named `~`.
        #expect(try tree.resolve("~/note.txt").get().relativePath == "~/note.txt")
        #expect(!tree.allows("~/.ssh/id_ed25519", workspace: tree.home))
    }

    @Test("an already-resolved path is held to the same rule (the re-check after the open)")
    func permitsResolvedAgrees() throws {
        let tree = try ReadScopeTree()
        defer { tree.remove() }
        let inside = try tree.resolve("a.swift").get().path
        func permits(_ path: String, workspace: String) -> Bool {
            ReadScope.permitsResolved(
                path, workspaceDirectory: workspace, privateFolders: ReadScopeTree.privateFolders, home: tree.home)
        }
        #expect(permits(inside, workspace: tree.workspace))
        let resolvedHome = (inside as NSString).deletingLastPathComponent.replacingOccurrences(of: "/ws", with: "/home")
        #expect(!permits(resolvedHome + "/.ssh/id_ed25519", workspace: tree.home))
        #expect(permits(resolvedHome + "/notes.txt", workspace: tree.home))
        #expect(!permits(resolvedHome + "/notes.txt", workspace: tree.workspace))
        #expect(!permits(inside.replacingOccurrences(of: "/ws/", with: "/ws-other/"), workspace: tree.workspace))
    }
}
