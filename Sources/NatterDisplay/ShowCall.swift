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
        /// A shape rule a template states beyond its string keys (natter#215,
        /// `ShowDataShape`); `detail` is the rule, worded as the page words it.
        case badShape(template: CanvasTemplateName, detail: String)
        case dataTooLarge(bytes: Int)
        case dataNotJSON
        case notAShow

        public var message: String {
            switch self {
            case .unknownTemplate(let name):
                let known = CanvasTemplateName.agentSelectable.map(\.rawValue).joined(separator: ", ")
                return "unknown template \"\(name)\"; the templates are: \(known)"
            case .reservedTemplate(let template):
                // natter#205: `code` is opened by show_file, `diff` by show_diff or present.
                let instead = template == .code ? "use show_file" : "use show_diff or present"
                return "the \(template.rawValue) template shows natter's own reading of the workspace and "
                    + "cannot be chosen; \(instead)"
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
            case .badShape(let template, let detail):
                return "\(detail); for \(template.rawValue): \(template.dataDescription)"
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

    /// Size first, so an oversized call is always told it is oversized (and
    /// never walked for a shape it could not have), then the template's string
    /// keys, then its shape.
    private static func dataProblem(_ data: JSONValue, template: CanvasTemplateName) -> Problem? {
        guard case .object(let fields) = data else { return .dataNotAnObject(template) }
        guard let bytes = try? data.encodedByteCount() else { return .dataNotJSON }
        if bytes > DisplayLimits.maxShowDataBytes { return .dataTooLarge(bytes: bytes) }
        for key in template.requiredStringKeys {
            guard case .string? = fields[key] else { return .missingString(key: key, template: template) }
        }
        if let detail = ShowDataShape.problem(in: fields, template: template) {
            return .badShape(template: template, detail: detail)
        }
        return nil
    }
}

/// One `show_file` call (natter#205): a workspace path, optionally a range of
/// lines to highlight and a panel to replace.
///
/// Checked like `ShowCall`, twice, by the same rules: by `DisplayMCPServer`
/// before the socket, and by `DisplaySocketServer` before the handler. These
/// are rules about the call's shape only. Whether natter may read the path
/// is decided by `ReadScope.resolve` in the handler (`VoiceSession`), which
/// knows the conversation's workspace and private folders, and again by the
/// app before it reads.
public struct ShowFileCall: Sendable, Equatable {
    /// Always a `.showFile`.
    public let command: DisplayCommand
    /// The panel the agent named, or nil for a fresh one.
    public let panel: PanelID?

    /// What was wrong with a call, worded for the agent.
    public enum Problem: Error, Sendable, Equatable {
        case missingPath
        case pathTooLong
        case invalidLines
        case invalidPanel
        case reservedPanel
        case notAShowFile

        public var message: String {
            switch self {
            case .missingPath:
                return "show_file needs `path`: a non-empty file path relative to the workspace"
            case .pathTooLong:
                return "`path` is longer than \(DisplayLimits.maxFilePathBytes) bytes"
            case .invalidLines:
                return #"`lines` must be a string like "12" or "12-18": 1-based line numbers, the first no greater than the last"#
            case .invalidPanel:
                return ShowCall.Problem.invalidPanel.message
            case .reservedPanel:
                return ShowCall.Problem.reservedPanel.message
            case .notAShowFile:
                return "not a show_file command"
            }
        }
    }

    /// The tool's raw arguments, as the MCP request carried them.
    public static func parse(arguments: [String: Any]) -> Result<ShowFileCall, Problem> {
        guard let path = arguments["path"] as? String else { return .failure(.missingPath) }
        var lines: LineRange?
        switch arguments["lines"] {
        case nil, is NSNull: lines = nil
        case let text as String:
            guard let range = LineRange(parsing: text) else { return .failure(.invalidLines) }
            lines = range
        default: return .failure(.invalidLines)
        }
        var panel: PanelID?
        if let rawPanel = arguments["panel"] {
            guard let name = rawPanel as? String else { return .failure(.invalidPanel) }
            panel = PanelID(rawValue: name)
        }
        let command = DisplayCommand.showFile(path: path, lines: lines)
        if let problem = validate(command, panel: panel) { return .failure(problem) }
        return .success(ShowFileCall(command: command, panel: panel))
    }

    /// Every shape rule a `show_file` is held to; nil when it passes.
    public static func validate(_ command: DisplayCommand, panel: PanelID?) -> Problem? {
        guard case .showFile(let path, _) = command else { return .notAShowFile }
        if path.isEmpty || path.contains("\u{0}") { return .missingPath }
        if path.utf8.count > DisplayLimits.maxFilePathBytes { return .pathTooLong }
        if let panel {
            if panel == .changes { return .reservedPanel }
            if !panel.isCanvasPanel { return .invalidPanel }
        }
        return nil
    }
}
