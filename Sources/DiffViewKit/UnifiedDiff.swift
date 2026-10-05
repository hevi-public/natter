import Foundation

/// One file's worth of a `git diff`.
public struct FileDiff: Identifiable, Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        case modified
        case added
        case deleted
        case renamed(from: String)
        /// Not yet known to git (`ls-files --others`); shown as all-added.
        case untracked
        /// Git reported "Binary files … differ", or the file could not be read
        /// as text; there are no lines to show.
        case binary
    }

    public var id: String { path }
    /// Relative to the directory the diff was taken in.
    public let path: String
    public let status: Status
    public let hunks: [DiffHunk]

    public init(path: String, status: Status, hunks: [DiffHunk]) {
        self.path = path
        self.status = status
        self.hunks = hunks
    }

    public var lines: [DiffLine] { hunks.flatMap(\.lines) }
    public var fileName: String { (path as NSString).lastPathComponent }
    /// The folder part of `path`, empty for a file at the top level.
    public var directory: String { (path as NSString).deletingLastPathComponent }
}

/// Reads `git diff` output (the default a/ b/ prefixes, no colour) into
/// `FileDiff`s, with the real file line numbers from each `@@` header.
///
/// This is the Changes window's workspace view (ADR 0017, amended
/// 2026-09-28): the agent changes files through Bash as often as through
/// Edit, so the only complete record of what changed is the working tree.
public enum UnifiedDiff {
    public static func parse(_ text: String) -> [FileDiff] {
        var files: [FileDiff] = []
        var current: Builder?
        var oldLine = 0
        var newLine = 0

        func finish() {
            if let built = current?.build() { files.append(built) }
            current = nil
        }

        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix("diff --git ") {
                finish()
                current = Builder(headerPath: headerPath(line))
                continue
            }
            guard var file = current else { continue }
            defer { current = file }

            if file.inHunk {
                if line.hasPrefix(" ") {
                    file.append(DiffLine(kind: .context, text: String(line.dropFirst()),
                                         oldNumber: oldLine, newNumber: newLine))
                    oldLine += 1; newLine += 1
                    continue
                } else if line.hasPrefix("-") {
                    file.append(DiffLine(kind: .removed, text: String(line.dropFirst()),
                                         oldNumber: oldLine, newNumber: nil))
                    oldLine += 1
                    continue
                } else if line.hasPrefix("+") {
                    file.append(DiffLine(kind: .added, text: String(line.dropFirst()),
                                         oldNumber: nil, newNumber: newLine))
                    newLine += 1
                    continue
                } else if line.hasPrefix("\\") {
                    continue   // "\ No newline at end of file"
                }
            }

            if line.hasPrefix("@@"), let header = hunkHeader(line) {
                file.startHunk(title: line)
                (oldLine, newLine) = header
            } else if line.hasPrefix("new file mode") {
                file.status = .added
            } else if line.hasPrefix("deleted file mode") {
                file.status = .deleted
            } else if line.hasPrefix("rename from ") {
                file.renamedFrom = String(line.dropFirst("rename from ".count))
            } else if line.hasPrefix("rename to ") {
                file.headerPath = String(line.dropFirst("rename to ".count))
            } else if line.hasPrefix("Binary files ") {
                file.status = .binary
            } else if line.hasPrefix("+++ "), let path = diffPath(line.dropFirst(4)) {
                file.headerPath = path
            }
        }
        finish()
        return files
    }

    /// `@@ -12,7 +12,8 @@ …` → (12, 12). A count-less range (`-3`) is one line.
    static func hunkHeader(_ line: String) -> (old: Int, new: Int)? {
        let parts = line.split(separator: " ")
        guard parts.count >= 3,
              parts[1].hasPrefix("-"), parts[2].hasPrefix("+"),
              let old = Int(parts[1].dropFirst().split(separator: ",").first ?? ""),
              let new = Int(parts[2].dropFirst().split(separator: ",").first ?? "")
        else { return nil }
        return (old, new)
    }

    /// The b/ side of `diff --git a/x b/x`. Only a fallback: a quoted or
    /// space-containing path is read properly from `+++`/`rename to` later.
    private static func headerPath(_ line: String) -> String {
        guard let range = line.range(of: " b/", options: .backwards) else {
            return String(line.dropFirst("diff --git ".count))
        }
        return String(line[range.upperBound...])
    }

    /// `b/path`, `"b/p\303\244th"` or `/dev/null` from a `+++` line.
    private static func diffPath(_ raw: Substring) -> String? {
        var path = String(raw)
        if path.hasPrefix("\""), path.hasSuffix("\""), path.count >= 2 {
            path = unquote(String(path.dropFirst().dropLast()))
        }
        if path == "/dev/null" { return nil }
        if path.hasPrefix("b/") { path.removeFirst(2) }
        return path
    }

    /// Git's C-style quoting: backslash escapes and octal bytes.
    private static func unquote(_ text: String) -> String {
        var bytes: [UInt8] = []
        var iterator = Array(text.utf8).makeIterator()
        while let byte = iterator.next() {
            guard byte == UInt8(ascii: "\\"), let next = iterator.next() else {
                bytes.append(byte); continue
            }
            switch next {
            case UInt8(ascii: "n"): bytes.append(0x0A)
            case UInt8(ascii: "t"): bytes.append(0x09)
            case UInt8(ascii: "0")...UInt8(ascii: "7"):
                var value = Int(next - UInt8(ascii: "0"))
                for _ in 0..<2 {
                    guard let digit = iterator.next() else { break }
                    value = value * 8 + Int(digit &- UInt8(ascii: "0"))
                }
                bytes.append(UInt8(truncatingIfNeeded: value))
            default: bytes.append(next)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private struct Builder {
        var headerPath: String
        var status: FileDiff.Status = .modified
        var renamedFrom: String?
        var hunks: [DiffHunk] = []
        var lines: [DiffLine] = []
        var title: String?
        var inHunk = false

        init(headerPath: String) { self.headerPath = headerPath }

        mutating func startHunk(title: String) {
            closeHunk()
            self.title = title
            inHunk = true
        }

        mutating func append(_ line: DiffLine) { lines.append(line) }

        mutating func closeHunk() {
            guard inHunk else { return }
            hunks.append(DiffHunk(id: hunks.count, title: title, lines: lines))
            lines = []
            title = nil
            inHunk = false
        }

        mutating func build() -> FileDiff {
            closeHunk()
            var finalStatus = status
            if let renamedFrom, status == .modified { finalStatus = .renamed(from: renamedFrom) }
            return FileDiff(path: headerPath, status: finalStatus, hunks: hunks)
        }
    }
}
