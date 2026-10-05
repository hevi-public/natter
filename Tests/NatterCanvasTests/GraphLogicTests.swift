import Foundation
import NatterProtocol
import Testing

/// The graph template's DOM-free logic (natter#215): data checking, the
/// layered layout and step matching, through a bare JavaScriptCore context.
@Suite(.timeLimit(.minutes(1)))
struct GraphLogicTests {
    static func logic() throws -> KitLogic {
        try KitLogic("canvas-logic.js", "templates/graph/graph-logic.js")
    }

    /// `normalise` then `layout`, for data a test expects to be accepted.
    static func laidOut(_ logic: KitLogic, _ data: JSONValue) throws -> JSONValue {
        let checked = try logic.call("natterGraphLogic.normalise", data)
        try #require(checked["ok"] == .bool(true), "refused: \(checked["error"]?.string ?? "?")")
        let model = try #require(checked["model"])
        return try logic.call("natterGraphLogic.layout", model)
    }

    static func nodes(_ layout: JSONValue) throws -> [String: JSONValue] {
        var byID: [String: JSONValue] = [:]
        for node in try #require(layout["nodes"]?.array) { byID[try #require(node["id"]?.string)] = node }
        return byID
    }

    // MARK: - checking the data

    @Test("a minimal graph, with and without edges, is accepted")
    func minimalIsAccepted() throws {
        let logic = try Self.logic()
        for data in [#"{"nodes":[{"id":"a"}]}"#, #"{"nodes":[{"id":"a"},{"id":"b"}],"edges":[]}"#,
                     #"{"nodes":[{"id":"a"},{"id":"b"}],"edges":[{"from":"a","to":"b"}]}"#,
                     #"{"nodes":[{"id":"a","label":null,"group":null}],"edges":null}"#] {
            let checked = try logic.call("natterGraphLogic.normalise", try .json(data))
            #expect(checked["ok"] == .bool(true), "\(data): \(checked["error"]?.string ?? "")")
        }
    }

    /// Every rule `ShowCall` states to the agent, and what the page says when a call skips it.
    static let refused: [(String, String, String)] = [
        ("not an object", #"[]"#, "data must be an object"),
        ("no nodes key", #"{}"#, "data.nodes must be an array"),
        ("nodes not an array", #"{"nodes":"a"}"#, "data.nodes must be an array"),
        ("no nodes", #"{"nodes":[]}"#, "data.nodes is empty"),
        ("a node that is a string", #"{"nodes":["a"]}"#, "nodes[0] must be an object"),
        ("a node without an id", #"{"nodes":[{"label":"a"}]}"#, "nodes[0].id must be a non-empty string"),
        ("an empty id", #"{"nodes":[{"id":""}]}"#, "nodes[0].id must be a non-empty string"),
        ("a numeric id", #"{"nodes":[{"id":1}]}"#, "nodes[0].id must be a non-empty string"),
        ("a repeated id", #"{"nodes":[{"id":"a"},{"id":"a"}]}"#, "nodes[1].id repeats \"a\""),
        ("a numeric label", #"{"nodes":[{"id":"a","label":5}]}"#, "nodes[0].label must be a string"),
        ("a numeric group", #"{"nodes":[{"id":"a","group":5}]}"#, "nodes[0].group must be a string"),
        ("edges not an array", #"{"nodes":[{"id":"a"}],"edges":{}}"#, "data.edges must be an array"),
        ("an edge that is a string", #"{"nodes":[{"id":"a"}],"edges":["a"]}"#, "edges[0] must be an object"),
        ("an edge without from", #"{"nodes":[{"id":"a"}],"edges":[{"to":"a"}]}"#, "edges[0].from must be a string"),
        ("an edge to nowhere", #"{"nodes":[{"id":"a"}],"edges":[{"from":"a","to":"b"}]}"#,
         "edges[0].to \"b\" is not a node id"),
        ("an edge label that is not text", #"{"nodes":[{"id":"a"}],"edges":[{"from":"a","to":"a","label":1}]}"#,
         "edges[0].label must be a string"),
    ]

    @Test("every malformed shape is refused with the rule it broke", arguments: refused)
    func malformedIsRefused(_ name: String, _ data: String, _ error: String) throws {
        let checked = try Self.logic().call("natterGraphLogic.normalise", try .json(data))
        #expect(checked["ok"] == .bool(false), "\(name)")
        #expect(checked["error"]?.string == error, "\(name)")
    }

    @Test("more than the limit of nodes, or of edges, is refused with the limit")
    func countsAreLimited() throws {
        let logic = try Self.logic()
        let limits = try logic.evaluate("natterGraphLogic.limits")
        let nodeLimit = Int(try #require(limits["nodes"]?.double))
        let edgeLimit = Int(try #require(limits["edges"]?.double))
        func nodes(_ count: Int) -> String {
            "[" + (0..<count).map { #"{"id":"n\#($0)"}"# }.joined(separator: ",") + "]"
        }
        let atLimit = try logic.call("natterGraphLogic.normalise", try .json(#"{"nodes":\#(nodes(nodeLimit))}"#))
        #expect(atLimit["ok"] == .bool(true))
        let over = try logic.call("natterGraphLogic.normalise", try .json(#"{"nodes":\#(nodes(nodeLimit + 1))}"#))
        #expect(over["error"]?.string == "data.nodes has \(nodeLimit + 1) entries; the limit is \(nodeLimit)")
        let edge = #"{"from":"n0","to":"n1"}"#
        let manyEdges = "[" + Array(repeating: edge, count: edgeLimit + 1).joined(separator: ",") + "]"
        let tooMany = try logic.call("natterGraphLogic.normalise",
                                     try .json(#"{"nodes":\#(nodes(2)),"edges":\#(manyEdges)}"#))
        #expect(tooMany["error"]?.string == "data.edges has \(edgeLimit + 1) entries; the limit is \(edgeLimit)")
    }

    @Test("labels fall back to the id, collapse whitespace and are cut with an ellipsis; groups take slots in order")
    func labelsAndGroups() throws {
        let logic = try Self.logic()
        let long = String(repeating: "x", count: 40)
        var groups = (1...9).map { #"{"id":"g\#($0)","group":"group \#($0)"}"# }
        groups.append(#"{"id":"plain"}"#)
        groups.append(#"{"id":"again","group":"group 1"}"#)
        let data = try JSONValue.json(#"""
            {"nodes":[{"id":"a"},{"id":"b","label":"two\n  words"},{"id":"c","label":"\#(long)"},\#(groups.joined(separator: ","))]}
            """#)
        let model = try #require(try logic.call("natterGraphLogic.normalise", data)["model"])
        let nodes = try #require(model["nodes"]?.array)
        #expect(nodes[0]["label"]?.string == "a")
        #expect(nodes[1]["label"]?.string == "two words")
        #expect(nodes[2]["label"]?.string == long, "the full label is kept for the tooltip")
        #expect(nodes[2]["text"]?.string == String(repeating: "x", count: 27) + "\u{2026}", "28 code points, the last an ellipsis")
        let slots = nodes[3...].map { $0["slot"] }
        let expected: [JSONValue?] = [1, 2, 3, 4, 5, 6, 7, 8, 0].map { .number(Double($0)) } + [.null, .number(1)]
        #expect(slots == expected, "eight categorical slots, then neutral; no group is null; a repeated group keeps its slot")
        #expect(model["groups"]?.array?.count == 9)
    }

    // MARK: - layers and routes

    @Test("a chain gets one layer per node, top to bottom, one column")
    func chain() throws {
        let logic = try Self.logic()
        let layout = try Self.laidOut(logic, try .json(
            #"{"nodes":[{"id":"a"},{"id":"b"},{"id":"c"}],"edges":[{"from":"a","to":"b"},{"from":"b","to":"c"}]}"#))
        let nodes = try Self.nodes(layout)
        #expect(["a", "b", "c"].map { nodes[$0]?["layer"] } == [0, 1, 2].map { JSONValue.number(Double($0)) })
        let ys = try ["a", "b", "c"].map { try #require(nodes[$0]?["y"]?.double) }
        #expect(ys == [43, 115, 187], "28 margin + 15 half a node, then 72 per layer")
        let xs = Set(try ["a", "b", "c"].map { try #require(nodes[$0]?["x"]?.double) })
        #expect(xs.count == 1)
        #expect(layout["layers"] == 3 && layout["crossings"] == 0)
    }

    @Test("a node sits one layer below its deepest predecessor, and an edge across layers is routed through each")
    func longestPath() throws {
        let logic = try Self.logic()
        let layout = try Self.laidOut(logic, try .json(#"""
            {"nodes":[{"id":"a"},{"id":"b"},{"id":"c"},{"id":"d"}],
             "edges":[{"from":"a","to":"b"},{"from":"b","to":"c"},{"from":"a","to":"c"},{"from":"c","to":"d"}]}
            """#))
        let nodes = try Self.nodes(layout)
        #expect(nodes["c"]?["layer"] == 2, "below b, not directly below a")
        let edges = try #require(layout["edges"]?.array)
        #expect(edges[0]["points"]?.array?.count == 2)
        #expect(edges[2]["points"]?.array?.count == 3, "a to c crosses layer 1: a start, one dummy, an end")
        #expect(edges[2]["direct"] == .bool(false))
    }

    @Test("an edge leaves the bottom of its source and enters the top of its target")
    func edgesTouchTheBorders() throws {
        let logic = try Self.logic()
        let layout = try Self.laidOut(logic, try .json(
            #"{"nodes":[{"id":"a"},{"id":"b"}],"edges":[{"from":"a","to":"b"}]}"#))
        let nodes = try Self.nodes(layout)
        let points = try #require(layout["edges"]?[0]?["points"]?.array)
        let (a, b) = (try #require(nodes["a"]), try #require(nodes["b"]))
        let (ax, ay) = (try #require(a["x"]), try #require(a["y"]?.double))
        let (bx, by) = (try #require(b["x"]), try #require(b["y"]?.double))
        #expect(points[0].array == [ax, .number(ay + 15)])
        #expect(points[1].array == [bx, .number(by - 15)])
    }

    @Test("with groups, nodes are cards: taller, as wide as their caption if that is wider, and the gap between layers is kept")
    func cardsAreTaller() throws {
        let logic = try Self.logic()
        let plain = try Self.nodes(try Self.laidOut(logic, try .json(#"{"nodes":[{"id":"a"},{"id":"b"}],"edges":[{"from":"a","to":"b"}]}"#)))
        let carded = try Self.laidOut(logic, try .json(
            #"{"nodes":[{"id":"a","group":"a rather long group name"},{"id":"b"}],"edges":[{"from":"a","to":"b"}]}"#))
        let cards = try Self.nodes(carded)
        #expect(plain["a"]?["h"] == 30 && cards["a"]?["h"] == 54 && cards["b"]?["h"] == 54, "every node of a grouped graph is a card")
        let gap = { (nodes: [String: JSONValue], h: Double) throws -> Double in
            try #require(nodes["b"]?["y"]?.double) - (try #require(nodes["a"]?["y"]?.double)) - h
        }
        #expect(try gap(plain, 30) == gap(cards, 54), "the same clear space between layers")
        let caption = try #require(try logic.call("natterCanvasLogic.textWidth", "a rather long group name", 11).double)
        #expect(cards["a"]?["w"]?.double == caption + 36, "as wide as its caption, with a card's padding")
        let points = try #require(carded["edges"]?[0]?["points"]?.array)
        #expect(points[0][1]?.double == (try #require(cards["a"]?["y"]?.double)) + 27, "the edge still leaves the card's border")
    }

    @Test("edges that share a side of a node meet it at different points, in the order of their neighbours")
    func portsSpreadAlongTheBorder() throws {
        let logic = try Self.logic()
        let layout = try Self.laidOut(logic, try .json(#"""
            {"nodes":[{"id":"a"},{"id":"b"},{"id":"c"},{"id":"d"}],
             "edges":[{"from":"a","to":"d"},{"from":"b","to":"d"},{"from":"c","to":"d"}]}
            """#))
        let nodes = try Self.nodes(layout)
        let tops = try #require(layout["edges"]?.array).map { try #require($0["points"]?.array?.last?[0]?.double) }
        #expect(Set(tops).count == 3 && tops == tops.sorted(), "three distinct arrival points, left to right as a, b, c are")
        let sources = try ["a", "b", "c"].map { try #require(nodes[$0]?["x"]?.double) }
        #expect(sources == sources.sorted())
        let middle = try #require(nodes["d"]?["x"]?.double)
        #expect(tops[1] == middle, "the middle of three arrives at the centre")
    }

    @Test("a cycle is broken by one edge drawn upward, and the rest still read top-down")
    func cycleBreaksOnce() throws {
        let logic = try Self.logic()
        let layout = try Self.laidOut(logic, try .json(#"""
            {"nodes":[{"id":"a"},{"id":"b"},{"id":"c"}],
             "edges":[{"from":"a","to":"b"},{"from":"b","to":"c"},{"from":"c","to":"a"}]}
            """#))
        let nodes = try Self.nodes(layout)
        #expect(["a", "b", "c"].map { nodes[$0]?["layer"] } == [0, 1, 2].map { JSONValue.number(Double($0)) })
        let edges = try #require(layout["edges"]?.array)
        #expect(edges.map { $0["reversed"] } == [.bool(false), .bool(false), .bool(true)])
        let upward = try #require(edges[2]["points"]?.array)
        let (first, last) = (try #require(upward.first?[1]?.double), try #require(upward.last?[1]?.double))
        #expect(first > last, "from c back up to a")
        #expect(upward.first?[1] == .number(try #require(nodes["c"]?["y"]?.double) - 15), "it leaves the top of c")
        #expect(upward.last?[1] == .number(try #require(nodes["a"]?["y"]?.double) + 15), "and enters the bottom of a")
    }

    @Test("a self-loop is flagged, takes no route and reserves room on the right")
    func selfLoop() throws {
        let logic = try Self.logic()
        let without = try Self.laidOut(logic, try .json(#"{"nodes":[{"id":"a"}]}"#))
        let with = try Self.laidOut(logic, try .json(#"{"nodes":[{"id":"a"}],"edges":[{"from":"a","to":"a"}]}"#))
        let edge = try #require(with["edges"]?[0])
        #expect(edge["self"] == .bool(true) && edge["points"] == .array([]))
        let (widthWith, widthWithout) = (try #require(with["width"]?.double), try #require(without["width"]?.double))
        #expect(widthWith - widthWithout == 26)
        let node = try #require(try Self.nodes(with)["a"])
        let path = try logic.call("natterGraphLogic.loopPath", node)
        #expect(path.string?.hasPrefix("M") == true && path.string?.contains("C") == true)
    }

    @Test("ordering within a layer removes a crossing that the input order created")
    func orderingUntangles() throws {
        let logic = try Self.logic()
        let layout = try Self.laidOut(logic, try .json(#"""
            {"nodes":[{"id":"a"},{"id":"b"},{"id":"c"},{"id":"d"}],
             "edges":[{"from":"a","to":"d"},{"from":"b","to":"c"}]}
            """#))
        #expect(layout["crossings"] == 0)
        let nodes = try Self.nodes(layout)
        let order = { (id: String) throws -> Double in try #require(nodes[id]?["order"]?.double) }
        #expect(try order("d") < order("c"), "d moved left of c, under a")
    }

    @Test("parallel edges, a repeated edge and a two-cycle share one route")
    func parallelEdges() throws {
        let logic = try Self.logic()
        let layout = try Self.laidOut(logic, try .json(#"""
            {"nodes":[{"id":"a"},{"id":"b"}],
             "edges":[{"from":"a","to":"b"},{"from":"a","to":"b"},{"from":"b","to":"a"}]}
            """#))
        let edges = try #require(layout["edges"]?.array)
        #expect(edges[0]["points"] == edges[1]["points"])
        #expect(edges[2]["reversed"] == .bool(true))
        #expect(edges[2]["points"]?.array == edges[0]["points"]?.array?.reversed())
    }

    @Test("isolated nodes share the top layer, left to right in input order")
    func isolatedNodes() throws {
        let logic = try Self.logic()
        let layout = try Self.laidOut(logic, try .json(#"{"nodes":[{"id":"a"},{"id":"b"},{"id":"c"}]}"#))
        let nodes = try Self.nodes(layout)
        #expect(Set(try nodes.values.map { try #require($0["y"]?.double) }).count == 1)
        let xs = try ["a", "b", "c"].map { try #require(nodes[$0]?["x"]?.double) }
        #expect(xs == xs.sorted() && Set(xs).count == 3)
    }

    @Test("a node's width follows its label, within the limits")
    func nodeWidth() throws {
        let logic = try Self.logic()
        let layout = try Self.laidOut(logic, try .json(#"""
            {"nodes":[{"id":"a"},{"id":"b","label":"a rather long label for one node, cut at 28"}]}
            """#))
        let nodes = try Self.nodes(layout)
        #expect(nodes["a"]?["w"] == 60, "the minimum")
        let wide = try #require(nodes["b"]?["w"]?.double)
        #expect(wide > 150 && wide <= 220)
    }

    // MARK: - properties over many graphs

    static func randomGraph(seed: UInt64, nodes: Int, edges: Int) -> String {
        var random = SeededRandom(seed: seed)
        let names = (0..<nodes).map { "n\($0)" }
        let nodeList = names.map { #"{"id":"\#($0)"}"# }.joined(separator: ",")
        let edgeList = (0..<edges).map { _ in
            #"{"from":"\#(names[random.next(below: nodes)])","to":"\#(names[random.next(below: nodes)])"}"#
        }.joined(separator: ",")
        return #"{"nodes":[\#(nodeList)],"edges":[\#(edgeList)]}"#
    }

    /// Every promise the layout makes, over cyclic graphs with self-loops and repeats.
    @Test("over seeded random graphs: every node is placed, none overlaps, every edge runs between its borders")
    func layoutInvariants() throws {
        let logic = try Self.logic()
        for seed in 1...30 {
            let sizes = [(2, 1), (5, 8), (12, 20), (30, 45), (40, 120)][seed % 5]
            let data = try JSONValue.json(Self.randomGraph(seed: UInt64(seed), nodes: sizes.0, edges: sizes.1))
            let layout = try Self.laidOut(logic, data)
            let width = try #require(layout["width"]?.double), height = try #require(layout["height"]?.double)
            let nodes = try #require(layout["nodes"]?.array)
            #expect(nodes.count == sizes.0, "seed \(seed)")

            var rows: [Int: [(left: Double, right: Double, order: Int)]] = [:]
            for node in nodes {
                let x = try #require(node["x"]?.double), y = try #require(node["y"]?.double)
                let w = try #require(node["w"]?.double)
                #expect(x - w / 2 >= 0 && x + w / 2 <= width && y - 15 >= 0 && y + 15 <= height, "seed \(seed): inside the box")
                let layer = Int(try #require(node["layer"]?.double)), order = Int(try #require(node["order"]?.double))
                rows[layer, default: []].append((x - w / 2, x + w / 2, order))
            }
            for (layer, row) in rows {
                let sorted = row.sorted { $0.order < $1.order }
                for (left, right) in zip(sorted, sorted.dropFirst()) {
                    #expect(left.right + 28 <= right.left + 0.11, "seed \(seed) layer \(layer): no overlap, a gap apart")
                }
            }

            let byID = try Self.nodes(layout)
            let source = try #require(data["edges"]?.array)
            let edges = try #require(layout["edges"]?.array)
            #expect(edges.count == source.count)
            for (edge, route) in zip(source, edges) {
                let fromID = try #require(edge["from"]?.string), toID = try #require(edge["to"]?.string)
                let from = try #require(byID[fromID]), to = try #require(byID[toID])
                if route["self"] == .bool(true) {
                    #expect(edge["from"] == edge["to"] && route["points"] == .array([]), "seed \(seed)")
                    continue
                }
                let points = try #require(route["points"]?.array)
                #expect(points.count >= 2, "seed \(seed)")
                let ys = try points.map { try #require($0[1]?.double) }
                let reversed = route["reversed"] == .bool(true)
                let (fromLayer, toLayer) = (try #require(from["layer"]?.double), try #require(to["layer"]?.double))
                #expect(reversed ? fromLayer > toLayer : fromLayer < toLayer, "seed \(seed): edges run down, back edges up")
                #expect(reversed ? ys == ys.sorted(by: >) : ys == ys.sorted(), "seed \(seed): monotone in y")
                let (y0, y1) = (try #require(from["y"]?.double), try #require(to["y"]?.double))
                #expect(ys.first == (reversed ? y0 - 15 : y0 + 15) && ys.last == (reversed ? y1 + 15 : y1 - 15), "seed \(seed)")
                let (fx, fw) = (try #require(from["x"]?.double), try #require(from["w"]?.double))
                let (tx, tw) = (try #require(to["x"]?.double), try #require(to["w"]?.double))
                let (startX, endX) = (try #require(points.first?[0]?.double), try #require(points.last?[0]?.double))
                #expect(abs(startX - fx) <= fw / 2 - 10 + 0.11 && abs(endX - tx) <= tw / 2 - 10 + 0.11,
                        "seed \(seed): each end is on its node, inside the border")
            }
        }
    }

    @Test("the same data lays out to the same bytes, every time")
    func layoutIsDeterministic() throws {
        let data = try JSONValue.json(Self.randomGraph(seed: 7, nodes: 40, edges: 120))
        let first = try Self.laidOut(try Self.logic(), data)
        for _ in 0..<3 { #expect(try Self.laidOut(try Self.logic(), data) == first) }
        #expect(try Self.laidOut(try Self.logic(), data) == first)
    }

    @Test("a graph at the limits stays within the dummy-item budget: the longest edges fall back to direct curves")
    func worstCaseIsBounded() throws {
        let logic = try Self.logic()
        // 200 nodes in a chain, plus 601 distinct long edges: far more dummy
        // nodes than the budget of 30,000 would allow if every edge were routed.
        // The work is bounded by that budget, not by a clock: a wall-clock
        // assertion would only measure how busy the machine is.
        var edges = (0..<199).map { #"{"from":"n\#($0)","to":"n\#($0 + 1)"}"# }
        outer: for i in 0..<120 {
            for j in stride(from: 130, to: 200, by: 11) {
                edges.append(#"{"from":"n\#(i)","to":"n\#(j)"}"#)
                if edges.count == 800 { break outer }
            }
        }
        let nodes = (0..<200).map { #"{"id":"n\#($0)"}"# }.joined(separator: ",")
        let layout = try Self.laidOut(logic, try .json(#"{"nodes":[\#(nodes)],"edges":[\#(edges.joined(separator: ","))]}"#))
        let routes = try #require(layout["edges"]?.array)
        let direct = routes.filter { $0["direct"] == .bool(true) }
        #expect(!direct.isEmpty, "some edges were drawn directly")
        #expect(direct.allSatisfy { $0["points"]?.array?.count == 2 })
        let dummies = routes.filter { $0["direct"] != .bool(true) }.reduce(0) { $0 + ($1["points"]?.array?.count ?? 2) - 2 }
        #expect(dummies <= 30_000, "\(dummies) dummy items")
        #expect(layout["layers"] == 200)
    }

    // MARK: - steps

    @Test("a step names a node: the node, its neighbours and the edges that touch it are kept, nothing else")
    func focusSelectsTheNeighbourhood() throws {
        let logic = try Self.logic()
        let checked = try logic.call("natterGraphLogic.normalise", try .json(#"""
            {"nodes":[{"id":"a"},{"id":"b"},{"id":"c"},{"id":"d"}],
             "edges":[{"from":"a","to":"b"},{"from":"b","to":"c"},{"from":"c","to":"d"},{"from":"b","to":"b"}]}
            """#))
        let model = try #require(checked["model"])
        let focus = try logic.call("natterGraphLogic.focus", model, .string("b"))
        #expect(focus == (try .json(#"{"node":"b","near":["a","c"],"edges":[0,1,3]}"#)))
        #expect(try logic.call("natterGraphLogic.focus", model, .string("d")) == (try .json(#"{"node":"d","near":["c"],"edges":[2]}"#)))
    }

    @Test("an unknown node, no node or a payload of another shape highlights nothing, which clears the highlight")
    func focusOnNothing() throws {
        let logic = try Self.logic()
        let model = try #require(try logic.call("natterGraphLogic.normalise", try .json(#"{"nodes":[{"id":"a"}]}"#))["model"])
        let none = try JSONValue.json(#"{"node":null,"near":[],"edges":[]}"#)
        for id in [JSONValue.string("zzz"), .null, .number(3), .object(["node": .string("a")]), .string("")] {
            #expect(try logic.call("natterGraphLogic.focus", model, id) == none, "\(id)")
        }
        for payload in [#"{"node":"a"}"#, #"{"node":"a","x":1}"#] {
            #expect(try logic.call("natterGraphLogic.stepNode", try .json(payload)) == .string("a"))
        }
        for payload in [#"{}"#, #"{"node":null}"#, #"{"node":3}"#, #"[]"#, #""a""#, "null"] {
            #expect(try logic.call("natterGraphLogic.stepNode", try .json(payload)) == .null, "\(payload)")
        }
    }

    @Test("ids that are names on Object.prototype are ordinary ids")
    func prototypeNamesAreOrdinary() throws {
        let logic = try Self.logic()
        let names = ["__proto__", "constructor", "toString", "hasOwnProperty", "valueOf"]
        let nodes = names.map { #"{"id":"\#($0)"}"# }.joined(separator: ",")
        let edges = zip(names, names.dropFirst()).map { #"{"from":"\#($0)","to":"\#($1)"}"# }.joined(separator: ",")
        let data = try JSONValue.json(#"{"nodes":[\#(nodes)],"edges":[\#(edges)]}"#)
        let layout = try Self.laidOut(logic, data)
        #expect(layout["nodes"]?.array?.count == 5 && layout["layers"] == 5)
        let model = try #require(try logic.call("natterGraphLogic.normalise", data)["model"])
        let focus = try logic.call("natterGraphLogic.focus", model, .string("__proto__"))
        #expect(focus["near"] == .array([.string("constructor")]) && focus["edges"] == .array([.number(0)]))
        #expect(try logic.call("natterGraphLogic.focus", model, .string("hasOwnProperty"))["near"]?.array?.count == 2)
    }
}
