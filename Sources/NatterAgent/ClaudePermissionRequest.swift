import Foundation
import NatterProtocol

/// The two reads of a `can_use_tool` request's raw `input` object: which value
/// the ask is *about*, and the one-line summary shown in the UI.
///
/// Moved here from `PermissionAsk`'s extension in ToolPermission.swift
/// (PR 2.2): they parse Claude's wire payload (`[String: Any]` straight out of
/// `JSONSerialization`), which makes them the adapter's job, not the approval
/// layer's. The phrasing half — `spokenAnnouncement`, the anchor, the risk
/// clauses — stays where it is and moves to NatterApprovals in PR 5.1; what
/// crosses between them is the already-parsed `PermissionAsk`.
public enum ClaudePermissionRequest {
    /// The value the narrator paraphrases and the fallback object is built
    /// from: what the tool is pointed at, ignoring the CLI's `description`.
    /// The description is a model-written sentence that is sometimes strange
    /// ("i'll push this up now yeah?"); paraphrasing it would launder that
    /// weirdness into the announcement instead of past it.
    /// `pattern` and `query` come BEFORE `path` here, unlike `summarize`'s
    /// order: what a Grep is looking FOR is the interesting half, and "search
    /// your files for Sources" names the haystack instead of the needle.
    ///
    /// The key scan is skipped for an MCP tool, whose whole object always
    /// comes back structured. Claude Code picks the keys of its own tools;
    /// an MCP server picks its own, so a `query` there is whatever that
    /// server means by the word, and matching one key threw the other
    /// fifteen away — `search_issues {"query": …, "owner": …}` reached the
    /// phrasing layer as a bare string and could never name what it acts on
    /// (natter#136, established 2026-09-19 against a captured `can_use_tool`
    /// request). Naming the operand of an MCP call is
    /// `NatterApprovals.StructuredOperand`'s job, and it needs the object.
    public static func rawArgument(
        input: [String: Any], toolName: String
    ) -> (text: String, isStructured: Bool) {
        if PermissionAsk.mcpParts(of: toolName) == nil {
            for key in ["command", "url", "pattern", "query", "file_path", "path", "prompt"] {
                if let value = input[key] as? String, !value.isEmpty {
                    return (value, false)
                }
            }
        }
        guard !input.isEmpty else { return ("", false) }
        // No key we recognize — an MCP tool's own argument object, typically.
        // Compact JSON rather than "key: value, key: value": the narrator
        // paraphrases JSON well and the prose-ish join badly (it read one
        // straight back as "Fixes #37, owner: hevi-public, repo: natter").
        // Nothing downstream speaks this verbatim; see spokenObjectFallback.
        guard let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8)
        else { return ("", false) }
        return (json, true)
    }

    /// One readable line describing the request, preferring the CLI's own
    /// description over guessing from the raw input. Falls back through the
    /// input keys that actually say something, then to compact JSON.
    public static func summarize(description: String?, input: [String: Any]) -> String {
        if let description, !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return truncate(description)
        }
        for key in ["command", "file_path", "path", "url", "query", "pattern", "prompt"] {
            if let value = input[key] as? String, !value.isEmpty {
                return truncate(value)
            }
        }
        guard !input.isEmpty else { return "(no arguments)" }
        let pairs = input.keys.sorted().compactMap { key -> String? in
            guard let value = input[key] else { return nil }
            return "\(key): \(String(describing: value))"
        }
        return truncate(pairs.joined(separator: ", "))
    }

    /// The same clamp the phrasing extension keeps for its 60-character spoken
    /// fallbacks (ToolPermission.swift); the two converge when phrasing moves
    /// to NatterApprovals in PR 5.1.
    private static func truncate(_ text: String, limit: Int = 140) -> String {
        let flat = text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard flat.count > limit else { return flat }
        return String(flat.prefix(limit - 1)) + "…"
    }
}
