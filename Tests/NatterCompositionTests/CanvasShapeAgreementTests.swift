import Foundation
import JavaScriptCore
import NatterCanvas
import NatterDisplay
import NatterProtocol
import Testing

/// The `show` tool and the page state each d3 template's data shape twice:
/// NatterDisplay's `ShowDataShape` before the socket, which is what the agent
/// reads, and the template's `normalise` in its `*-logic.js`, which is what
/// the page enforces (natter#215, 2026-10-03). They are two implementations
/// in two languages, and the property that matters crosses them: if the tool
/// accepts a call the page must draw it, because a page that refuses data
/// can only say "couldn't be rendered" and the agent is never told. This
/// suite runs the same data through both and compares the verdicts and the
/// words, over a hand-written table and over seeded random mutations of valid
/// data. NatterCompositionTests is the one test target that imports both
/// NatterDisplay and NatterCanvas.
struct CanvasShapeAgreementTests {
    /// The page side of one template: the kit files that define its logic, and where `normalise` and `limits` are.
    struct PageSide {
        let files: [String]
        let global: String
    }

    static let pages: [CanvasTemplateName: PageSide] = [
        .graph: PageSide(files: ["canvas-logic.js", "templates/graph/graph-logic.js"], global: "natterGraphLogic"),
        .chart: PageSide(files: ["canvas-logic.js", "templates/chart/chart-logic.js"], global: "natterChartLogic"),
    ]

    /// A bare JavaScriptCore context with a template's logic loaded: no DOM, no timers.
    final class Page {
        private let context = JSContext()!
        private var failure: String?

        init(_ side: PageSide) throws {
            context.exceptionHandler = { [unowned self] _, exception in failure = exception?.toString() }
            let root = DisplayKit.bundled().root
            for file in side.files {
                let url = root.appendingPathComponent(file)
                context.evaluateScript(try String(contentsOf: url, encoding: .utf8), withSourceURL: url)
                if let failure { throw Failure(description: "\(file): \(failure)") }
            }
        }

        struct Failure: Error, CustomStringConvertible { let description: String }

        /// `expression` evaluated with `data` passed as JSON; the result as JSON.
        func evaluate(_ expression: String, data: JSONValue? = nil) throws -> JSONValue {
            if let data {
                context.setObject(String(decoding: try JSONEncoder().encode(data), as: UTF8.self),
                                  forKeyedSubscript: "__data" as NSString)
            }
            failure = nil
            let result = context.evaluateScript("JSON.stringify(\(expression))")
            if let failure { throw Failure(description: "\(expression): \(failure)") }
            guard let result, !result.isUndefined, let text = result.toString() else { return .null }
            return try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        }
    }

    /// What each side says about `data`: nil when it is accepted, else the rule it broke, worded for the agent.
    static func verdicts(_ template: CanvasTemplateName, _ data: JSONValue, page: Page, global: String) throws
        -> (tool: String?, page: String?)
    {
        let tool: String?
        switch ShowCall.validate(.show(template: template, data: data), panel: nil) {
        case nil: tool = nil
        case .badShape(_, let detail)?: tool = detail
        case .dataNotAnObject?: tool = "data must be an object"
        case let other?: tool = "unexpected: \(other)"
        }
        let checked = try page.evaluate("\(global).normalise(JSON.parse(__data))", data: data)
        let refusal: String? = checked["ok"] == .bool(true) ? nil : checked["error"]?.string ?? "no error text"
        return (tool, refusal)
    }

    // MARK: - the table

    struct Case: Sendable, CustomTestStringConvertible {
        let template: CanvasTemplateName
        let name: String
        let data: String
        var testDescription: String { "\(template.rawValue): \(name)" }
    }

    static func nodes(_ count: Int) -> String {
        (0..<count).map { #"{"id":"n\#($0)"}"# }.joined(separator: ",")
    }

    static let table: [Case] = [
        // graph: accepted
        Case(template: .graph, name: "one node", data: #"{"nodes":[{"id":"a"}]}"#),
        Case(template: .graph, name: "null optionals", data: #"{"nodes":[{"id":"a","label":null,"group":null}],"edges":null}"#),
        Case(template: .graph, name: "extra keys are ignored", data: #"{"nodes":[{"id":"a","colour":"red"}],"edges":[],"title":"x"}"#),
        Case(template: .graph, name: "ids that are Object.prototype names", data: """
            {"nodes":[{"id":"__proto__"},{"id":"constructor"},{"id":"toString"}],
             "edges":[{"from":"__proto__","to":"constructor"},{"from":"toString","to":"toString"}]}
            """),
        Case(template: .graph, name: "unicode, emoji and whitespace in ids", data: """
            {"nodes":[{"id":"\u{65E5}\u{672C}"},{"id":"\u{1F600}"},{"id":" "},{"id":"a\\nb"}]}
            """),
        Case(template: .graph, name: "canonically equivalent ids are two ids, as the page counts them", data: """
            {"nodes":[{"id":"\u{E9}"},{"id":"e\u{301}"}],"edges":[{"from":"\u{E9}","to":"e\u{301}"}]}
            """),
        Case(template: .graph, name: "self-loops, repeats and a two-cycle", data: """
            {"nodes":[{"id":"a"},{"id":"b"}],
             "edges":[{"from":"a","to":"a"},{"from":"a","to":"b"},{"from":"a","to":"b"},{"from":"b","to":"a"}]}
            """),
        Case(template: .graph, name: "200 nodes", data: #"{"nodes":[\#(nodes(200))]}"#),
        // graph: refused
        Case(template: .graph, name: "no nodes", data: "{}"),
        Case(template: .graph, name: "an empty node list", data: #"{"nodes":[]}"#),
        Case(template: .graph, name: "nodes null", data: #"{"nodes":null}"#),
        Case(template: .graph, name: "a node that is null", data: #"{"nodes":[null]}"#),
        Case(template: .graph, name: "a node that is a list", data: #"{"nodes":[[]]}"#),
        Case(template: .graph, name: "an id that is true", data: #"{"nodes":[{"id":true}]}"#),
        Case(template: .graph, name: "an id repeating after a long quoted one", data: """
            {"nodes":[{"id":"\(String(repeating: "x y\\n", count: 20))"},{"id":"\(String(repeating: "x y\\n", count: 20))"}]}
            """),
        Case(template: .graph, name: "a group that is a list", data: #"{"nodes":[{"id":"a","group":[]}]}"#),
        Case(template: .graph, name: "an edge to the other spelling of a node's id", data: """
            {"nodes":[{"id":"\u{E9}"}],"edges":[{"from":"\u{E9}","to":"e\u{301}"}]}
            """),
        Case(template: .graph, name: "an edge from nowhere", data: #"{"nodes":[{"id":"a"}],"edges":[{"from":"x","to":"a"}]}"#),
        Case(template: .graph, name: "an edge whose to is a number", data: #"{"nodes":[{"id":"a"}],"edges":[{"from":"a","to":1}]}"#),
        Case(template: .graph, name: "an edge that is null", data: #"{"nodes":[{"id":"a"}],"edges":[null]}"#),
        Case(template: .graph, name: "201 nodes", data: #"{"nodes":[\#(nodes(201))]}"#),
        Case(template: .graph, name: "801 edges", data: """
            {"nodes":[{"id":"a"}],"edges":[\(Array(repeating: #"{"from":"a","to":"a"}"#, count: 801).joined(separator: ","))]}
            """),
    ]

    static func chartSeries(_ count: Int, points: Int = 1) -> String {
        (0..<count).map { s in
            #"{"name":"s\#(s)","points":[\#((0..<points).map { "[\($0),1]" }.joined(separator: ","))]}"#
        }.joined(separator: ",")
    }

    static let chartTable: [Case] = [
        // chart: accepted
        Case(template: .chart, name: "one point", data: #"{"series":[{"name":"a","points":[[1,2]]}]}"#),
        Case(template: .chart, name: "every optional given", data: #"{"kind":"line","x":{"label":"t"},"y":{"label":"ms"},"series":[{"name":"a","points":[[1,2],[3,4]]}]}"#),
        Case(template: .chart, name: "null optionals", data: #"{"kind":null,"x":null,"y":{"label":null},"series":[{"name":"a","points":[[1,2]]}]}"#),
        Case(template: .chart, name: "a bar chart over categories", data: #"{"kind":"bar","series":[{"name":"a","points":[["x",1],["y",2]]},{"name":"b","points":[["y",3]]}]}"#),
        Case(template: .chart, name: "a line over categories", data: #"{"series":[{"name":"a","points":[["x",1],["y",2]]}]}"#),
        Case(template: .chart, name: "a numeric x repeated on a line", data: #"{"series":[{"name":"a","points":[[1,2],[1,3]]}]}"#),
        Case(template: .chart, name: "negative and fractional values", data: #"{"series":[{"name":"a","points":[[-1.5,-2.25],[0,0]]}]}"#),
        Case(template: .chart, name: "a series named for Object.prototype", data: #"{"series":[{"name":"__proto__","points":[[1,1]]},{"name":"constructor","points":[[1,1]]}]}"#),
        Case(template: .chart, name: "eight series", data: #"{"series":[\#(chartSeries(8))]}"#),
        Case(template: .chart, name: "1000 points", data: #"{"series":[\#(chartSeries(1, points: 1000))]}"#),
        Case(template: .chart, name: "canonically equivalent series names are two names", data: """
            {"series":[{"name":"\u{E9}","points":[[1,1]]},{"name":"e\u{301}","points":[[1,1]]}]}
            """),
        Case(template: .chart, name: "canonically equivalent categories are two categories", data: """
            {"kind":"bar","series":[{"name":"a","points":[["\u{E9}",1],["e\u{301}",2]]}]}
            """),
        // chart: refused
        Case(template: .chart, name: "no series", data: "{}"),
        Case(template: .chart, name: "series null", data: #"{"series":null}"#),
        Case(template: .chart, name: "an empty series list", data: #"{"series":[]}"#),
        Case(template: .chart, name: "an unknown kind", data: #"{"kind":"area","series":[{"name":"a","points":[[1,1]]}]}"#),
        Case(template: .chart, name: "a kind that is a number", data: #"{"kind":1,"series":[{"name":"a","points":[[1,1]]}]}"#),
        Case(template: .chart, name: "an x axis that is a list", data: #"{"x":[],"series":[{"name":"a","points":[[1,1]]}]}"#),
        Case(template: .chart, name: "a y label that is a number", data: #"{"y":{"label":3},"series":[{"name":"a","points":[[1,1]]}]}"#),
        Case(template: .chart, name: "a series that is null", data: #"{"series":[null]}"#),
        Case(template: .chart, name: "a nameless series", data: #"{"series":[{"points":[[1,1]]}]}"#),
        Case(template: .chart, name: "an empty series name", data: #"{"series":[{"name":"","points":[[1,1]]}]}"#),
        Case(template: .chart, name: "a repeated series name", data: #"{"series":[{"name":"a","points":[[1,1]]},{"name":"a","points":[[2,2]]}]}"#),
        Case(template: .chart, name: "points null", data: #"{"series":[{"name":"a","points":null}]}"#),
        Case(template: .chart, name: "no points", data: #"{"series":[{"name":"a","points":[]}]}"#),
        Case(template: .chart, name: "a point that is a number", data: #"{"series":[{"name":"a","points":[1]}]}"#),
        Case(template: .chart, name: "a point of one", data: #"{"series":[{"name":"a","points":[[1]]}]}"#),
        Case(template: .chart, name: "a point of three", data: #"{"series":[{"name":"a","points":[[1,2,3]]}]}"#),
        Case(template: .chart, name: "an x that is null", data: #"{"series":[{"name":"a","points":[[null,1]]}]}"#),
        Case(template: .chart, name: "an x that is a list", data: #"{"series":[{"name":"a","points":[[[1],1]]}]}"#),
        Case(template: .chart, name: "a y that is a string", data: #"{"series":[{"name":"a","points":[[1,"1"]]}]}"#),
        Case(template: .chart, name: "a y that is true", data: #"{"series":[{"name":"a","points":[[1,true]]}]}"#),
        Case(template: .chart, name: "x kinds mixed in one series", data: #"{"series":[{"name":"a","points":[["a",1],[2,2]]}]}"#),
        Case(template: .chart, name: "x kinds mixed across series", data: #"{"series":[{"name":"a","points":[[1,1]]},{"name":"b","points":[["x",1]]}]}"#),
        Case(template: .chart, name: "the same category twice", data: #"{"series":[{"name":"a","points":[["x",1],["x",2]]}]}"#),
        Case(template: .chart, name: "the same number twice on a bar", data: #"{"kind":"bar","series":[{"name":"a","points":[[2,1],[2,2]]}]}"#),
        Case(template: .chart, name: "a long repeated category", data: """
            {"kind":"bar","series":[{"name":"a","points":[["\(String(repeating: "word ", count: 20))",1],["\(String(repeating: "word ", count: 20))",2]]}]}
            """),
        Case(template: .chart, name: "nine series", data: #"{"series":[\#(chartSeries(9))]}"#),
        Case(template: .chart, name: "1001 points", data: #"{"series":[\#(chartSeries(1, points: 1001))]}"#),
    ]

    static let cases = table + chartTable

    @Test("for every case the tool and the page accept or refuse together, and say the same thing", arguments: cases)
    func verdictsAndWordsAgree(_ sample: Case) throws {
        let side = try #require(Self.pages[sample.template])
        let page = try Page(side)
        let data = try JSONDecoder().decode(JSONValue.self, from: Data(sample.data.utf8))
        let (tool, refused) = try Self.verdicts(sample.template, data, page: page, global: side.global)
        #expect(tool == refused, "tool: \(tool ?? "accepted") / page: \(refused ?? "accepted")")
    }

    @Test("every template is in the agreement table, with accepted and refused cases")
    func everyTemplateIsCovered() {
        for template in CanvasTemplateName.agentSelectable where template != .markdown {
            #expect(Self.pages[template] != nil, "pages: \(template)")
            #expect(Self.cases.contains { $0.template == template }, "table: \(template)")
        }
    }

    // MARK: - the limits

    @Test("the page's counts are the tool's counts")
    func limitsAgree() throws {
        let graph = try Page(try #require(Self.pages[.graph])).evaluate("natterGraphLogic.limits")
        #expect(graph["nodes"] == .number(Double(CanvasDataLimits.graphNodes)))
        #expect(graph["edges"] == .number(Double(CanvasDataLimits.graphEdges)))
        let chart = try Page(try #require(Self.pages[.chart])).evaluate("natterChartLogic.limits")
        #expect(chart["series"] == .number(Double(CanvasDataLimits.chartSeries)))
        #expect(chart["points"] == .number(Double(CanvasDataLimits.chartPointsPerSeries)))
    }

    // MARK: - random mutations of valid data

    static let bases: [CanvasTemplateName: String] = [
        .graph: """
            {"nodes":[{"id":"a","label":"A","group":"g"},{"id":"b"},{"id":"c","group":"h"}],
             "edges":[{"from":"a","to":"b","label":"x"},{"from":"b","to":"c"},{"from":"c","to":"a"}]}
            """,
        .chart: """
            {"kind":"bar","x":{"label":"phase"},"y":{"label":"ms"},
             "series":[{"name":"a","points":[["parse",1],["layout",2],["render",3]]},
                       {"name":"b","points":[["parse",4],["layout",5]]}]}
            """,
    ]

    /// Every place in `value` a mutation can land, as a path of keys and indexes.
    static func paths(in value: JSONValue, at path: [Step] = []) -> [[Step]] {
        var found = [path]
        switch value {
        case .object(let fields):
            for key in fields.keys.sorted() { found += paths(in: fields[key]!, at: path + [.key(key)]) }
        case .array(let items):
            for (index, item) in items.enumerated() { found += paths(in: item, at: path + [.index(index)]) }
        default: break
        }
        return found
    }

    enum Step { case key(String), index(Int) }

    /// `value` with the node at `path` replaced by `replacement`, or removed when nil.
    static func mutated(_ value: JSONValue, at path: ArraySlice<Step>, to replacement: JSONValue?) -> JSONValue? {
        guard let step = path.first else { return replacement }
        switch (value, step) {
        case (.object(var fields), .key(let key)):
            let rest = path.dropFirst()
            if let inner = fields[key] { fields[key] = mutated(inner, at: rest, to: replacement) }
            return .object(fields)
        case (.array(var items), .index(let index)):
            // An earlier mutation of the same round may have removed this item.
            guard items.indices.contains(index) else { return value }
            let inner = mutated(items[index], at: path.dropFirst(), to: replacement)
            if let inner { items[index] = inner } else { items.remove(at: index) }
            return .array(items)
        default: return value
        }
    }

    static let pool: [JSONValue] = [
        .null, .bool(true), .bool(false), .number(0), .number(-1), .number(2.5), .string(""), .string("a"), .string("zzz"),
        .string("</script>"), .array([]), .object([:]), .array([.null]), .object(["id": .string("a")]), .array([.string("a"), .string("b")]),
    ]

    @Test("over seeded random mutations of valid data, the tool and the page still agree", arguments: Array(CanvasTemplateName.agentSelectable.filter { $0 != .markdown }))
    func mutationsAgree(_ template: CanvasTemplateName) throws {
        let side = try #require(Self.pages[template])
        let page = try Page(side)
        let base = try JSONDecoder().decode(JSONValue.self, from: Data(try #require(Self.bases[template]).utf8))
        let paths = Self.paths(in: base)
        var random = SeededRandom(seed: 215)
        var refusals = 0
        var acceptances = 0
        for round in 0..<400 {
            // One or two mutations: a replaced value, a removed key or item.
            var data = base
            for _ in 0..<(1 + random.next(below: 2)) {
                let path = paths[random.next(below: paths.count)]
                let replacement: JSONValue? = random.next(below: 4) == 0 ? nil : Self.pool[random.next(below: Self.pool.count)]
                data = Self.mutated(data, at: path[...], to: replacement) ?? data
            }
            let (tool, refused) = try Self.verdicts(template, data, page: page, global: side.global)
            #expect(tool == refused, "round \(round): \(data)\n  tool: \(tool ?? "accepted")\n  page: \(refused ?? "accepted")")
            if tool == nil { acceptances += 1 } else { refusals += 1 }
        }
        #expect(refusals > 50 && acceptances > 20, "the mutations reach both verdicts: \(refusals) refused, \(acceptances) accepted")
    }
}

private extension JSONValue {
    subscript(key: String) -> JSONValue? {
        if case .object(let fields) = self { return fields[key] }
        return nil
    }

    var string: String? {
        if case .string(let value) = self { return value }
        return nil
    }
}

/// A small seeded generator, so the mutations are the same every run.
private struct SeededRandom {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
    }

    /// An integer in `0..<bound`.
    mutating func next(below bound: Int) -> Int {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return Int(state % UInt64(bound))
    }
}
