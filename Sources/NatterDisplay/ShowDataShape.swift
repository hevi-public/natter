import Foundation
import NatterProtocol

/// Each template's data shape beyond "an object with these string keys"
/// (ADR 0019 item 3, natter#215, 2026-10-03): the check `ShowCall` makes so
/// the agent reads what is wrong from `show` itself. A page that rejects its
/// data later can only show "This panel couldn't be rendered." and the agent
/// is never told (ADR 0019 item 2(h)), so everything the page would refuse is
/// refused here first.
///
/// It mirrors each template's `normalise` in its `*-logic.js` rule for rule,
/// with the same words, and `CanvasShapeAgreementTests` (NatterCompositionTests)
/// runs one table of cases through both and compares the verdicts and the
/// messages. Adding a template is one more case in `problem(in:template:)`
/// and one more function here.
enum ShowDataShape {
    /// The first rule `fields` breaks, worded for the agent, or nil when
    /// `fields` has the template's shape.
    static func problem(in fields: [String: JSONValue], template: CanvasTemplateName) -> String? {
        switch template {
        case .markdown: return nil // its one string key is `requiredStringKeys`
        // natter's own readings, never the agent's data: `ShowCall.validate`
        // refuses these names (`isAgentSelectable`) before it asks for a shape.
        case .diff, .code: return nil
        case .graph: return graph(fields)
        }
    }

    // MARK: - graph

    private static func graph(_ data: [String: JSONValue]) -> String? {
        guard case .array(let nodes)? = data["nodes"] else { return "data.nodes must be an array" }
        if nodes.isEmpty { return "data.nodes is empty" }
        if let problem = tooMany(nodes.count, of: "nodes", limit: CanvasDataLimits.graphNodes) { return problem }
        var ids = Set<[UInt8]>()
        for (at, node) in nodes.enumerated() {
            guard case .object(let fields) = node else { return "nodes[\(at)] must be an object" }
            guard case .string(let id)? = fields["id"], !id.isEmpty else {
                return "nodes[\(at)].id must be a non-empty string"
            }
            if !ids.insert(exact(id)).inserted { return "nodes[\(at)].id repeats \(quote(id))" }
            if let problem = optionalText(fields["label"], "nodes[\(at)].label")
                ?? optionalText(fields["group"], "nodes[\(at)].group") { return problem }
        }
        guard let rawEdges = data["edges"], !isAbsent(rawEdges) else { return nil }
        guard case .array(let edges) = rawEdges else { return "data.edges must be an array" }
        if let problem = tooMany(edges.count, of: "edges", limit: CanvasDataLimits.graphEdges) { return problem }
        for (at, edge) in edges.enumerated() {
            guard case .object(let fields) = edge else { return "edges[\(at)] must be an object" }
            for end in ["from", "to"] {
                guard case .string(let id)? = fields[end] else { return "edges[\(at)].\(end) must be a string" }
                if !ids.contains(exact(id)) { return "edges[\(at)].\(end) \(quote(id)) is not a node id" }
            }
            if let problem = optionalText(fields["label"], "edges[\(at)].label") { return problem }
        }
        return nil
    }

    // MARK: - what the templates share

    /// A string as its bytes. Ids are compared exactly, as the page compares
    /// them (JavaScript strings are equal when their code units are): Swift's
    /// own `String` equality treats "\u{E9}" and "e\u{301}" as one id, and a
    /// tool that did would accept an edge to a node the page cannot find.
    private static func exact(_ text: String) -> [UInt8] {
        Array(text.utf8)
    }

    /// An optional field is absent or null; the agent may send either.
    private static func isAbsent(_ value: JSONValue?) -> Bool {
        value == nil || value == .null
    }

    /// nil when `value` is absent, null or a string.
    private static func optionalText(_ value: JSONValue?, _ name: String) -> String? {
        if isAbsent(value) { return nil }
        if case .string? = value { return nil }
        return "\(name) must be a string"
    }

    private static func tooMany(_ count: Int, of name: String, limit: Int) -> String? {
        count > limit ? "data.\(name) has \(count) entries; the limit is \(limit)" : nil
    }

    /// A short, one-line quotation of agent text for an error message: runs
    /// of whitespace become one space, and past 40 code points it is cut with
    /// an ellipsis (`quote` in `canvas-logic.js` does the same).
    private static func quote(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let scalars = Array(line.unicodeScalars)
        guard scalars.count > 40 else { return "\"\(line)\"" }
        var cut = String.UnicodeScalarView()
        cut.append(contentsOf: scalars.prefix(39))
        return "\"\(String(cut))\u{2026}\""
    }
}
