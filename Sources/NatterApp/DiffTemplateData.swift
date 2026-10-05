import DiffViewKit
import Foundation
import NatterCanvas
import NatterProtocol

/// natter's parsed diffs as the `diff` template reads them (ADR 0019 item 5,
/// natter#214, 2026-10-03). The parsing stays in Swift (`UnifiedDiff`,
/// `LineDiff`, `WorkspaceChanges`); this only lays the result out, and the
/// template's `diff-model.js` documents the same shape.
///
/// It travels as ONE string, `{"json": "<encoded document>"}`, that the page
/// `JSON.parse`s. Measured 2026-10-03 on the largest diff this repository
/// can produce (`git diff bf331c6 HEAD`: 4.6 MB of text, 513 files, 72,642
/// lines, 5.8 MB as JSON; debug build): as a nested object the main actor
/// spent about 150 ms counting its bytes and 250–290 ms in
/// `callAsyncJavaScript`; as one string, about 22 ms for each, with the
/// 150 ms encode moved off the main actor (`DiffCanvasPanel.setDocument`).
/// The NatterCanvas README records the numbers.
enum DiffTemplateData {
    struct Document: Encodable, Sendable, Equatable {
        var files: [File]
        /// Newest first, and the first followed until a file is clicked (the
        /// Agent edits tab, as `ChangesView` did with its "Latest" button).
        var follow = false
    }

    struct File: Encodable, Sendable, Equatable {
        let id: String
        let name: String
        let subtitle: String
        let directory: String
        /// One of the template's closed set: modified, added, deleted,
        /// renamed, untracked, binary, edit, write.
        let status: String
        let label: String
        let added: Int
        let removed: Int
        var omitted = false
        var hunks: [Hunk]
    }

    struct Hunk: Encodable, Sendable, Equatable {
        let title: String?
        let lines: [Line]

        init(_ hunk: DiffHunk) {
            title = hunk.title
            lines = hunk.lines.map(Line.init)
        }
    }

    /// `[kind, old, new, text]`: an array rather than an object, because a
    /// large diff is mostly lines and keys would be most of its bytes.
    struct Line: Encodable, Sendable, Equatable {
        let line: DiffLine

        func encode(to encoder: any Encoder) throws {
            var container = encoder.unkeyedContainer()
            switch line.kind {
            case .context: try container.encode(" ")
            case .removed: try container.encode("-")
            case .added: try container.encode("+")
            }
            try container.encode(line.oldNumber)
            try container.encode(line.newNumber)
            try container.encode(line.text)
        }
    }

    // MARK: - building

    /// The Workspace tab: `git diff` plus untracked files, in git's order.
    static func workspace(_ files: [FileDiff]) -> Document {
        Document(files: files.map(file))
    }

    static func file(_ diff: FileDiff) -> File {
        let lines = diff.lines
        var subtitle = diff.path
        if case .renamed(let from) = diff.status { subtitle = "\(from) → \(diff.path)" }
        return File(
            id: diff.path, name: diff.fileName, subtitle: subtitle, directory: diff.directory,
            status: diff.status.templateName, label: diff.status.label,
            added: lines.addedCount, removed: lines.removedCount, hunks: diff.hunks.map(Hunk.init))
    }

    /// The Agent edits tab: each Edit/MultiEdit/Write call, newest first,
    /// with the snippet-relative numbering `ChangeHunks` titles say.
    static func edits(_ edits: [FileEdit]) -> Document {
        Document(files: edits.reversed().map(file), follow: true)
    }

    static func file(_ edit: FileEdit) -> File {
        let hunks = ChangeHunks.hunks(for: edit)
        let lines = hunks.flatMap(\.lines)
        return File(
            id: edit.id, name: edit.fileName, subtitle: edit.filePath, directory: "",
            status: edit.kind == .write ? "write" : "edit", label: edit.kind == .write ? "Write" : edit.toolName,
            added: lines.addedCount, removed: lines.removedCount, hunks: hunks.map(Hunk.init))
    }

    // MARK: - encoding

    /// The template's `data`, within `limit` encoded bytes (the unit
    /// `CanvasPanel.render` counts in). Over it, the largest files' lines are
    /// left out, largest first, and the page says so for each; the file list
    /// stays whole. Run off the main actor: this is the expensive part.
    static func payload(_ document: Document, limit: Int) throws -> JSONValue {
        let encoder = JSONEncoder()
        var document = document
        var sizes: [Int]?
        while true {
            let value = JSONValue.object(["json": .string(String(decoding: try encoder.encode(document), as: UTF8.self))])
            let bytes = try value.encodedByteCount()
            guard bytes > limit else { return value }
            let fileSizes = try sizes ?? document.files.map { try encoder.encode($0).count }
            sizes = fileSizes
            guard omitLargest(&document, sizes: fileSizes, atLeast: bytes - limit) else { return value }
        }
    }

    /// Leaves out the largest files still shown until about `bytes` of them
    /// are gone; false when nothing was left to leave out.
    private static func omitLargest(_ document: inout Document, sizes: [Int], atLeast bytes: Int) -> Bool {
        var remaining = bytes
        var omittedAny = false
        let order = document.files.indices.sorted { sizes[$0] > sizes[$1] }
        for index in order where !document.files[index].omitted && remaining > 0 {
            document.files[index].omitted = true
            document.files[index].hunks = []
            remaining -= sizes[index]
            omittedAny = true
        }
        return omittedAny
    }
}

extension FileDiff.Status {
    /// What the Workspace list says for a file's status.
    var label: String {
        switch self {
        case .modified: return "Modified"
        case .added: return "Added"
        case .deleted: return "Deleted"
        case .renamed: return "Renamed"
        case .untracked: return "New"
        case .binary: return "Binary"
        }
    }

    /// The template's status name, which styles the label.
    var templateName: String {
        switch self {
        case .modified: return "modified"
        case .added: return "added"
        case .deleted: return "deleted"
        case .renamed: return "renamed"
        case .untracked: return "untracked"
        case .binary: return "binary"
        }
    }
}

/// `FileEdit` → `DiffHunk`s, the app's mapping, so `DiffViewKit` never sees
/// a wire type. Moved here from `ChangesWindow.swift` when its SwiftUI views
/// were retired (natter#214).
enum ChangeHunks {
    static func hunks(for edit: FileEdit) -> [DiffHunk] {
        let count = edit.replacements.count
        return edit.replacements.enumerated().map { index, replacement in
            DiffHunk(
                id: index,
                title: title(edit: edit, replacement: replacement, index: index, count: count),
                lines: LineDiff.lines(old: replacement.oldText, new: replacement.newText))
        }
    }

    /// The tool input carries a snippet, not the file, so the numbers in the
    /// gutter count from the snippet's first line — said here so they are not
    /// read as file line numbers.
    private static func title(
        edit: FileEdit, replacement: FileEdit.Replacement, index: Int, count: Int
    ) -> String? {
        switch edit.kind {
        case .write:
            return "Whole file — new contents"
        case .edit:
            var parts: [String] = []
            if count > 1 { parts.append("Replacement \(index + 1) of \(count)") }
            if replacement.replaceAll { parts.append("every occurrence") }
            parts.append("lines numbered from the start of the snippet")
            return parts.joined(separator: " · ")
        }
    }
}

/// A `present` step or `show_diff` as the diff template's `step` payload:
/// `{path, lines: {start, end}}`, nulls where absent.
enum DiffStep {
    static func payload(path: String?, lines: LineRange?) -> JSONValue {
        .object([
            "path": path.map(JSONValue.string) ?? .null,
            "lines": lines.map { .object(["start": .number(Double($0.start)), "end": .number(Double($0.end))]) } ?? .null,
        ])
    }
}
