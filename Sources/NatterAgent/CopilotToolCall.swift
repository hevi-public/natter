import Foundation
import NatterProtocol

/// The reads of an ACP tool-call object as Copilot writes one: which of
/// natter's tool names it is, what it is pointed at, and the file changes it
/// made (ADR 0023 decision 4).
///
/// ACP has no tool name. A call carries a `kind` (`execute`, `read`, `edit`,
/// …), a `title` written for a person, and the tool's `rawInput`. Everything
/// above this module names tools the way Claude Code does: the approval
/// phrasing picks its verb, its spoken object and its risk reading from
/// `"Bash"`, `"Read"`, `"Edit"`, and "always allow" remembers that name. So
/// the kind is mapped onto that vocabulary here, and the approval path is
/// unchanged: an `execute` call is announced, anchored and risk-checked
/// exactly as a Claude `Bash` call with the same command.
///
/// Shapes established against CLI 1.0.119 on 2026-12-02; the captures are in
/// `Tests/NatterAgentTests/Fixtures/copilot-acp`. A kind no capture produced
/// (`fetch`, `search`, `delete`, `move`) is mapped from ACP's own definition
/// of it and is not verified against Copilot.
enum CopilotToolCall {
    /// What an ask is about, in `PermissionAsk`'s terms, plus every path it
    /// names (for the private-folder refusal).
    struct Reading {
        var toolName: String
        var summary: String
        var rawArgument: String
        var rawArgumentIsStructured: Bool
        var paths: [String]
    }

    /// natter's name for a call of `kind`.
    ///
    /// An MCP tool is `mcp__<server>__<tool>`, as from Claude. Copilot titles
    /// the call `<server>-<tool>` and the ask for it `<tool>` alone, so the
    /// server is what the first has in front of the second. With no ask to
    /// compare, only the display server is recognised, by its own name; any
    /// other call of kind `other` keeps its title.
    static func toolName(kind: String, title: String, input: [String: Any], earlierTitle: String?) -> String {
        switch kind {
        case "execute": return "Bash"
        case "read": return input["pattern"] is String ? "Grep" : "Read"
        case "edit": return "Edit"
        case "search": return "Grep"
        case "fetch": return "WebFetch"
        case "delete": return "Delete"
        case "move": return "Move"
        default: break
        }
        let full = earlierTitle ?? title
        let displayPrefix = DisplayMCP.serverName + "-"
        if full.hasPrefix(displayPrefix), full.count > displayPrefix.count {
            return DisplayMCP.qualifiedName(String(full.dropFirst(displayPrefix.count)))
        }
        if let earlierTitle, !title.isEmpty, earlierTitle.hasSuffix("-" + title),
           earlierTitle.count > title.count + 1 {
            return "mcp__\(earlierTitle.dropLast(title.count + 1))__\(title)"
        }
        return full.isEmpty ? kind : full
    }

    /// The transcript line for a call that is not an edit, from its
    /// `tool_call` update. The argument is read the way an ask's is, so the
    /// line and the approval describe the call from the same fields.
    static func toolUse(call: [String: Any]) -> HarnessEvent {
        let input = normalized(call["rawInput"] as? [String: Any] ?? [:])
        let name = toolName(
            kind: call["kind"] as? String ?? "other", title: call["title"] as? String ?? "",
            input: input, earlierTitle: nil)
        let argument = ClaudePermissionRequest.rawArgument(input: input, toolName: name)
        return .toolUse(name: name, rawArgument: argument.text, rawArgumentIsStructured: argument.isStructured)
    }

    /// The transcript lines for a finished edit: one per file it changed,
    /// each with that file's change for the Changes window (ADR 0017).
    ///
    /// Read from the completed update's `diff` blocks, not from the call's
    /// input. The input's shape is the model's choice (a patch from one, an
    /// old and new string from another), while the blocks are Copilot's own
    /// and uniform: the path, the file's text before and its text after. So
    /// the line appears when the edit has run, after any approval, and an edit
    /// that failed or was denied shows as a line with no change, naming the
    /// first file its patch named when there was one (`fallbackPath`).
    ///
    /// The first file's edit keeps the call's id, the rest add their index,
    /// so each stays addressable (natter#190).
    static func editToolUses(id: String, fallbackPath: String, update: [String: Any]) -> [HarnessEvent] {
        let diffs = (update["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "diff" }
        let edits: [HarnessEvent] = diffs.enumerated().compactMap { index, diff in
            guard let path = diff["path"] as? String, !path.isEmpty,
                  let newText = diff["newText"] as? String
            else { return nil }
            let oldText = diff["oldText"] as? String ?? ""
            let name = oldText.isEmpty ? "Write" : "Edit"
            return .toolUse(
                name: name, rawArgument: path, rawArgumentIsStructured: false,
                fileEdit: FileEdit(
                    id: index == 0 ? id : "\(id)#\(index)", toolName: name,
                    kind: oldText.isEmpty ? .write : .edit, filePath: path,
                    replacements: [FileEdit.Replacement(oldText: oldText, newText: newText)]))
        }
        guard update["status"] as? String == "completed", !edits.isEmpty, edits.count == diffs.count else {
            return [.toolUse(name: "Edit", rawArgument: fallbackPath, rawArgumentIsStructured: false)]
        }
        return edits
    }

    /// The files a patch names, in order, each once. Empty for an input that
    /// is not a patch. Used only to name the file on the line of an edit that
    /// did not run; an ask names its own file.
    static func patchFiles(in rawInput: Any?) -> [String] {
        guard let patch = rawInput as? String else { return [] }
        var files: [String] = []
        for line in patch.split(separator: "\n", omittingEmptySubsequences: true) {
            for marker in ["*** Update File: ", "*** Add File: ", "*** Delete File: ", "*** Move to: "]
            where line.hasPrefix(marker) {
                let file = line.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
                if !file.isEmpty, !files.contains(file) { files.append(file) }
            }
        }
        return files
    }

    /// An ask's `toolCall`, read for the approval path.
    ///
    /// An edit is asked about one file at a time: a patch that changes two
    /// files raises two asks for the one call, each with its own `fileName`
    /// and `diff` (captured). An ask whose diff creates the file is a `Write`,
    /// so it is announced as writing a file and not as editing one.
    static func read(ask: [String: Any], earlierTitle: String?) -> Reading {
        let rawInput = ask["rawInput"] as? [String: Any] ?? [:]
        let input = normalized(rawInput)
        let kind = ask["kind"] as? String ?? "other"
        var name = toolName(
            kind: kind, title: ask["title"] as? String ?? "", input: input, earlierTitle: earlierTitle)
        if kind == "edit", (rawInput["diff"] as? String)?.contains("\ncreate file mode ") == true {
            name = "Write"
        }

        var paths: [String] = []
        func add(_ path: String?) {
            if let path, !path.isEmpty, !paths.contains(path) { paths.append(path) }
        }
        add(rawInput["fileName"] as? String)
        add(rawInput["path"] as? String)
        for location in ask["locations"] as? [[String: Any]] ?? [] { add(location["path"] as? String) }

        let argument = ClaudePermissionRequest.rawArgument(input: input, toolName: name)
        return Reading(
            toolName: name,
            summary: ClaudePermissionRequest.summarize(description: nil, input: input),
            rawArgument: argument.text, rawArgumentIsStructured: argument.isStructured, paths: paths)
    }

    /// Copilot's `fileName` under the key the shared argument reads know
    /// (`file_path`), and without the `diff` an edit's ask carries: the
    /// summary would otherwise fall back to printing it.
    private static func normalized(_ input: [String: Any]) -> [String: Any] {
        guard let fileName = input["fileName"] as? String else { return input }
        var input = input
        input["file_path"] = fileName
        input["fileName"] = nil
        input["diff"] = nil
        return input
    }
}
