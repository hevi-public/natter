import Foundation

// MARK: - what a conversation may read (ADR 0018 item 8, natter#205)
//
// The private-folder deny list, computed once, for both sides that enforce it:
// the agent's launch flags (`NatterAgent`'s `ClaudeCLIHarness.restrictionArguments`)
// and natter's own reads for the display (`show_file`). Here, beside
// `ConversationConfig.privateFolders`, because both NatterAgent and the modules
// that serve the display reach NatterProtocol and neither may import the other.

/// The read rules of one conversation, as natter applies them.
public enum ReadScope {
    /// The absolute paths a conversation may never read, from its
    /// `privateFolders` and workspace.
    ///
    /// Moved here unchanged from `ClaudeCLIHarness.restrictionArguments`
    /// (natter#205, 2026-10-03), which now calls it: `~` expands against
    /// `home`, each path is `standardizedFileURL`'d, and a workspace located
    /// inside a private folder wins — that folder is skipped, so the
    /// conversation isn't locked out of its own files. Order follows
    /// `privateFolders`.
    public static func denyPaths(
        privateFolders: [String],
        workspaceDirectory: String?,
        home: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> [String] {
        let workspace = workspaceDirectory.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        var denyPaths: [String] = []
        for folder in privateFolders {
            var path = folder.hasPrefix("~") ? home + folder.dropFirst() : folder
            path = URL(fileURLWithPath: path).standardizedFileURL.path
            if let workspace, workspace == path || workspace.hasPrefix(path + "/") { continue }
            denyPaths.append(path)
        }
        return denyPaths
    }

    // MARK: natter's own reads for the display (natter#205)

    /// What a refused read tells the agent. One message for every refusal —
    /// a private file, a path outside the workspace, and a file that does
    /// not exist read the same — so a refusal never says whether the file
    /// exists.
    public static let refusalMessage = "that path is outside what this conversation may read"

    /// A path `resolve` let through: the file as the kernel names it, with
    /// every symlink resolved, and that path relative to the resolved
    /// workspace (what the display wire carries, ADR 0019 item 8).
    public struct ResolvedFile: Sendable, Equatable {
        public let path: String
        public let relativePath: String
    }

    /// Why `resolve` refused. Deliberately one case with no detail: see
    /// `refusalMessage`.
    public struct Refused: Error, Sendable, Equatable {
        public var message: String { ReadScope.refusalMessage }
        public init() {}
    }

    /// INV-DISPLAY-read-never-wider-than-agent: see docs/invariants/INV-DISPLAY-read-never-wider-than-agent.md.
    /// The file natter may read for the display at `requested`, or a refusal.
    ///
    /// `requested` is relative to the workspace, or absolute. `~` is not
    /// expanded: it names a folder called `~` in the workspace, which is
    /// what a relative path means. The read is allowed only when every one
    /// of these holds:
    /// - there is a workspace, and both it and the file resolve (`realpath`,
    ///   so `..`, every symlink on the way and the final one are followed);
    /// - the resolved file lies strictly inside the resolved workspace;
    /// - neither the requested path (standardised, unresolved) nor the
    ///   resolved one equals or lies under a path `denyPaths` returns for the
    ///   same inputs, in its own spelling or resolved — so a link into a
    ///   private folder is refused, and so is a private folder's path that
    ///   leads back into the workspace;
    /// - it is a regular file.
    public static func resolve(
        _ requested: String,
        workspaceDirectory: String?,
        privateFolders: [String],
        home: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> Result<ResolvedFile, Refused> {
        guard let workspaceDirectory, !requested.isEmpty, !requested.contains("\0"),
              let workspace = realPath(standardized(workspaceDirectory))
        else { return .failure(Refused()) }
        let joined = requested.hasPrefix("/") ? requested : standardized(workspaceDirectory) + "/" + requested
        guard let resolved = realPath(joined), resolved != workspace, isAtOrUnder(resolved, workspace),
              permits(resolved, alsoChecking: [standardized(joined)], workspaceDirectory: workspaceDirectory,
                      privateFolders: privateFolders, home: home),
              isRegularFile(resolved)
        else { return .failure(Refused()) }
        return .success(ResolvedFile(path: resolved, relativePath: String(resolved.dropFirst(workspace.count + 1))))
    }

    /// The same rule for a path that is already resolved — the path an open
    /// file descriptor reports (`F_GETPATH`), checked again after the open so
    /// a symlink swapped in between the check and the open is caught. True
    /// when `resolvedPath` lies strictly inside the resolved workspace and
    /// equals or lies under no deny path, in its own spelling or resolved.
    public static func permitsResolved(
        _ resolvedPath: String,
        workspaceDirectory: String?,
        privateFolders: [String],
        home: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> Bool {
        guard let workspaceDirectory, let workspace = realPath(standardized(workspaceDirectory)),
              resolvedPath != workspace, isAtOrUnder(resolvedPath, workspace)
        else { return false }
        return permits(resolvedPath, alsoChecking: [], workspaceDirectory: workspaceDirectory,
                       privateFolders: privateFolders, home: home)
    }

    /// No deny path covers `resolved` or any of `others`. The deny paths are
    /// `denyPaths`' own, each also in its resolved spelling when it exists:
    /// `standardizedFileURL` writes `/private/tmp/x` as `/tmp/x`, while
    /// `realpath` writes it `/private/tmp/x`.
    private static func permits(
        _ resolved: String, alsoChecking others: [String],
        workspaceDirectory: String, privateFolders: [String], home: String
    ) -> Bool {
        let deny = denyPaths(privateFolders: privateFolders, workspaceDirectory: workspaceDirectory, home: home)
        let every = deny + deny.compactMap(realPath)
        return !([resolved] + others).contains { path in every.contains { isAtOrUnder(path, $0) } }
    }

    private static func standardized(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    /// `path` is `root` or lies under it — a whole-component match, so
    /// `/ws-other` is not under `/ws`.
    private static func isAtOrUnder(_ path: String, _ root: String) -> Bool {
        path == root || path.hasPrefix(root == "/" ? "/" : root + "/")
    }

    /// `realpath(3)`: absolute, every symlink resolved; nil when the path
    /// does not exist or cannot be resolved.
    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func isRegularFile(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }
}
