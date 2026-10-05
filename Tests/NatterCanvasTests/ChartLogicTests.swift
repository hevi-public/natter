import Foundation
import NatterProtocol
import Testing

/// The chart template's DOM-free logic (natter#215): data checking, the table
/// view's rows, ranges, a bar's geometry and step matching, through a bare
/// JavaScriptCore context.
@Suite(.timeLimit(.minutes(1)))
struct ChartLogicTests {
    static func logic() throws -> KitLogic {
        try KitLogic("canvas-logic.js", "templates/chart/chart-logic.js")
    }

    static func model(_ logic: KitLogic, _ data: String) throws -> JSONValue {
        let checked = try logic.call("natterChartLogic.normalise", try .json(data))
        try #require(checked["ok"] == true, "refused: \(checked["error"]?.string ?? "?")")
        return try #require(checked["model"])
    }

    // MARK: - checking the data

    @Test("a line chart with numbers, a bar chart with categories and a line over categories are accepted")
    func acceptedForms() throws {
        let logic = try Self.logic()
        for data in [
            #"{"series":[{"name":"a","points":[[1,2]]}]}"#,
            #"{"kind":"line","x":{"label":"t"},"y":{"label":"ms"},"series":[{"name":"a","points":[[1,2],[2,3]]}]}"#,
            #"{"kind":"bar","series":[{"name":"a","points":[["x",1],["y",2]]},{"name":"b","points":[["x",3]]}]}"#,
            #"{"kind":"bar","series":[{"name":"a","points":[[1,1],[2,2]]}]}"#,
            #"{"kind":null,"x":null,"y":{"label":null},"series":[{"name":"a","points":[["x",-1.5]]}]}"#,
            #"{"series":[{"name":"a","points":[[1,2],[1,3]]}]}"#,
        ] {
            let checked = try logic.call("natterChartLogic.normalise", try .json(data))
            #expect(checked["ok"] == true, "\(data): \(checked["error"]?.string ?? "")")
        }
    }

    static let refused: [(String, String, String)] = [
        ("not an object", "[]", "data must be an object"),
        ("an unknown kind", #"{"kind":"pie","series":[{"name":"a","points":[[1,1]]}]}"#, #"data.kind must be "line" or "bar""#),
        ("a numeric kind", #"{"kind":1,"series":[]}"#, #"data.kind must be "line" or "bar""#),
        ("x that is a string", #"{"x":"t","series":[]}"#, "data.x must be an object"),
        ("an x label that is a number", #"{"x":{"label":3},"series":[]}"#, "data.x.label must be a string"),
        ("a y that is a list", #"{"y":[],"series":[]}"#, "data.y must be an object"),
        ("no series", #"{}"#, "data.series must be an array"),
        ("no series entries", #"{"series":[]}"#, "data.series is empty"),
        ("a series that is a string", #"{"series":["a"]}"#, "series[0] must be an object"),
        ("a series without a name", #"{"series":[{"points":[[1,1]]}]}"#, "series[0].name must be a non-empty string"),
        ("an empty name", #"{"series":[{"name":"","points":[[1,1]]}]}"#, "series[0].name must be a non-empty string"),
        ("a repeated name", #"{"series":[{"name":"a","points":[[1,1]]},{"name":"a","points":[[1,1]]}]}"#,
         #"series[1].name repeats "a""#),
        ("points that are not a list", #"{"series":[{"name":"a","points":"1,2"}]}"#, "series[0].points must be an array"),
        ("no points", #"{"series":[{"name":"a","points":[]}]}"#, "series[0].points is empty"),
        ("a point that is a number", #"{"series":[{"name":"a","points":[3]}]}"#, "series[0].points[0] must be [x, y]"),
        ("a point of three", #"{"series":[{"name":"a","points":[[1,2,3]]}]}"#, "series[0].points[0] must be [x, y]"),
        ("a point that is an object", #"{"series":[{"name":"a","points":[{"x":1,"y":2}]}]}"#, "series[0].points[0] must be [x, y]"),
        ("an x that is null", #"{"series":[{"name":"a","points":[[null,2]]}]}"#, "series[0].points[0][0] must be a number or a string"),
        ("an x that is true", #"{"series":[{"name":"a","points":[[true,2]]}]}"#, "series[0].points[0][0] must be a number or a string"),
        ("a y that is a string", #"{"series":[{"name":"a","points":[[1,"2"]]}]}"#, "series[0].points[0][1] must be a number"),
        ("a y that is null", #"{"series":[{"name":"a","points":[[1,null]]}]}"#, "series[0].points[0][1] must be a number"),
        ("x kinds mixed in a series", #"{"series":[{"name":"a","points":[[1,1],["b",2]]}]}"#,
         "series[0].points[1][0] must be a number, like the first x"),
        ("x kinds mixed across series", #"{"series":[{"name":"a","points":[["a",1]]},{"name":"b","points":[[2,2]]}]}"#,
         "series[1].points[0][0] must be a string, like the first x"),
        ("a category repeated in a series", #"{"series":[{"name":"a","points":[["x",1],["x",2]]}]}"#, #"series[0] repeats the x value "x""#),
        ("a bar x repeated in a series", #"{"kind":"bar","series":[{"name":"a","points":[[4,1],[4,2]]}]}"#, #"series[0] repeats the x value "4""#),
    ]

    @Test("every malformed shape is refused with the rule it broke", arguments: refused)
    func malformedIsRefused(_ name: String, _ data: String, _ error: String) throws {
        let checked = try Self.logic().call("natterChartLogic.normalise", try .json(data))
        #expect(checked["ok"] == false, "\(name)")
        #expect(checked["error"]?.string == error, "\(name)")
    }

    @Test("more series, or more points in a series, than the limit is refused with the limit")
    func countsAreLimited() throws {
        let logic = try Self.logic()
        let limits = try logic.evaluate("natterChartLogic.limits")
        let seriesLimit = Int(try #require(limits["series"]?.double)), pointLimit = Int(try #require(limits["points"]?.double))
        func series(_ count: Int) -> String {
            "[" + (0..<count).map { #"{"name":"s\#($0)","points":[[1,1]]}"# }.joined(separator: ",") + "]"
        }
        #expect(try logic.call("natterChartLogic.normalise", try .json(#"{"series":\#(series(seriesLimit))}"#))["ok"] == true)
        let over = try logic.call("natterChartLogic.normalise", try .json(#"{"series":\#(series(seriesLimit + 1))}"#))
        #expect(over["error"]?.string == "data.series has \(seriesLimit + 1) entries; the limit is \(seriesLimit)")
        func points(_ count: Int) -> String { "[" + (0..<count).map { "[\($0),1]" }.joined(separator: ",") + "]" }
        #expect(try logic.call("natterChartLogic.normalise", try .json(#"{"series":[{"name":"a","points":\#(points(pointLimit))}]}"#))["ok"] == true)
        let tooMany = try logic.call("natterChartLogic.normalise", try .json(#"{"series":[{"name":"a","points":\#(points(pointLimit + 1))}]}"#))
        #expect(tooMany["error"]?.string == "series[0].points has \(pointLimit + 1) entries; the limit is \(pointLimit)")
    }

    // MARK: - the model

    @Test("each series takes the slot of its position; the kind defaults to line; labels are trimmed")
    func slotsAndDefaults() throws {
        let logic = try Self.logic()
        let model = try Self.model(logic, #"""
            {"x":{"label":"  time "},"series":[{"name":"a","points":[[1,1]]},{"name":"b","points":[[1,2]]},{"name":"c","points":[[1,3]]}]}
            """#)
        #expect(model["kind"] == "line" && model["xKind"] == "number")
        #expect(model["xLabel"] == "time" && model["yLabel"] == "")
        #expect(model["series"]?.array?.map { $0["slot"] } == [1, 2, 3])
    }

    @Test("a numeric line is drawn in x order; a bar or a text axis keeps the order given, and categories are the first appearance across series")
    func orderAndCategories() throws {
        let logic = try Self.logic()
        let line = try Self.model(logic, #"{"series":[{"name":"a","points":[[3,30],[1,10],[2,20]]}]}"#)
        #expect(line["series"]?[0]?["points"] == (try .json("[[1,10],[2,20],[3,30]]")))
        let bar = try Self.model(logic, #"""
            {"kind":"bar","series":[{"name":"a","points":[["z",1],["y",2]]},{"name":"b","points":[["x",3],["z",4]]}]}
            """#)
        #expect(bar["series"]?[0]?["points"] == (try .json(#"[["z",1],["y",2]]"#)))
        #expect(bar["categories"] == (try .json(#"["z","y","x"]"#)))
        let numericBar = try Self.model(logic, #"{"kind":"bar","series":[{"name":"a","points":[[3,1],[1,2]]}]}"#)
        #expect(numericBar["series"]?[0]?["points"] == (try .json("[[3,1],[1,2]]")), "bars are categories: not sorted")
    }

    // MARK: - the table view

    @Test("the table has one row per x, a column per series, empty where a series has no point, and tidy numbers")
    func tableRows() throws {
        let logic = try Self.logic()
        let numeric = try Self.model(logic, #"""
            {"series":[{"name":"a","points":[[2,0.30000000000000004],[1,10]]},{"name":"b","points":[[3,5],[1,7]]}]}
            """#)
        #expect(try logic.call("natterChartLogic.rows", numeric) == (try .json(#"""
            [{"x":"1","cells":["10","7"]},{"x":"2","cells":["0.3",""]},{"x":"3","cells":["","5"]}]
            """#)))
        let categories = try Self.model(logic, #"""
            {"kind":"bar","series":[{"name":"a","points":[["q",1]]},{"name":"b","points":[["p",2],["q",3]]}]}
            """#)
        #expect(try logic.call("natterChartLogic.rows", categories) == (try .json(#"""
            [{"x":"q","cells":["1","3"]},{"x":"p","cells":["","2"]}]
            """#)))
    }

    @Test("formatValue keeps eight significant digits, so a sum reads 0.3")
    func formatValue() throws {
        let logic = try Self.logic()
        #expect(try logic.call("natterChartLogic.formatValue", 0.30000000000000004) == "0.3")
        #expect(try logic.call("natterChartLogic.formatValue", 12) == "12")
        #expect(try logic.call("natterChartLogic.formatValue", 1234567.891) == "1234567.9")
        #expect(try logic.call("natterChartLogic.formatValue", -2.5) == "-2.5")
    }

    // MARK: - ranges

    @Test("the y range includes zero for bars, not for lines, and a single value gets room either side")
    func ranges() throws {
        let logic = try Self.logic()
        let bar = try Self.model(logic, #"{"kind":"bar","series":[{"name":"a","points":[["x",50],["y",80]]}]}"#)
        #expect(try logic.call("natterChartLogic.yRange", bar) == (try .json("[0,80]")))
        let line = try Self.model(logic, #"{"series":[{"name":"a","points":[[1,50],[2,80]]}]}"#)
        #expect(try logic.call("natterChartLogic.yRange", line) == (try .json("[50,80]")))
        #expect(try logic.call("natterChartLogic.xRange", line) == (try .json("[1,2]")))
        let one = try Self.model(logic, #"{"series":[{"name":"a","points":[[5,7]]}]}"#)
        #expect(try logic.call("natterChartLogic.yRange", one) == (try .json("[6,8]")))
        #expect(try logic.call("natterChartLogic.xRange", one) == (try .json("[4,6]")))
        let negative = try Self.model(logic, #"{"kind":"bar","series":[{"name":"a","points":[["x",-4],["y",-1]]}]}"#)
        #expect(try logic.call("natterChartLogic.yRange", negative) == (try .json("[-4,0]")))
    }

    // MARK: - a bar

    @Test("a bar's data end is rounded and its baseline end is square, up or down; a short bar is rounded less; no height is no bar")
    func barGeometry() throws {
        let logic = try Self.logic()
        let path = { (x: Double, w: Double, base: Double, tip: Double, r: Double) throws -> String in
            try #require(try logic.call("natterChartLogic.barPath", .number(x), .number(w), .number(base), .number(tip), .number(r)).string)
        }
        #expect(try path(10, 20, 100, 40, 4) == "M10,100L10,44Q10,40 14,40L26,40Q30,40 30,44L30,100Z", "up: tip above the baseline")
        #expect(try path(10, 20, 100, 160, 4) == "M10,100L10,156Q10,160 14,160L26,160Q30,160 30,156L30,100Z", "down: tip below it")
        #expect(try path(0, 20, 100, 98, 4) == "M0,100L0,99Q0,98 1,98L19,98Q20,98 20,99L20,100Z", "a 2 px bar rounds by 1")
        #expect(try path(0, 6, 100, 0, 4) == "M0,100L0,3Q0,0 3,0L3,0Q6,0 6,3L6,100Z", "a 6 px wide bar rounds by 3")
        #expect(try path(0, 20, 100, 100, 4) == "")
        #expect(try path(0, 0, 100, 0, 4) == "")
    }

    // MARK: - steps

    @Test("a step names a series by its exact name; anything else names none, which clears the highlight")
    func focusByName() throws {
        let logic = try Self.logic()
        let model = try Self.model(logic, #"""
            {"series":[{"name":"parse","points":[[1,1]]},{"name":"layout","points":[[1,2]]},{"name":"__proto__","points":[[1,3]]}]}
            """#)
        #expect(try logic.call("natterChartLogic.focus", model, try .json(#"{"series":"layout"}"#)) == (try .json(#"{"series":1}"#)))
        #expect(try logic.call("natterChartLogic.focus", model, try .json(#"{"series":"__proto__"}"#)) == (try .json(#"{"series":2}"#)))
        for payload in [#"{"series":"Layout"}"#, #"{"series":"lay"}"#, #"{"series":3}"#, #"{"series":null}"#, #"{}"#,
                        #"{"node":"layout"}"#, #"[]"#, #""layout""#, "null"] {
            #expect(try logic.call("natterChartLogic.focus", model, try .json(payload)) == (try .json(#"{"series":null}"#)), "\(payload)")
        }
    }

    @Test("a tick label is cut to the room it has, never below four characters")
    func tickLabels() throws {
        let logic = try Self.logic()
        #expect(try logic.call("natterChartLogic.tickLabel", "NatterCanvas", 130) == "NatterCanvas")
        #expect(try logic.call("natterChartLogic.tickLabel", "NatterCanvas", 52) == "NatterC\u{2026}")
        #expect(try logic.call("natterChartLogic.tickLabel", "NatterCanvas", 10) == "Nat\u{2026}")
        #expect(try logic.call("natterChartLogic.tickLabel", 42, 10) == "42")
    }

    // MARK: - the frame, hover and end labels (natter#228)

    @Test("the frame is the stage's width in pixels, never under the minimum; the height follows it within bounds; an unmeasured stage gets the default")
    func frameFollowsTheStage() throws {
        let logic = try Self.logic()
        #expect(try logic.call("natterChartLogic.frame", 720) == (try .json(#"{"width":720,"height":360}"#)))
        #expect(try logic.call("natterChartLogic.frame", 1040) == (try .json(#"{"width":1040,"height":420}"#)), "a wide stage, not a tall chart")
        #expect(try logic.call("natterChartLogic.frame", 300) == (try .json(#"{"width":360,"height":240}"#)), "narrower than the minimum scrolls")
        #expect(try logic.call("natterChartLogic.frame", 600.4) == (try .json(#"{"width":600,"height":300}"#)))
        for unmeasured: JSONValue in [0, -5, .null, "wide"] {
            #expect(try logic.call("natterChartLogic.frame", unmeasured) == (try .json(#"{"width":720,"height":360}"#)), "\(unmeasured)")
        }
    }

    @Test("the readout snaps to the nearest position, the earlier one on a tie, and to none when there are none")
    func nearestPosition() throws {
        let logic = try Self.logic()
        let positions = JSONValue.array([10, 50, 90])
        #expect(try logic.call("natterChartLogic.nearest", positions, -40) == 0)
        #expect(try logic.call("natterChartLogic.nearest", positions, 29) == 0)
        #expect(try logic.call("natterChartLogic.nearest", positions, 30) == 0, "a tie goes to the earlier")
        #expect(try logic.call("natterChartLogic.nearest", positions, 31) == 1)
        #expect(try logic.call("natterChartLogic.nearest", positions, 400) == 2)
        #expect(try logic.call("natterChartLogic.nearest", .array([]), 10) == -1)
    }

    @Test("two to four lines that end apart are all labelled at their ends; a crowd, a collision or a single line gets none")
    func endLabelsAllOrNone() throws {
        let logic = try Self.logic()
        func labels(_ ys: [Double?]) throws -> JSONValue {
            let ends = JSONValue.array(ys.enumerated().map { .object(["index": .number(Double($0.offset)), "y": $0.element.map { .number($0) } ?? .null]) })
            return try logic.call("natterChartLogic.endLabels", ends)
        }
        #expect(try labels([20, 80, 50]) == (try .json(#"[{"index":0,"y":20},{"index":1,"y":80},{"index":2,"y":50}]"#)))
        #expect(try labels([20, 34]) == (try .json(#"[{"index":0,"y":20},{"index":1,"y":34}]"#)), "exactly the gap apart is apart")
        #expect(try labels([20, 33]) == .array([]), "closer than the gap: the legend alone names them")
        #expect(try labels([10, 40, 70, 100, 130]) == .array([]), "more than four lines")
        #expect(try labels([40]) == .array([]), "one line needs no label")
        #expect(try labels([20, nil]) == .array([]))
    }
}
