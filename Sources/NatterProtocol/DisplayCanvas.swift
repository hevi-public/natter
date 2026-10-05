import Foundation

// MARK: - the canvas half of the display wire (ADR 0019, natter#206 phase B)
//
// The values `DisplayCommand.show` carries and the limits on them. They live
// here, not in NatterCanvas, because NatterDisplay (the MCP helper and the
// socket) must refuse a bad call before it reaches the app, and it cannot
// import NatterCanvas; NatterProtocol is the leaf both reach.

/// The templates the agent may choose (ADR 0019 item 3), closed on purpose:
/// an unknown name is refused by the `show` tool with a clear error, and
/// does not even decode on the socket. Adding a template is its kit files,
/// one case here, and one entry in NatterCanvas's
/// `CanvasTemplateRegistry.builtIn` (a test there fails until every case has
/// one). natter#214, #205 and #215 add `diff`, `code`, `graph`, `chart` and
/// `timeline`; natter#215's three each have a shape check in NatterDisplay's
/// `ShowDataShape` and their counts in `CanvasDataLimits`.
///
/// *natter#214, 2026-10-03:* not every name is the agent's to choose.
/// `diff` renders natter's own `git diff` in the Workspace tab, fed by
/// reference from natter's read (ADR 0019 item 8), so `show` refuses it
/// (`isAgentSelectable`) and the tool's schema never offers it.
public enum CanvasTemplateName: String, Codable, Sendable, CaseIterable {
    case markdown
    case diff
    /// A workspace file natter read itself (natter#205), opened by `show_file`.
    case code
    case graph
    case chart
    case timeline

    /// Whether the agent may name this template in `show`. A template natter
    /// feeds itself is not: an agent drawing into it could pass its own
    /// data off as natter's reading of the workspace.
    public var isAgentSelectable: Bool {
        switch self {
        case .markdown, .graph, .chart, .timeline: return true
        case .diff, .code: return false
        }
    }

    /// The templates the `show` tool offers, in declaration order.
    public static var agentSelectable: [CanvasTemplateName] { allCases.filter(\.isAgentSelectable) }

    /// The panel title when the agent gives none.
    public var defaultTitle: String {
        switch self {
        case .markdown: return "Markdown"
        case .diff: return "Diff"
        case .code: return "File"
        case .graph: return "Graph"
        case .chart: return "Chart"
        case .timeline: return "Timeline"
        }
    }

    /// The `data` shape, as the `show` tool's description states it to the model.
    public var dataDescription: String {
        switch self {
        case .markdown:
            return #"{"markdown": string} — a document, notes or a summary, rendered as Markdown; "#
                + "raw HTML in it is shown as text, links are not followed, remote images do not load"
        case .diff:
            return "natter's own workspace diff; not available to show (use show_diff or present)"
        case .code:
            return "a workspace file natter reads itself; not available to show (use show_file)"
        case .graph:
            return #"{"nodes": [{"id": string, "label"?: string, "group"?: string}], "#
                + #""edges"?: [{"from": id, "to": id, "label"?: string}]} — a directed graph (modules, calls) "#
                + "drawn top to bottom: an edge points down from `from` to `to`, so the dependent or caller is "
                + "`from`; nodes sharing a group share a colour; at most \(CanvasDataLimits.graphNodes) nodes and "
                + "\(CanvasDataLimits.graphEdges) edges"
        case .chart:
            return #"{"kind"?: "line" | "bar", "x"?: {"label": string}, "y"?: {"label": string}, "#
                + #""series": [{"name": string, "points": [[x, y], ...]}]} — timings, counts or any numbers by x; "#
                + "x is a number or a string category (one kind throughout; bars treat every x as a category) "
                + "and y a number; at most \(CanvasDataLimits.chartSeries) series of "
                + "\(CanvasDataLimits.chartPointsPerSeries) points each"
        case .timeline:
            return #"{"events": [{"label": string, "start": t, "end"?: t, "lane"?: string}], "unit"?: string} — "#
                + "a trace or a schedule over time; t is a number (in the unit `unit` names, such as ms) or an "
                + #"ISO-8601 time string like "2026-10-03T09:30:00Z" (UTC when it has no offset), one kind "#
                + "throughout; an event without `end` is an instant; events with the same lane share a group "
                + "of rows; at most \(CanvasDataLimits.timelineEvents) events"
        }
    }

    /// Keys `data` must hold, each with a string value. Checked before the
    /// call reaches the app, so a malformed call fails as a tool error the
    /// agent can read rather than as a panel that cannot render.
    public var requiredStringKeys: [String] {
        switch self {
        case .markdown: return ["markdown"]
        case .diff: return ["json"]
        case .code: return ["path"]
        case .graph, .chart, .timeline: return []
        }
    }
}

/// The bounds on one `show` call and on the panels it opens (ADR 0019 item 8,
/// decided 2026-10-03 for natter#206).
public enum DisplayLimits {
    /// Largest encoded `data` (`JSONValue.encodedByteCount`) one call may
    /// carry. Below the display socket's 256 KiB line cap, so the token,
    /// template, panel and title always fit beside it.
    public static let maxShowDataBytes = 240 * 1024
    /// Longest title, in characters. Rendered as plain text in native chrome.
    public static let maxTitleCharacters = 80
    /// Canvas panels open at once per session; a ninth closes the least
    /// recently shown.
    public static let maxCanvasPanels = 8
    /// Largest encoded `focus` one `present` step may carry for a canvas
    /// panel (natter#205): a small object naming lines, a node or a point,
    /// never content. Not counted in the replay ring's `show` budget, so its
    /// worst case is this many bytes per retained envelope.
    public static let maxStepFocusBytes = 4 * 1024
    /// Longest `show_file` path, in UTF-8 bytes — `PATH_MAX` (natter#205).
    public static let maxFilePathBytes = 1024
}

extension PanelID {
    /// The alphabet a canvas panel's name is drawn from: 1–64 ASCII letters,
    /// digits, `-`, `_` and `.`, not starting with `.`. The same rule as
    /// NatterCanvas's in-memory document names (`CanvasDocumentName`, which
    /// calls this), so a panel name never needs escaping and can never
    /// spell a path.
    public static func isValidCanvasName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 64, name.first != "." else { return false }
        return name.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "-_.".unicodeScalars.contains(scalar))
        }
    }

    /// Whether `show` may draw into this panel: a valid name, and not
    /// `changes`, which stays the Workspace (native diff) tab.
    public var isCanvasPanel: Bool {
        self != .changes && Self.isValidCanvasName(rawValue)
    }

    /// A fresh canvas panel id, for a `show` that names none.
    public static func mintCanvas() -> PanelID {
        let suffix = (0..<8).map { _ in "0123456789abcdef".randomElement()! }
        return PanelID(rawValue: "panel-" + String(suffix))
    }
}
