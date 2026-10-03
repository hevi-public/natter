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
}
