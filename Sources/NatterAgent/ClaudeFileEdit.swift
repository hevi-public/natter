import Foundation
import NatterProtocol

/// Reads a Claude Code file-editing tool call's `input` object as a `FileEdit`,
/// for the Changes window (ADR 0017).
///
/// The adapter's job for the same reason `ClaudePermissionRequest` is: the key
/// names (`file_path`, `old_string`, `edits`, …) are Claude Code's, and nothing
/// above this module should have to know them. Established against Claude
/// Code's own tool schemas for Edit, MultiEdit and Write, 2026-09-27; not yet
/// against a captured line of each (the only captured `tool_use` line is a
/// Bash call), so the fixtures in `ClaudeCLIHarnessParseTests` are hand-built.
public enum ClaudeFileEdit {
    /// nil for any tool that is not a file edit, for a call with no id (an
    /// edit the window could not address later is not worth half-showing), and
    /// for an input missing the fields that make it one.
    public static func fileEdit(
        id: String?, toolName: String, input: [String: Any]
    ) -> FileEdit? {
        guard let id, !id.isEmpty,
              let path = input["file_path"] as? String, !path.isEmpty
        else { return nil }
        let replacements: [FileEdit.Replacement]
        let kind: FileEdit.Kind
        switch toolName {
        case "Edit":
            guard let one = replacement(input) else { return nil }
            (kind, replacements) = (.edit, [one])
        case "MultiEdit":
            guard let edits = input["edits"] as? [[String: Any]] else { return nil }
            let parsed = edits.compactMap(replacement)
            // All or nothing: showing some of the replacements as if they were
            // the whole call would misdescribe it.
            guard !parsed.isEmpty, parsed.count == edits.count else { return nil }
            (kind, replacements) = (.edit, parsed)
        case "Write":
            guard let content = input["content"] as? String else { return nil }
            (kind, replacements) = (.write, [FileEdit.Replacement(oldText: "", newText: content)])
        default:
            return nil
        }
        return FileEdit(
            id: id, toolName: toolName, kind: kind, filePath: path, replacements: replacements)
    }

    private static func replacement(_ object: [String: Any]) -> FileEdit.Replacement? {
        guard let old = object["old_string"] as? String,
              let new = object["new_string"] as? String
        else { return nil }
        return FileEdit.Replacement(
            oldText: old, newText: new, replaceAll: object["replace_all"] as? Bool ?? false)
    }
}
