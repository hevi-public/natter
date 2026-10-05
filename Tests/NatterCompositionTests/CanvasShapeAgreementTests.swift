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
        .timeline: PageSide(files: ["canvas-logic.js", "templates/timeline/timeline-logic.js"], global: "natterTimelineLogic"),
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
        // JavaScript's \s and Swift's isWhitespace differ at U+FEFF (JavaScript yes) and U+0085 (Swift yes); a repeated id is
        // quoted in the message, so the words must agree on every one of them.
        Case(template: .graph, name: "a repeated id with a zero-width no-break space", data: """
            {"nodes":[{"id":"a\u{FEFF}b"},{"id":"a\u{FEFF}b"}]}
            """),
        Case(template: .graph, name: "a repeated id with a next-line character", data: """
            {"nodes":[{"id":"a\u{85}b"},{"id":"a\u{85}b"}]}
            """),
        Case(template: .graph, name: "a repeated id with other Unicode spaces and line terminators", data: """
            {"nodes":[{"id":" \u{A0}a\u{2028}\u{2029}b\u{3000}\u{2003}\u{202F}c\\t\\u000b\\u000cd "},{"id":" \u{A0}a\u{2028}\u{2029}b\u{3000}\u{2003}\u{202F}c\\t\\u000b\\u000cd "}]}
            """),
        Case(template: .graph, name: "a repeated id with zero-width characters that are not spaces", data: """
            {"nodes":[{"id":"a\u{200B}b\u{200C}c\u{2060}d\u{180E}e"},{"id":"a\u{200B}b\u{200C}c\u{2060}d\u{180E}e"}]}
            """),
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

    static func timelineEvents(_ count: Int) -> String {
        (0..<count).map { #"{"label":"e","start":\#($0)}"# }.joined(separator: ",")
    }

    static let timelineTable: [Case] = [
        // timeline: accepted
        Case(template: .timeline, name: "one instant", data: #"{"events":[{"label":"a","start":0}]}"#),
        Case(template: .timeline, name: "every field", data: #"{"unit":"ms","events":[{"label":"a","start":0,"end":5,"lane":"x"}]}"#),
        Case(template: .timeline, name: "null optionals", data: #"{"unit":null,"events":[{"label":"","start":-5,"end":null,"lane":null}]}"#),
        Case(template: .timeline, name: "an end equal to the start", data: #"{"events":[{"label":"a","start":5,"end":5}]}"#),
        Case(template: .timeline, name: "ISO-8601 dates and times", data: #"{"events":[{"label":"a","start":"2026-10-03","end":"2026-10-03T09:30:00.5+02:00"}]}"#),
        Case(template: .timeline, name: "the same instant in two offsets", data: #"{"events":[{"label":"a","start":"2026-10-03T10:00:00+02:00","end":"2026-10-03T08:00:00Z"}]}"#),
        Case(template: .timeline, name: "extra keys are ignored", data: #"{"events":[{"label":"a","start":1,"colour":"red"}],"title":"t"}"#),
        Case(template: .timeline, name: "1000 events", data: #"{"events":[\#(timelineEvents(1000))]}"#),
        // timeline: refused
        Case(template: .timeline, name: "no events", data: "{}"),
        Case(template: .timeline, name: "events null", data: #"{"events":null}"#),
        Case(template: .timeline, name: "an empty event list", data: #"{"events":[]}"#),
        Case(template: .timeline, name: "a unit that is a list", data: #"{"unit":[],"events":[{"label":"a","start":1}]}"#),
        Case(template: .timeline, name: "an event that is null", data: #"{"events":[null]}"#),
        Case(template: .timeline, name: "no label", data: #"{"events":[{"start":1}]}"#),
        Case(template: .timeline, name: "a label that is null", data: #"{"events":[{"label":null,"start":1}]}"#),
        Case(template: .timeline, name: "a lane that is true", data: #"{"events":[{"label":"a","start":1,"lane":true}]}"#),
        Case(template: .timeline, name: "no start", data: #"{"events":[{"label":"a"}]}"#),
        Case(template: .timeline, name: "a start that is null", data: #"{"events":[{"label":"a","start":null}]}"#),
        Case(template: .timeline, name: "a start that is a list", data: #"{"events":[{"label":"a","start":[1]}]}"#),
        Case(template: .timeline, name: "a start that is not a time", data: #"{"events":[{"label":"a","start":"soon"}]}"#),
        Case(template: .timeline, name: "an end that is not a time", data: #"{"events":[{"label":"a","start":"2026-10-03","end":"later"}]}"#),
        Case(template: .timeline, name: "an end of the other kind", data: #"{"events":[{"label":"a","start":1,"end":"2026-10-03"}]}"#),
        Case(template: .timeline, name: "an end before its start", data: #"{"events":[{"label":"a","start":2,"end":1}]}"#),
        Case(template: .timeline, name: "an end before its start by one millisecond", data: #"{"events":[{"label":"a","start":"2026-10-03T10:00:00.001Z","end":"2026-10-03T10:00:00Z"}]}"#),
        Case(template: .timeline, name: "kinds mixed across events", data: #"{"events":[{"label":"a","start":1},{"label":"b","start":"2026-10-03"}]}"#),
        Case(template: .timeline, name: "kinds mixed the other way", data: #"{"events":[{"label":"a","start":"2026-10-03"},{"label":"b","start":1}]}"#),
        Case(template: .timeline, name: "1001 events", data: #"{"events":[\#(timelineEvents(1001))]}"#),
    ]

    static let cases = table + chartTable + timelineTable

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
        let timeline = try Page(try #require(Self.pages[.timeline])).evaluate("natterTimelineLogic.limits")
        #expect(timeline["events"] == .number(Double(CanvasDataLimits.timelineEvents)))
    }

    // MARK: - random mutations of valid data

    static let bases: [CanvasTemplateName: [String]] = [
        .graph: ["""
            {"nodes":[{"id":"a","label":"A","group":"g"},{"id":"b"},{"id":"c","group":"h"}],
             "edges":[{"from":"a","to":"b","label":"x"},{"from":"b","to":"c"},{"from":"c","to":"a"}]}
            """],
        .chart: ["""
            {"kind":"bar","x":{"label":"phase"},"y":{"label":"ms"},
             "series":[{"name":"a","points":[["parse",1],["layout",2],["render",3]]},
                       {"name":"b","points":[["parse",4],["layout",5]]}]}
            """, """
            {"kind":"line","series":[{"name":"a","points":[[1,2],[2,3],[4,1]]},{"name":"b","points":[[1,5],[3,6]]}]}
            """],
        .timeline: ["""
            {"unit":"ms","events":[{"label":"a","start":0,"end":10,"lane":"x"},{"label":"b","start":5},{"label":"c","start":7,"end":9,"lane":"y"}]}
            """, """
            {"unit":"","events":[{"label":"a","start":"2026-10-03","end":"2026-10-04T09:30:00+02:00","lane":"x"},{"label":"b","start":"2026-10-03T12:00Z"}]}
            """],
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
        .null, .bool(true), .bool(false), .number(0), .number(-1), .number(2.5), .number(1000), .string(""), .string("a"), .string("zzz"),
        .string("</script>"), .array([]), .object([:]), .array([.null]), .object(["id": .string("a")]), .array([.string("a"), .string("b")]),
        .string("2026-10-03"), .string("2026-10-03T09:30:00Z"), .string("2026-13-40"), .string("2026-10-03T09:30:00+02:00"),
    ]

    @Test("over seeded random mutations of valid data, the tool and the page still agree", arguments: Array(CanvasTemplateName.agentSelectable.filter { $0 != .markdown }))
    func mutationsAgree(_ template: CanvasTemplateName) throws {
        let side = try #require(Self.pages[template])
        let page = try Page(side)
        var random = SeededRandom(seed: 215)
        var refusals = 0
        var acceptances = 0
        for text in try #require(Self.bases[template]) {
            let base = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
            let paths = Self.paths(in: base)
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
        }
        #expect(refusals > 50 && acceptances > 20, "the mutations reach both verdicts: \(refusals) refused, \(acceptances) accepted")
    }

    // MARK: - time

    /// The shape of a one-event timeline, as the tool checks it: nil when `start` (and `end`) are accepted.
    static func timelineVerdict(start: JSONValue, end: JSONValue? = nil) -> String? {
        var event: [String: JSONValue] = ["label": .string("e"), "start": start]
        if let end { event["end"] = end }
        let data = JSONValue.object(["events": .array([.object(event)])])
        switch ShowCall.validate(.show(template: .timeline, data: data), panel: nil) {
        case nil: return nil
        case .badShape(_, let detail)?: return detail
        case let other?: return "unexpected: \(other)"
        }
    }

    /// Strings near the accepted forms: each edit of a valid time (a character
    /// replaced, dropped or inserted, from digits, letters, separators and
    /// Unicode digits) must be accepted by both readers or refused by both.
    @Test("over seeded random edits of ISO-8601 strings, the tool's reader and the page's accept the same strings")
    func isoStringsAgree() throws {
        let page = try Page(try #require(Self.pages[.timeline]))
        let seeds = ["2026-10-03", "2026-10-03T09:30", "2026-10-03T09:30:15.5Z", "2026-10-03T09:30:00+02:00", "2024-02-29",
                     "2026-10-03T09:30:00-05:30", "0001-01-01", "9999-12-31T23:59:59.999999999Z"]
        let alphabet = Array("0123456789-:.TZz+ tT\n\u{0662}\u{FF12}x")
        var random = SeededRandom(seed: 8601)
        var accepted = 0
        for round in 0..<3000 {
            var characters = Array(seeds[random.next(below: seeds.count)])
            for _ in 0..<(1 + random.next(below: 2)) where !characters.isEmpty {
                let at = random.next(below: characters.count)
                switch random.next(below: 3) {
                case 0: characters[at] = alphabet[random.next(below: alphabet.count)]
                case 1: characters.remove(at: at)
                default: characters.insert(alphabet[random.next(below: alphabet.count)], at: at)
                }
            }
            let text = String(characters)
            let tool = Self.timelineVerdict(start: .string(text))
            let parsed = try page.evaluate("natterTimelineLogic.parseTime(JSON.parse(__data))", data: .string(text))
            let pageRefuses = parsed == .null
            #expect((tool == nil) == !pageRefuses, "round \(round): \(text.debugDescription) tool: \(tool ?? "accepted") page: \(parsed)")
            if tool == nil { accepted += 1 }
        }
        #expect(accepted > 100, "the edits reach valid times too: \(accepted)")
    }

    /// Both readers must put every time in the same place on the line, or an
    /// end the page considers before its start would pass the tool.
    @Test("for every pair of ISO-8601 times, the tool and the page agree on which comes first")
    func isoOrderAgrees() throws {
        let page = try Page(try #require(Self.pages[.timeline]))
        let times = [
            "1969-12-31T23:59:59.999Z", "1970-01-01", "2000-02-29", "2024-02-29T23:59:59.999Z", "2024-03-01",
            "2026-10-03", "2026-10-03T00:00", "2026-10-03T09:30:00Z", "2026-10-03T09:30:00.001Z", "2026-10-03T09:30:00+02:00",
            "2026-10-03T09:30:00-05:30", "2026-10-03T10:00:00+02:00", "2026-10-03T08:00:00Z", "2026-10-03T07:59:59.999Z",
            "2026-10-04T00:00:00+14:00", "2026-10-02T23:59:59.999999999-12:00", "0001-01-01", "9999-12-31T23:59:59.999Z",
        ]
        var values: [Double] = []
        for time in times {
            let parsed = try page.evaluate("natterTimelineLogic.parseTime(JSON.parse(__data))", data: .string(time))
            guard case .number(let value) = parsed else {
                Issue.record("the page refuses \(time)")
                return
            }
            values.append(value)
        }
        for (a, start) in times.enumerated() {
            for (b, end) in times.enumerated() {
                let tool = Self.timelineVerdict(start: .string(start), end: .string(end))
                let expected: String? = values[b] < values[a] ? "events[0].end is before its start" : nil
                #expect(tool == expected, "\(start) to \(end): tool \(tool ?? "accepted")")
            }
        }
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
