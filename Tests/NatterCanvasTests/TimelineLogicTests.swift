import Foundation
import NatterProtocol
import Testing

/// The timeline template's DOM-free logic (natter#215): strict time parsing,
/// data checking, packing events into rows, and which events a step's time
/// range touches, through a bare JavaScriptCore context.
@Suite(.timeLimit(.minutes(1)))
struct TimelineLogicTests {
    static func logic() throws -> KitLogic {
        try KitLogic("canvas-logic.js", "templates/timeline/timeline-logic.js")
    }

    static func model(_ logic: KitLogic, _ data: String) throws -> JSONValue {
        let checked = try logic.call("natterTimelineLogic.normalise", try .json(data))
        try #require(checked["ok"] == true, "refused: \(checked["error"]?.string ?? "?")")
        return try #require(checked["model"])
    }

    static func laidOut(_ logic: KitLogic, _ data: String) throws -> JSONValue {
        try logic.call("natterTimelineLogic.layout", try model(logic, data))
    }

    // MARK: - time

    /// Milliseconds since the epoch, computed independently of the code under
    /// test (Python's proleptic Gregorian arithmetic, 2026-10-03).
    static let valid: [(String, Double)] = [
        ("1970-01-01", 0),
        ("1970-01-01T00:00:00Z", 0),
        ("2026-10-03", 1790985600000),
        ("2026-10-03T09:30:00Z", 1791019800000),
        ("2026-10-03T09:30", 1791019800000),
        ("2026-10-03T09:30:15.5Z", 1791019815500),
        ("2026-10-03T09:30:15.123456789Z", 1791019815123),
        ("2026-10-03T09:30:00+02:00", 1791012600000),
        ("2026-10-03T09:30:00-05:30", 1791039600000),
        ("2026-10-03T09:30+02:00", 1791012600000),
        ("2024-02-29", 1709164800000),
        ("2000-02-29", 951782400000),
        ("0001-01-01", -62135596800000),
        ("9999-12-31T23:59:59.999Z", 253402300799999),
        ("1969-12-31T23:59:59.999Z", -1),
        ("2026-03-29T01:30:00", 1774747800000),
    ]

    @Test("an ISO-8601 time in the accepted forms is the right number of milliseconds, a time with no offset is UTC", arguments: valid)
    func parsesValidTimes(_ text: String, _ milliseconds: Double) throws {
        let logic = try Self.logic()
        #expect(try logic.call("natterTimelineLogic.parseTime", .string(text)) == .number(milliseconds), "\(text)")
    }

    @Test("a number is itself; anything else that is not an accepted ISO-8601 form is null")
    func refusesEverythingElse() throws {
        let logic = try Self.logic()
        #expect(try logic.call("natterTimelineLogic.parseTime", 12.5) == 12.5)
        #expect(try logic.call("natterTimelineLogic.parseTime", -3) == -3)
        let invalid = [
            "", "2026", "2026-10", "2026-10-3", "2026-1-03", "26-10-03", "2026-10-03T9:30", "2026-10-03T09", "2026-10-03T09:30:",
            "2026-10-03T24:00", "2026-10-03T23:60", "2026-10-03T23:59:60", "2026-13-01", "2026-00-10", "2026-10-00",
            "2026-04-31", "2025-02-29", "1900-02-29", "2026-10-03 09:30", "2026-10-03t09:30", "2026-10-03T09:30z",
            "2026-10-03T09:30:00+0200", "2026-10-03T09:30:00+2:00", "2026-10-03T09:30:00+24:00", "2026-10-03T09:30:00+02:60",
            "2026-10-03T09:30:00.Z", "2026-10-03T09:30:00.1234567890Z", "2026-10-03T09:30.5Z", "2026-10-03Z",
            " 2026-10-03", "2026-10-03 ", "2026-10-03\n", "+2026-10-03", "2026-10-03T09:30:00Z+01:00",
            "\u{FF12}\u{FF10}\u{FF12}\u{FF16}-10-03", "\u{0662}\u{0660}\u{0662}\u{0666}-10-03", "Oct 3 2026", "yesterday",
        ]
        for text in invalid {
            #expect(try logic.call("natterTimelineLogic.parseTime", .string(text)) == .null, "\(text.debugDescription)")
        }
        for value in [JSONValue.null, true, .array([]), .object([:])] {
            #expect(try logic.call("natterTimelineLogic.parseTime", value) == .null, "\(value)")
        }
    }

    // MARK: - checking the data

    @Test("numbers, or ISO-8601 strings, in any mix of starts, ends, lanes and instants, are accepted")
    func acceptedForms() throws {
        let logic = try Self.logic()
        for data in [
            #"{"events":[{"label":"a","start":0}]}"#,
            #"{"unit":"ms","events":[{"label":"a","start":0,"end":5,"lane":"x"},{"label":"b","start":5,"end":5}]}"#,
            #"{"events":[{"label":"a","start":"2026-10-03"},{"label":"b","start":"2026-10-03T09:30Z","end":"2026-10-04"}]}"#,
            #"{"unit":null,"events":[{"label":"","start":-5,"end":null,"lane":null}]}"#,
            #"{"events":[{"label":"a","start":"2026-10-03T10:00:00+02:00","end":"2026-10-03T08:00:00Z"}]}"#,
        ] {
            let checked = try logic.call("natterTimelineLogic.normalise", try .json(data))
            #expect(checked["ok"] == true, "\(data): \(checked["error"]?.string ?? "")")
        }
    }

    static let refused: [(String, String, String)] = [
        ("not an object", "[]", "data must be an object"),
        ("no events", "{}", "data.events must be an array"),
        ("events that are an object", #"{"events":{}}"#, "data.events must be an array"),
        ("an empty event list", #"{"events":[]}"#, "data.events is empty"),
        ("a unit that is a number", #"{"unit":5,"events":[{"label":"a","start":1}]}"#, "data.unit must be a string"),
        ("an event that is a string", #"{"events":["a"]}"#, "events[0] must be an object"),
        ("an event without a label", #"{"events":[{"start":1}]}"#, "events[0].label must be a string"),
        ("a label that is a number", #"{"events":[{"label":1,"start":1}]}"#, "events[0].label must be a string"),
        ("a lane that is a number", #"{"events":[{"label":"a","start":1,"lane":2}]}"#, "events[0].lane must be a string"),
        ("no start", #"{"events":[{"label":"a"}]}"#, "events[0].start must be a number or an ISO-8601 string"),
        ("a start that is null", #"{"events":[{"label":"a","start":null}]}"#, "events[0].start must be a number or an ISO-8601 string"),
        ("a start that is true", #"{"events":[{"label":"a","start":true}]}"#, "events[0].start must be a number or an ISO-8601 string"),
        ("a start that is not a time", #"{"events":[{"label":"a","start":"soon"}]}"#, "events[0].start is not an ISO-8601 time"),
        ("a date that does not exist", #"{"events":[{"label":"a","start":"2026-02-30"}]}"#, "events[0].start is not an ISO-8601 time"),
        ("an end that is not a time", #"{"events":[{"label":"a","start":1,"end":"x"}]}"#, "events[0].end must be a number, like the first time"),
        ("an end of the wrong kind", #"{"events":[{"label":"a","start":"2026-10-03","end":5}]}"#,
         "events[0].end must be a string, like the first time"),
        ("an end before its start", #"{"events":[{"label":"a","start":5,"end":4}]}"#, "events[0].end is before its start"),
        ("an end before its start across offsets", #"{"events":[{"label":"a","start":"2026-10-03T10:00:00Z","end":"2026-10-03T11:00:00+02:00"}]}"#,
         "events[0].end is before its start"),
        ("kinds mixed across events", #"{"events":[{"label":"a","start":1},{"label":"b","start":"2026-10-03"}]}"#,
         "events[1].start must be a number, like the first time"),
        ("a string start after a string", #"{"events":[{"label":"a","start":"2026-10-03"},{"label":"b","start":7}]}"#,
         "events[1].start must be a string, like the first time"),
    ]

    @Test("every malformed shape is refused with the rule it broke", arguments: refused)
    func malformedIsRefused(_ name: String, _ data: String, _ error: String) throws {
        let checked = try Self.logic().call("natterTimelineLogic.normalise", try .json(data))
        #expect(checked["ok"] == false, "\(name)")
        #expect(checked["error"]?.string == error, "\(name)")
    }

    @Test("more events than the limit is refused with the limit")
    func countIsLimited() throws {
        let logic = try Self.logic()
        let limit = Int(try #require(try logic.evaluate("natterTimelineLogic.limits")["events"]?.double))
        func events(_ count: Int) -> String {
            "[" + (0..<count).map { #"{"label":"e","start":\#($0)}"# }.joined(separator: ",") + "]"
        }
        #expect(try logic.call("natterTimelineLogic.normalise", try .json(#"{"events":\#(events(limit))}"#))["ok"] == true)
        let over = try logic.call("natterTimelineLogic.normalise", try .json(#"{"events":\#(events(limit + 1))}"#))
        #expect(over["error"]?.string == "data.events has \(limit + 1) entries; the limit is \(limit)")
    }

    @Test("lanes are in order of first appearance, an event with no lane is the lane named empty, an end equal to the start is an instant")
    func modelDetails() throws {
        let logic = try Self.logic()
        let model = try Self.model(logic, #"""
            {"unit":" ms ","events":[{"label":"a","start":1,"lane":"b"},{"label":"b","start":2},{"label":"c","start":3,"end":3,"lane":"a"},
                                     {"label":"d","start":4,"end":9,"lane":"b"},{"label":"  two\nwords ","start":0}]}
            """#)
        #expect(model["lanes"] == (try .json(#"["b","","a"]"#)))
        #expect(model["unit"] == "ms")
        #expect(model["timeKind"] == "number")
        let events = try #require(model["events"]?.array)
        #expect(events.map { $0["laneIndex"] } == [0, 1, 2, 0, 1])
        #expect(events[2]["end"] == .null, "an explicit end equal to the start is an instant")
        #expect(events[3]["end"] == 9)
        #expect(events[4]["label"] == "two words")
    }

    @Test("the domain spans every start and end with 2% either side; one moment still has a span; ISO data is a time axis")
    func domain() throws {
        let logic = try Self.logic()
        let span = try Self.model(logic, #"{"events":[{"label":"a","start":100,"end":200},{"label":"b","start":150}]}"#)
        let one = try Self.model(logic, #"{"events":[{"label":"a","start":5}]}"#)
        let iso = try Self.model(logic, #"{"events":[{"label":"a","start":"1970-01-01T00:00:10Z"}]}"#)
        let spanDomain = try JSONValue.json("[98,202]"), oneDomain = try JSONValue.json("[4,6]")
        let isoDomain = try JSONValue.json("[9000,11000]")
        #expect(span["domain"] == spanDomain)
        #expect(one["domain"] == oneDomain)
        #expect(iso["domain"] == isoDomain, "a second either side for one ISO moment")
        #expect(iso["timeKind"] == "time")
    }

    // MARK: - layout

    @Test("events in one lane that overlap, or whose labels would, take different rows; ones that clear each other share a row")
    func rowsAreShared() throws {
        let logic = try Self.logic()
        let layout = try Self.laidOut(logic, #"""
            {"events":[{"label":"a","start":0,"end":100},{"label":"b","start":50,"end":150},{"label":"c","start":600,"end":700}]}
            """#)
        let events = try #require(layout["events"]?.array)
        #expect(events.map { $0["row"] } == [0, 1, 0], "a and b overlap; c is far to the right of a and its label")
        let lane = try #require(layout["lanes"]?[0])
        #expect(lane["rows"] == 2)
        #expect(lane["height"] == 60, "two rows of 24 and 6 above and below")
    }

    @Test("a lane is as tall as its rows, and lanes stack in order of first appearance")
    func lanesStack() throws {
        let logic = try Self.logic()
        let layout = try Self.laidOut(logic, #"""
            {"events":[{"label":"a","start":0,"end":10,"lane":"top"},{"label":"b","start":5,"end":15,"lane":"top"},
                       {"label":"c","start":0,"end":10,"lane":"below"}]}
            """#)
        let lanes = try #require(layout["lanes"]?.array)
        #expect(lanes.map { $0["name"] } == ["top", "below"])
        #expect(lanes[0]["top"] == 34)
        #expect(lanes[0]["rows"] == 2)
        #expect(lanes[0]["height"] == 60)
        #expect(lanes[1]["top"] == 94)
        #expect(lanes[1]["rows"] == 1)
        #expect(lanes[1]["height"] == 36)
        #expect(layout["plotBottom"] == 130)
        #expect(layout["height"] == 140)
        #expect(layout["laneless"] == false)
    }

    @Test("with no lane at all there is no gutter for lane names")
    func lanelessUsesTheWidth() throws {
        let logic = try Self.logic()
        let plain = try Self.laidOut(logic, #"{"events":[{"label":"a","start":0}]}"#)
        let laned = try Self.laidOut(logic, #"{"events":[{"label":"a","start":0,"lane":"x"}]}"#)
        #expect(plain["laneless"] == true)
        #expect(plain["left"] == 20)
        #expect(laned["laneless"] == false)
        #expect(laned["left"] == 150)
    }

    @Test("the layout is the page's own width, never under the minimum; an unmeasured page gets the default")
    func layoutTakesTheWidth() throws {
        let logic = try Self.logic()
        let model = try Self.model(logic, #"{"events":[{"label":"a","start":0,"end":10,"lane":"x"}]}"#)
        func laidOut(_ width: JSONValue) throws -> JSONValue { try logic.call("natterTimelineLogic.layout", model, width) }
        #expect(try laidOut(1200)["width"] == 1200)
        #expect(try laidOut(1200)["right"] == 1172, "the right margin is kept")
        #expect(try laidOut(700.6)["width"] == 701)
        #expect(try laidOut(300)["width"] == 480, "narrower than the minimum scrolls")
        for unmeasured: JSONValue in [0, -1, .null, "wide"] {
            #expect(try laidOut(unmeasured)["width"] == 960, "\(unmeasured)")
        }
    }

    @Test("a label goes right of its event, left when the right has no room, over the event when neither has")
    func labelSides() throws {
        let logic = try Self.logic()
        let layout = try Self.laidOut(logic, #"""
            {"events":[{"label":"early","start":0,"end":10},{"label":"a late event near the right edge","start":1000,"end":1010},
                       {"label":"a label too long to fit on either side of its event","start":0,"end":1010,"lane":"wide"}]}
            """#)
        let sides = try #require(layout["events"]?.array).map { $0["side"] }
        #expect(sides == ["right", "left", "over"])
    }

    @Test("an instant is a point, a bar is at least three pixels wide, and every event is inside the viewBox")
    func shapes() throws {
        let logic = try Self.logic()
        let layout = try Self.laidOut(logic, #"""
            {"events":[{"label":"instant","start":500},{"label":"sliver","start":500,"end":500.001},{"label":"span","start":0,"end":1000}]}
            """#)
        let events = try #require(layout["events"]?.array)
        #expect(events[0]["instant"] == true)
        #expect(events[0]["x0"] == events[0]["x1"])
        #expect(events[1]["instant"] == false)
        let sliver = (try #require(events[1]["x1"]?.double)) - (try #require(events[1]["x0"]?.double))
        #expect(sliver >= 3)
        for event in events {
            let (x0, x1) = (try #require(event["x0"]?.double), try #require(event["x1"]?.double))
            #expect(x0 >= 20 && x1 <= 932 + 3, "\(event)")
        }
    }

    static func randomTrace(seed: UInt64, events: Int) -> String {
        var random = SeededRandom(seed: seed)
        let words = ["listen", "send", "a longer label for the trace", "x", "reply streaming", "tool call: Grep", "approval"]
        let list = (0..<events).map { _ -> String in
            let start = random.next(below: 10_000)
            let end = random.next(below: 3) == 0 ? "" : #","end":\#(start + random.next(below: 2_500))"#
            let lane = random.next(below: 4) == 0 ? "" : #","lane":"lane \#(random.next(below: 5))""#
            return #"{"label":"\#(words[random.next(below: words.count)])","start":\#(start)\#(end)\#(lane)}"#
        }
        return #"{"events":[\#(list.joined(separator: ","))]}"#
    }

    @Test("over seeded random traces: no two things in one row overlap, each event sits in its lane, all of it is in the viewBox")
    func layoutInvariants() throws {
        let logic = try Self.logic()
        for seed in 1...20 {
            let data = Self.randomTrace(seed: UInt64(seed), events: [3, 12, 40, 120][seed % 4])
            let model = try Self.model(logic, data)
            // A narrow stage, the default and a wide one (natter#228): the page lays out at its own width.
            let stageWidth = [480.0, 960, 1400][seed % 3]
            let layout = try logic.call("natterTimelineLogic.layout", model, .number(stageWidth))
            #expect(layout["width"]?.double == stageWidth, "seed \(seed)")
            let events = try #require(model["events"]?.array)
            let placed = try #require(layout["events"]?.array)
            let lanes = try #require(layout["lanes"]?.array)
            let height = try #require(layout["height"]?.double)
            #expect(placed.count == events.count, "seed \(seed)")

            var occupied: [String: [(from: Double, to: Double)]] = [:]
            for (event, spot) in zip(events, placed) {
                let lane = try #require(lanes[Int(try #require(event["laneIndex"]?.double))])
                let (cy, row) = (try #require(spot["cy"]?.double), Int(try #require(spot["row"]?.double)))
                let (top, laneHeight) = (try #require(lane["top"]?.double), try #require(lane["height"]?.double))
                #expect(cy - 12 >= top && cy + 12 <= top + laneHeight, "seed \(seed): inside its lane")
                #expect(cy + 12 <= height, "seed \(seed): inside the box")

                let (x0, x1) = (try #require(spot["x0"]?.double), try #require(spot["x1"]?.double))
                let labelX = try #require(spot["labelX"]?.double)
                let text = try #require(event["text"]?.string)
                let width = try #require(try logic.call("natterCanvasLogic.textWidth", .string(text)).double)
                let isInstant = spot["instant"] == true
                let (markLeft, markRight) = isInstant ? (x0 - 6, x0 + 6) : (x0, x1)
                var from = markLeft, to = markRight
                switch spot["side"]?.string {
                case "right": to = max(to, labelX + width)
                case "left": from = min(from, labelX - width)
                default: to = max(to, labelX + width)
                }
                let key = "\(Int(try #require(event["laneIndex"]?.double))) \(row)"
                for other in occupied[key, default: []] {
                    #expect(to + 10 <= other.from + 0.2 || from >= other.to + 10 - 0.2, "seed \(seed) \(key): two things overlap in a row")
                }
                #expect(from >= 8 - 0.2 && to <= stageWidth - 8 + 0.2 || spot["side"]?.string == "over", "seed \(seed): inside the width")
                occupied[key, default: []].append((from, to))
            }
        }
    }

    @Test("the same data lays out to the same bytes, every time")
    func layoutIsDeterministic() throws {
        let data = Self.randomTrace(seed: 9, events: 150)
        let first = try Self.laidOut(try Self.logic(), data)
        for _ in 0..<2 { #expect(try Self.laidOut(try Self.logic(), data) == first) }
    }

    @Test("a trace at the limit has a row for every event at worst, so the work is bounded by the event count")
    func worstCaseIsBounded() throws {
        let logic = try Self.logic()
        // 1000 events all at one moment in one lane: each needs its own row.
        let events = (0..<1000).map { #"{"label":"event number \#($0)","start":0,"end":1}"# }.joined(separator: ",")
        let layout = try Self.laidOut(logic, #"{"events":[\#(events)]}"#)
        #expect(layout["lanes"]?[0]?["rows"] == 1000)
        #expect(layout["events"]?.array?.count == 1000)
    }

    // MARK: - steps

    @Test("a step touches the events that overlap its range, ends included, instants too; a missing end is the start")
    func focusSelectsOverlaps() throws {
        let logic = try Self.logic()
        let model = try Self.model(logic, #"""
            {"events":[{"label":"a","start":0,"end":10},{"label":"b","start":10},{"label":"c","start":11,"end":20},
                       {"label":"d","start":30},{"label":"e","start":5,"end":6}]}
            """#)
        func focus(_ payload: String) throws -> JSONValue { try logic.call("natterTimelineLogic.focus", model, try .json(payload)) }
        #expect(try focus(#"{"start":10,"end":10}"#) == (try .json(#"{"range":[10,10],"events":[0,1]}"#)), "touching at 10: a ends there, b is there")
        #expect(try focus(#"{"start":10}"#) == (try .json(#"{"range":[10,10],"events":[0,1]}"#)), "no end is the start")
        #expect(try focus(#"{"start":6.5,"end":10.5}"#) == (try .json(#"{"range":[6.5,10.5],"events":[0,1]}"#)))
        #expect(try focus(#"{"start":0,"end":100}"#) == (try .json(#"{"range":[0,100],"events":[0,1,2,3,4]}"#)))
        #expect(try focus(#"{"start":21,"end":29}"#) == (try .json(#"{"range":[21,29],"events":[]}"#)), "a valid range that touches nothing")
    }

    @Test("a step in the other kind of time, a reversed range or any other payload names no range, which clears the highlight")
    func focusOnNothing() throws {
        let logic = try Self.logic()
        let numeric = try Self.model(logic, #"{"events":[{"label":"a","start":0,"end":10}]}"#)
        let nothing = try JSONValue.json(#"{"range":null,"events":[]}"#)
        for payload in [#"{}"#, #"{"start":"2026-10-03"}"#, #"{"start":5,"end":2}"#, #"{"start":null}"#, #"{"start":true}"#,
                        #"{"end":5}"#, #"[]"#, #""5""#, "null", #"{"start":5,"end":"7"}"#] {
            #expect(try logic.call("natterTimelineLogic.focus", numeric, try .json(payload)) == nothing, "\(payload)")
        }
        let time = try Self.model(logic, #"{"events":[{"label":"a","start":"2026-10-03T10:00:00Z","end":"2026-10-03T12:00:00Z"}]}"#)
        #expect(try logic.call("natterTimelineLogic.focus", time, try .json(#"{"start":5}"#)) == nothing, "a number is not a time of day here")
        let range = try logic.call("natterTimelineLogic.focus", time, try .json(#"{"start":"2026-10-03T11:00:00Z","end":"2026-10-03T13:00:00+01:00"}"#))
        #expect(range["events"] == (try .json("[0]")))
        #expect(range["range"] == (try .json("[1791025200000,1791028800000]")), "11:00Z to 13:00+01:00, which is 12:00Z")
    }
}
