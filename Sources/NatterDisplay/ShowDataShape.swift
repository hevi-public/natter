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
        case .chart: return chart(fields)
        case .timeline: return timeline(fields)
        }
    }

    // MARK: - graph

    private static func graph(_ data: [String: JSONValue]) -> String? {
        guard case .array(let nodes)? = data["nodes"] else { return "data.nodes must be an array" }
        if nodes.isEmpty { return "data.nodes is empty" }
        if let problem = tooMany(nodes.count, of: "nodes", limit: CanvasDataLimits.graphNodes) { return problem }
        var ids = Set<[UInt8]>()
        for (at, node) in nodes.enumerated() {
            if let problem = graphNode(node, at: at, ids: &ids) { return problem }
        }
        guard let rawEdges = data["edges"], !isAbsent(rawEdges) else { return nil }
        guard case .array(let edges) = rawEdges else { return "data.edges must be an array" }
        if let problem = tooMany(edges.count, of: "edges", limit: CanvasDataLimits.graphEdges) { return problem }
        for (at, edge) in edges.enumerated() {
            if let problem = graphEdge(edge, at: at, ids: ids) { return problem }
        }
        return nil
    }

    /// One node: an object with a unique non-empty string id and, if given, a string label and group.
    private static func graphNode(_ node: JSONValue, at: Int, ids: inout Set<[UInt8]>) -> String? {
        guard case .object(let fields) = node else { return "nodes[\(at)] must be an object" }
        guard case .string(let id)? = fields["id"], !id.isEmpty else { return "nodes[\(at)].id must be a non-empty string" }
        if !ids.insert(exact(id)).inserted { return "nodes[\(at)].id repeats \(quote(id))" }
        return optionalText(fields["label"], "nodes[\(at)].label") ?? optionalText(fields["group"], "nodes[\(at)].group")
    }

    /// One edge: an object whose `from` and `to` are ids of nodes, and, if given, a string label.
    private static func graphEdge(_ edge: JSONValue, at: Int, ids: Set<[UInt8]>) -> String? {
        guard case .object(let fields) = edge else { return "edges[\(at)] must be an object" }
        for end in ["from", "to"] {
            guard case .string(let id)? = fields[end] else { return "edges[\(at)].\(end) must be a string" }
            if !ids.contains(exact(id)) { return "edges[\(at)].\(end) \(quote(id)) is not a node id" }
        }
        return optionalText(fields["label"], "edges[\(at)].label")
    }

    // MARK: - chart

    /// What a chart's series share while they are checked: the kind of chart,
    /// the names seen so far, and the kind of x the first point had.
    private struct ChartState {
        let kind: String
        var names = Set<[UInt8]>()
        var xKind: String?
    }

    private static func chart(_ data: [String: JSONValue]) -> String? {
        var kind = "line"
        if let rawKind = data["kind"], !isAbsent(rawKind) {
            guard case .string(let named) = rawKind, named == "line" || named == "bar" else {
                return #"data.kind must be "line" or "bar""#
            }
            kind = named
        }
        for axis in ["x", "y"] {
            if let problem = axisProblem(data[axis], axis) { return problem }
        }
        guard case .array(let series)? = data["series"] else { return "data.series must be an array" }
        if series.isEmpty { return "data.series is empty" }
        if let problem = tooMany(series.count, of: "series", limit: CanvasDataLimits.chartSeries) { return problem }
        var state = ChartState(kind: kind)
        for (at, entry) in series.enumerated() {
            if let problem = chartSeries(entry, at: at, state: &state) { return problem }
        }
        return nil
    }

    /// One series: an object with a unique non-empty name and a list of points.
    private static func chartSeries(_ entry: JSONValue, at: Int, state: inout ChartState) -> String? {
        guard case .object(let fields) = entry else { return "series[\(at)] must be an object" }
        guard case .string(let name)? = fields["name"], !name.isEmpty else {
            return "series[\(at)].name must be a non-empty string"
        }
        if !state.names.insert(exact(name)).inserted { return "series[\(at)].name repeats \(quote(name))" }
        guard case .array(let points)? = fields["points"] else { return "series[\(at)].points must be an array" }
        if points.isEmpty { return "series[\(at)].points is empty" }
        if points.count > CanvasDataLimits.chartPointsPerSeries {
            return "series[\(at)].points has \(points.count) entries; the limit is \(CanvasDataLimits.chartPointsPerSeries)"
        }
        var seen = Set<XValue>()
        for (index, point) in points.enumerated() {
            if let problem = chartPoint(point, in: at, at: index, state: &state, seen: &seen) { return problem }
        }
        return nil
    }

    /// One point: [x, y], x a number or a string of the chart's one kind, y a
    /// number; a text x, or any x of a bar chart, once per series.
    private static func chartPoint(
        _ point: JSONValue, in series: Int, at index: Int, state: inout ChartState, seen: inout Set<XValue>
    ) -> String? {
        let place = "series[\(series)].points[\(index)]"
        guard case .array(let pair) = point, pair.count == 2 else { return "\(place) must be [x, y]" }
        let x: XValue
        switch pair[0] {
        case .number(let value): x = .number(value)
        case .string(let value): x = .text(exact(value), shown: value)
        default: return "\(place)[0] must be a number or a string"
        }
        if let first = state.xKind, first != x.kind { return "\(place)[0] must be a \(first), like the first x" }
        guard case .number = pair[1] else { return "\(place)[1] must be a number" }
        state.xKind = state.xKind ?? x.kind
        if state.kind == "bar" || state.xKind == "string", !seen.insert(x).inserted {
            return "series[\(series)] repeats the x value \(quote(x.shown))"
        }
        return nil
    }

    /// A chart x value: a number or a string, compared as the page compares
    /// them (strings by their exact bytes), and shown as the page shows them.
    private enum XValue: Hashable {
        case number(Double)
        case text([UInt8], shown: String)

        var kind: String {
            if case .number = self { return "number" }
            return "string"
        }

        /// As JavaScript's `String(x)` writes it for the numbers an agent sends:
        /// 5, not 5.0. (Exotic magnitudes may differ in the message, never in the verdict.)
        var shown: String {
            switch self {
            case .number(let value):
                return value == value.rounded() && abs(value) < 1e15 ? String(Int(value)) : String(value)
            case .text(_, let shown): return shown
            }
        }

        func hash(into hasher: inout Hasher) {
            switch self {
            case .number(let value): hasher.combine(value)
            case .text(let bytes, _): hasher.combine(bytes)
            }
        }

        static func == (left: XValue, right: XValue) -> Bool {
            switch (left, right) {
            case (.number(let a), .number(let b)): return a == b
            case (.text(let a, _), .text(let b, _)): return a == b
            default: return false
            }
        }
    }

    /// `x` or `y`: absent, null, or an object whose label is absent, null or a string.
    private static func axisProblem(_ axis: JSONValue?, _ name: String) -> String? {
        guard let axis, !isAbsent(axis) else { return nil }
        guard case .object(let fields) = axis else { return "data.\(name) must be an object" }
        return optionalText(fields["label"], "data.\(name).label")
    }

    // MARK: - timeline

    private static func timeline(_ data: [String: JSONValue]) -> String? {
        guard case .array(let events)? = data["events"] else { return "data.events must be an array" }
        if events.isEmpty { return "data.events is empty" }
        if let problem = tooMany(events.count, of: "events", limit: CanvasDataLimits.timelineEvents) { return problem }
        if let problem = optionalText(data["unit"], "data.unit") { return problem }
        var kind: String?
        for (at, event) in events.enumerated() {
            if let problem = timelineEvent(event, at: at, kind: &kind) { return problem }
        }
        return nil
    }

    /// One event: an object with a string label, an optional string lane, a
    /// start and an optional end that is not before it. `kind` is the kind of
    /// time the first start was, which every later time must be too.
    private static func timelineEvent(_ event: JSONValue, at: Int, kind: inout String?) -> String? {
        guard case .object(let fields) = event else { return "events[\(at)] must be an object" }
        guard case .string? = fields["label"] else { return "events[\(at)].label must be a string" }
        if let problem = optionalText(fields["lane"], "events[\(at)].lane") { return problem }
        let start: (value: Double, kind: String)
        switch readTime(fields["start"], "events[\(at)].start", kind) {
        case .failure(let problem): return problem.message
        case .success(let time): start = time
        }
        kind = start.kind
        guard let rawEnd = fields["end"], !isAbsent(rawEnd) else { return nil }
        switch readTime(rawEnd, "events[\(at)].end", kind) {
        case .failure(let problem): return problem.message
        case .success(let end): return end.value < start.value ? "events[\(at)].end is before its start" : nil
        }
    }

    /// One start or end: a number, or an ISO-8601 string, of the kind the
    /// first time of the data was. Checked in the page's order: its type, then
    /// its kind, then whether it parses.
    private static func readTime(_ raw: JSONValue?, _ place: String, _ kind: String?)
        -> Result<(value: Double, kind: String), Failure>
    {
        let own: String
        switch raw {
        case .number?: own = "number"
        case .string?: own = "string"
        default: return .failure(Failure(message: "\(place) must be a number or an ISO-8601 string"))
        }
        if let kind, kind != own { return .failure(Failure(message: "\(place) must be a \(kind), like the first time")) }
        switch raw {
        case .number(let value)?: return .success((value, own))
        case .string(let text)?:
            guard let value = ISOTime.parse(text) else { return .failure(Failure(message: "\(place) is not an ISO-8601 time")) }
            return .success((value, own))
        default: return .failure(Failure(message: "\(place) must be a number or an ISO-8601 string"))
        }
    }

    /// A rule broken, as the message the agent reads.
    private struct Failure: Error {
        let message: String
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

    /// What JavaScript's `\s` (and `trim`) treat as whitespace: tab to carriage
    /// return, space, no-break space, the Unicode spaces, the line and
    /// paragraph separators and U+FEFF. Not Swift's `isWhitespace`, which has
    /// U+0085 and lacks U+FEFF, so the two sides would word a message differently.
    private static func isJavaScriptWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: return true
        default: return false
        }
    }

    /// Runs of whitespace become one space, and the ends are trimmed
    /// (`oneLine` in `canvas-logic.js`).
    private static func oneLine(_ text: String) -> String {
        var words: [String] = []
        var word = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if isJavaScriptWhitespace(scalar) {
                if !word.isEmpty { words.append(String(word)) }
                word = String.UnicodeScalarView()
            } else {
                word.append(scalar)
            }
        }
        if !word.isEmpty { words.append(String(word)) }
        return words.joined(separator: " ")
    }

    /// A short, one-line quotation of agent text for an error message: runs
    /// of whitespace become one space, and past 40 code points it is cut with
    /// an ellipsis (`quote` in `canvas-logic.js` does the same).
    private static func quote(_ text: String) -> String {
        let line = oneLine(text)
        let scalars = Array(line.unicodeScalars)
        guard scalars.count > 40 else { return "\"\(line)\"" }
        var cut = String.UnicodeScalarView()
        cut.append(contentsOf: scalars.prefix(39))
        return "\"\(String(cut))\u{2026}\""
    }
}
