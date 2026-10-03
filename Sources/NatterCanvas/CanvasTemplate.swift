import Foundation
import NatterProtocol

/// One template of the kit (ADR 0019 item 3): an entry document under
/// `DisplayKit/` and the largest `data` it takes.
///
/// Every template page follows one contract: it defines
/// `window.natterCanvas.render(data)` and `window.natterCanvas.step(payload)`,
/// which natter calls through `callAsyncJavaScript` in the page world
/// (`CanvasPanel.render`/`step`), and it reports status as the
/// `natter-canvas-status` event (`CanvasStatusBridge`). Templates put data
/// into the page as text and attributes, never as HTML (ADR 0019 item 3).
public struct CanvasTemplate: Sendable, Hashable {
    public let id: String
    /// Path under the kit root, e.g. `templates/markdown/index.html`.
    public let entryDocument: String
    /// Largest encoded `data` this template accepts (`JSONValue.encodedByteCount`).
    public let maxDataBytes: Int

    public init(id: String, entryDocument: String, maxDataBytes: Int) {
        self.id = id
        self.entryDocument = entryDocument
        self.maxDataBytes = maxDataBytes
    }

    /// natter's own self-test page (`templates/selftest/`), for NatterCanvas's
    /// tests and `natter canvas-check`. Deliberately not in `builtIn`: the
    /// agent can never select it.
    public static let selftest = CanvasTemplate(
        id: "selftest", entryDocument: "templates/selftest/index.html", maxDataBytes: 64 * 1024)
}

/// The templates the agent may choose, by id.
public struct CanvasTemplateRegistry: Sendable {
    private let byID: [String: CanvasTemplate]

    /// Traps on a duplicate id: two entries for one id is a programming error.
    public init(_ templates: [CanvasTemplate]) {
        byID = Dictionary(uniqueKeysWithValues: templates.map { ($0.id, $0) })
    }

    public subscript(id: String) -> CanvasTemplate? { byID[id] }

    /// The template for a name the agent may choose (natter#206 phase B).
    public subscript(name: CanvasTemplateName) -> CanvasTemplate? { byID[name.rawValue] }

    public var templates: [CanvasTemplate] { byID.values.sorted { $0.id < $1.id } }

    /// The extension point. A template is added by adding its kit files, one
    /// `CanvasTemplateName` case (NatterProtocol) and ONE line here
    /// (natter#206 `markdown`, #214 `diff`, #205 `code`, #215
    /// `graph`/`chart`/`timeline`); `CanvasTemplateRegistryTests` fails
    /// until every name has its line. Empty in natter#206 phase A; phase B
    /// (2026-10-03) adds `markdown`, whose limit is the `show` tool's own, so
    /// a call the tool accepts is never refused again by `render`. natter#215
    /// adds the d3 templates with the same limit.
    public static let builtIn = CanvasTemplateRegistry([
        CanvasTemplate(
            id: CanvasTemplateName.markdown.rawValue, entryDocument: "templates/markdown/index.html",
            maxDataBytes: DisplayLimits.maxShowDataBytes),
        // natter#214: natter's own diff, never the agent's (`isAgentSelectable`),
        // so not bound by the show tool's cap. Its data is one encoded string,
        // `{"json": …}`.
        CanvasTemplate(
            id: CanvasTemplateName.diff.rawValue, entryDocument: "templates/diff/index.html",
            maxDataBytes: diffMaxDataBytes),
        // natter#205: a workspace file natter read itself (`show_file`), never
        // the agent's data (`isAgentSelectable`). Its data is `{path, text}`
        // or `{path, notice}`.
        CanvasTemplate(
            id: CanvasTemplateName.code.rawValue, entryDocument: "templates/code/index.html",
            maxDataBytes: codeMaxDataBytes),
        CanvasTemplate(
            id: CanvasTemplateName.graph.rawValue, entryDocument: "templates/graph/index.html",
            maxDataBytes: DisplayLimits.maxShowDataBytes),
        CanvasTemplate(
            id: CanvasTemplateName.chart.rawValue, entryDocument: "templates/chart/index.html",
            maxDataBytes: DisplayLimits.maxShowDataBytes),
        CanvasTemplate(
            id: CanvasTemplateName.timeline.rawValue, entryDocument: "templates/timeline/index.html",
            maxDataBytes: DisplayLimits.maxShowDataBytes),
    ])

    /// The diff template's data limit (natter#214, 2026-10-03): 32 MiB of
    /// encoded data, about five and a half times the largest diff measured
    /// (5.8 MB, NatterCanvas README). Past it natter leaves the largest
    /// files' lines out rather than failing the whole panel.
    public static let diffMaxDataBytes = 32 * 1024 * 1024

    /// The code template's data limit (natter#205, 2026-10-03): 2 MiB, room
    /// for the largest file natter reads for display (256 KiB, NatterApp's
    /// `WorkspaceFile.maxBytes`) even if every byte were escaped as `\u00XX`.
    public static let codeMaxDataBytes = 2 * 1024 * 1024
}
