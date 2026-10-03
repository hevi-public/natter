import Foundation
import NatterProtocol

/// One `show` call (ADR 0019 item 6, natter#206 phase B, 2026-10-03): a
/// template, its data, and optionally the panel to draw into and a title.
///
/// Checked twice, by the same rules: by `DisplayMCPServer` before anything
/// reaches the socket, so the agent reads what was wrong as an `isError`
/// result, and by `DisplaySocketServer` before the app sees the command, so
/// a token holder that skips the helper is held to the same limits.
public struct ShowCall: Sendable, Equatable {
    /// Always a `.show`.
    public let command: DisplayCommand
    /// The panel the agent named, or nil for a fresh one.
    public let panel: PanelID?

    /// What was wrong with a call, worded for the agent.
    public enum Problem: Error, Sendable, Equatable {
        case unknownTemplate(String)
        /// A template natter feeds itself (natter#214): `diff`.
        case reservedTemplate(CanvasTemplateName)
        case invalidPanel
        case reservedPanel
        case titleNotAString
        case titleTooLong
        case dataNotAnObject(CanvasTemplateName)
        case missingString(key: String, template: CanvasTemplateName)
        case dataTooLarge(bytes: Int)
        case dataNotJSON
        case notAShow

        public var message: String {
            switch self {
            case .unknownTemplate(let name):
                let known = CanvasTemplateName.agentSelectable.map(\.rawValue).joined(separator: ", ")
                return "unknown template \"\(name)\"; the templates are: \(known)"
            case .reservedTemplate(let template):
                return "the \(template.rawValue) template shows natter's own reading of the workspace and "
                    + "cannot be chosen; use show_diff or present"
            case .invalidPanel:
                return "panel must be 1 to 64 letters, digits, '-', '_' or '.', and must not start with '.'"
            case .reservedPanel:
                return "panel \"\(PanelID.changes.rawValue)\" is the workspace diff (use show_diff); name another panel"
            case .titleNotAString:
                return "title must be a string"
            case .titleTooLong:
                return "title is longer than \(DisplayLimits.maxTitleCharacters) characters"
            case .dataNotAnObject(let template):
                return "data must be a JSON object; for \(template.rawValue): \(template.dataDescription)"
            case .missingString(let key, let template):
                return "data.\(key) must be a string for the \(template.rawValue) template"
            case .dataTooLarge(let bytes):
                return "data is \(bytes) bytes encoded; the limit is \(DisplayLimits.maxShowDataBytes) bytes (240 KiB)"
            case .dataNotJSON:
                return "data must be JSON with finite numbers"
            case .notAShow:
                return "not a show command"
            }
        }
    }

    /// The tool's raw arguments, as the MCP request carried them.
    public static func parse(arguments: [String: Any]) -> Result<ShowCall, Problem> {
        let rawTemplate = arguments["template"] as? String ?? String(describing: arguments["template"] ?? "")
        guard let template = CanvasTemplateName(rawValue: rawTemplate) else {
            return .failure(.unknownTemplate(rawTemplate))
        }
        guard let data = JSONValue(foundation: arguments["data"]) else { return .failure(.dataNotJSON) }
        var panel: PanelID?
        if let rawPanel = arguments["panel"] {
            guard let name = rawPanel as? String else { return .failure(.invalidPanel) }
            panel = PanelID(rawValue: name)
        }
        var title: String?
        if let rawTitle = arguments["title"] {
            guard let text = rawTitle as? String else { return .failure(.titleNotAString) }
            title = text
        }
        let command = DisplayCommand.show(template: template, data: data, title: title)
        if let problem = validate(command, panel: panel) { return .failure(problem) }
        return .success(ShowCall(command: command, panel: panel))
    }

    /// Every rule a `show` is held to; nil when it passes.
    public static func validate(_ command: DisplayCommand, panel: PanelID?) -> Problem? {
        guard case .show(let template, let data, let title) = command else { return .notAShow }
        // natter#214: checked here, not only in `parse`, because `diff` is a
        // name that decodes on the socket; this is the rule the socket runs.
        guard template.isAgentSelectable else { return .reservedTemplate(template) }
        if let panel {
            if panel == .changes { return .reservedPanel }
            if !panel.isCanvasPanel { return .invalidPanel }
        }
        if let title, title.count > DisplayLimits.maxTitleCharacters { return .titleTooLong }
        return dataProblem(data, template: template)
    }

    private static func dataProblem(_ data: JSONValue, template: CanvasTemplateName) -> Problem? {
        guard case .object(let fields) = data else { return .dataNotAnObject(template) }
        for key in template.requiredStringKeys {
            guard case .string? = fields[key] else { return .missingString(key: key, template: template) }
        }
        guard let bytes = try? data.encodedByteCount() else { return .dataNotJSON }
        return bytes > DisplayLimits.maxShowDataBytes ? .dataTooLarge(bytes: bytes) : nil
    }
}
