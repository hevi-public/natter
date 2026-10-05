import Darwin
import Foundation
import NatterProtocol

/// natter's own read of one workspace file for the Display window
/// (`show_file`, natter#205): through the conversation's read rules, with a
/// size cap and binary detection. `GitWorkspace` reads an untracked file
/// through it too (natter#223), so the Workspace tab and `show_file` apply one
/// rule and one cap.
///
/// The display socket's handler (`VoiceSession`) already ran
/// `ReadScope.resolve` before the request reached the app. This runs it
/// again, then checks the file it actually opened: a symlink swapped in
/// between the check and the open is caught by the re-check on the open
/// descriptor's own path (`F_GETPATH`). Synchronous; run it off the main
/// actor.
enum WorkspaceFile {
    /// The largest file read for display: `GitWorkspace.untrackedByteLimit`,
    /// the size natter already reads an untracked file up to for the
    /// Workspace tab.
    static let maxBytes = GitWorkspace.untrackedByteLimit

    /// What the panel says instead of content. Fixed sentences, never the
    /// file's words.
    static let tooLargeNotice = "This file is too large to show here."
    static let binaryNotice = "This file is not text, so there is nothing to show here."
    /// The same sentence for a missing file and a forbidden one.
    static let refusedNotice = "This file can't be shown here."

    enum Contents: Equatable, Sendable {
        case text(String)
        case tooLarge
        case binary
        case refused
    }

    /// INV-DISPLAY-read-never-wider-than-agent: see docs/invariants/INV-DISPLAY-read-never-wider-than-agent.md.
    /// The file at `path` (relative to the workspace), read only if
    /// `ReadScope` allows it both before and after the open.
    static func read(
        _ path: String, workspaceDirectory: String?, privateFolders: [String],
        home: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> Contents {
        guard case .success(let resolved) = ReadScope.resolve(
            path, workspaceDirectory: workspaceDirectory, privateFolders: privateFolders, home: home)
        else { return .refused }
        return read(resolved: resolved.path, workspaceDirectory: workspaceDirectory,
                    privateFolders: privateFolders, home: home)
    }

    /// The open and the re-check, for a path `ReadScope.resolve` returned.
    /// Separate so a test can hand it a path whose folders changed after the
    /// check, the race the re-check exists for.
    static func read(
        resolved path: String, workspaceDirectory: String?, privateFolders: [String], home: String
    ) -> Contents {
        // O_NOFOLLOW: the last component must not have become a link;
        // O_NONBLOCK: a FIFO swapped in cannot hang the open.
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return .refused }
        defer { close(descriptor) }
        var opened = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &opened) != -1,
              ReadScope.permitsResolved(
                  String(decoding: opened.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self),
                  workspaceDirectory: workspaceDirectory,
                  privateFolders: privateFolders, home: home)
        else { return .refused }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return .refused }
        if info.st_size > maxBytes { return .tooLarge }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        guard let data = try? handle.read(upToCount: maxBytes + 1) ?? Data() else { return .refused }
        if data.count > maxBytes { return .tooLarge }
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else { return .binary }
        return .text(text)
    }

    /// The code template's data for one read: `{path, text, lines?}`, or
    /// `{path, notice}` with a fixed sentence when there is no text to show.
    static func templateData(path: String, lines: LineRange?, contents: Contents) -> JSONValue {
        var fields: [String: JSONValue] = ["path": .string(path)]
        switch contents {
        case .text(let text):
            fields["text"] = .string(text)
            if let lines { fields["lines"] = .string(lines.description) }
        case .tooLarge: fields["notice"] = .string(tooLargeNotice)
        case .binary: fields["notice"] = .string(binaryNotice)
        case .refused: fields["notice"] = .string(refusedNotice)
        }
        return .object(fields)
    }
}
