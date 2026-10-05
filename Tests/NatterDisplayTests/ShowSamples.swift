import Foundation
import NatterProtocol
import Testing

/// What the d3 templates' data looks like, right and wrong (natter#215),
/// written as JSON text so one table serves both the MCP helper's tests
/// (which feed `JSONSerialization` values) and the socket's (which feed
/// `JSONValue`).
struct ShowCase: Sendable {
    let name: String
    let template: CanvasTemplateName
    let data: String
    /// For a refused case, a fragment of what the agent reads.
    var message: String = ""

    /// `data` as the MCP request carries it.
    func arguments() throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any])
    }

    func value() throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(data.utf8))
    }
}

extension ShowCase: CustomTestStringConvertible {
    var testDescription: String { "\(template.rawValue): \(name)" }
}

enum ShowSamples {
    /// One valid call per template: what the page draws.
    static let valid: [ShowCase] = [
        ShowCase(name: "two modules and a dependency", template: .graph, data: """
            {"nodes":[{"id":"app","group":"exe"},{"id":"protocol","label":"NatterProtocol"}],
             "edges":[{"from":"app","to":"protocol","label":"imports"}]}
            """),
        ShowCase(name: "a lone node, null optionals", template: .graph, data: """
            {"nodes":[{"id":"a","label":null,"group":null}],"edges":null}
            """),
        ShowCase(name: "two timings over iterations", template: .chart, data: """
            {"kind":"line","x":{"label":"iteration"},"y":{"label":"ms"},
             "series":[{"name":"parse","points":[[0,12],[1,15]]},{"name":"layout","points":[[0,40],[1,38]]}]}
            """),
        ShowCase(name: "bars over categories, null optionals", template: .chart, data: """
            {"kind":"bar","x":null,"y":{"label":null},
             "series":[{"name":"count","points":[["parse",12],["layout",40]]}]}
            """),
        ShowCase(name: "a trace in milliseconds, with lanes and an instant", template: .timeline, data: """
            {"unit":"ms","events":[{"label":"listen","start":0,"end":1800,"lane":"mic"},
                                   {"label":"endpoint","start":1800,"lane":"mic"},
                                   {"label":"reply","start":1850,"end":6100,"lane":"agent"}]}
            """),
        ShowCase(name: "a schedule in ISO-8601, with offsets and null optionals", template: .timeline, data: """
            {"unit":null,"events":[{"label":"spike","start":"2026-09-29","end":"2026-09-30T09:00:00Z","lane":null},
                                   {"label":"host","start":"2026-10-03T08:00","end":"2026-10-03T16:20+02:00"},
                                   {"label":"review","start":"2026-10-04T10:00:00.5Z","end":null}]}
            """),
    ]

    private static func graphNodes(_ count: Int) -> String {
        (0..<count).map { #"{"id":"n\#($0)"}"# }.joined(separator: ",")
    }

    /// Calls the rules refuse, each with the words the agent reads.
    static let malformed: [ShowCase] = [
        ShowCase(name: "no nodes key", template: .graph, data: "{}", message: "data.nodes must be an array"),
        ShowCase(name: "nodes is an object", template: .graph, data: #"{"nodes":{}}"#, message: "data.nodes must be an array"),
        ShowCase(name: "an empty node list", template: .graph, data: #"{"nodes":[]}"#, message: "data.nodes is empty"),
        ShowCase(name: "a node that is a string", template: .graph, data: #"{"nodes":["a"]}"#, message: "nodes[0] must be an object"),
        ShowCase(name: "a node without an id", template: .graph, data: #"{"nodes":[{"label":"a"}]}"#,
                 message: "nodes[0].id must be a non-empty string"),
        ShowCase(name: "a numeric id", template: .graph, data: #"{"nodes":[{"id":1}]}"#,
                 message: "nodes[0].id must be a non-empty string"),
        ShowCase(name: "a repeated id", template: .graph, data: #"{"nodes":[{"id":"a"},{"id":"a"}]}"#,
                 message: #"nodes[1].id repeats "a""#),
        ShowCase(name: "a label that is not text", template: .graph, data: #"{"nodes":[{"id":"a","label":7}]}"#,
                 message: "nodes[0].label must be a string"),
        ShowCase(name: "an edge to a node that is not there", template: .graph,
                 data: #"{"nodes":[{"id":"a"}],"edges":[{"from":"a","to":"zzz"}]}"#,
                 message: #"edges[0].to "zzz" is not a node id"#),
        ShowCase(name: "edges that are not a list", template: .graph, data: #"{"nodes":[{"id":"a"}],"edges":"a-b"}"#,
                 message: "data.edges must be an array"),
        ShowCase(name: "201 nodes", template: .graph, data: #"{"nodes":[\#(graphNodes(201))]}"#,
                 message: "data.nodes has 201 entries; the limit is 200"),
        ShowCase(name: "801 edges", template: .graph, data: """
            {"nodes":[{"id":"a"}],"edges":[\(Array(repeating: #"{"from":"a","to":"a"}"#, count: 801).joined(separator: ","))]}
            """, message: "data.edges has 801 entries; the limit is 800"),
        ShowCase(name: "no series key", template: .chart, data: "{}", message: "data.series must be an array"),
        ShowCase(name: "an empty series list", template: .chart, data: #"{"series":[]}"#, message: "data.series is empty"),
        ShowCase(name: "an unknown kind", template: .chart, data: #"{"kind":"pie","series":[{"name":"a","points":[[1,1]]}]}"#,
                 message: #"data.kind must be "line" or "bar""#),
        ShowCase(name: "an axis that is a string", template: .chart, data: #"{"x":"time","series":[{"name":"a","points":[[1,1]]}]}"#,
                 message: "data.x must be an object"),
        ShowCase(name: "a series without a name", template: .chart, data: #"{"series":[{"points":[[1,1]]}]}"#,
                 message: "series[0].name must be a non-empty string"),
        ShowCase(name: "a repeated series name", template: .chart,
                 data: #"{"series":[{"name":"a","points":[[1,1]]},{"name":"a","points":[[1,1]]}]}"#, message: #"series[1].name repeats "a""#),
        ShowCase(name: "points that are a string", template: .chart, data: #"{"series":[{"name":"a","points":"1,2"}]}"#,
                 message: "series[0].points must be an array"),
        ShowCase(name: "a point that is not a pair", template: .chart, data: #"{"series":[{"name":"a","points":[[1,2,3]]}]}"#,
                 message: "series[0].points[0] must be [x, y]"),
        ShowCase(name: "a y that is text", template: .chart, data: #"{"series":[{"name":"a","points":[[1,"2"]]}]}"#,
                 message: "series[0].points[0][1] must be a number"),
        ShowCase(name: "numbers and categories mixed on x", template: .chart,
                 data: #"{"series":[{"name":"a","points":[[1,1],["b",2]]}]}"#,
                 message: "series[0].points[1][0] must be a number, like the first x"),
        ShowCase(name: "a category repeated in a series", template: .chart,
                 data: #"{"series":[{"name":"a","points":[["x",1],["x",2]]}]}"#, message: #"series[0] repeats the x value "x""#),
        ShowCase(name: "nine series", template: .chart, data: #"{"series":[\#(chartSeries(9))]}"#,
                 message: "data.series has 9 entries; the limit is 8"),
        ShowCase(name: "1001 points in one series", template: .chart, data: """
            {"series":[{"name":"a","points":[\((0..<1001).map { "[\($0),1]" }.joined(separator: ","))]}]}
            """, message: "series[0].points has 1001 entries; the limit is 1000"),
        ShowCase(name: "no events key", template: .timeline, data: "{}", message: "data.events must be an array"),
        ShowCase(name: "an empty event list", template: .timeline, data: #"{"events":[]}"#, message: "data.events is empty"),
        ShowCase(name: "a unit that is a number", template: .timeline, data: #"{"unit":5,"events":[{"label":"a","start":1}]}"#,
                 message: "data.unit must be a string"),
        ShowCase(name: "an event without a label", template: .timeline, data: #"{"events":[{"start":1}]}"#,
                 message: "events[0].label must be a string"),
        ShowCase(name: "a lane that is a number", template: .timeline, data: #"{"events":[{"label":"a","start":1,"lane":2}]}"#,
                 message: "events[0].lane must be a string"),
        ShowCase(name: "no start", template: .timeline, data: #"{"events":[{"label":"a"}]}"#,
                 message: "events[0].start must be a number or an ISO-8601 string"),
        ShowCase(name: "a start that is not a time", template: .timeline, data: #"{"events":[{"label":"a","start":"soon"}]}"#,
                 message: "events[0].start is not an ISO-8601 time"),
        ShowCase(name: "a date that does not exist", template: .timeline, data: #"{"events":[{"label":"a","start":"2026-02-30"}]}"#,
                 message: "events[0].start is not an ISO-8601 time"),
        ShowCase(name: "an end before its start", template: .timeline, data: #"{"events":[{"label":"a","start":5,"end":4}]}"#,
                 message: "events[0].end is before its start"),
        ShowCase(name: "numbers and ISO strings mixed", template: .timeline,
                 data: #"{"events":[{"label":"a","start":1},{"label":"b","start":"2026-10-03"}]}"#,
                 message: "events[1].start must be a number, like the first time"),
        ShowCase(name: "1001 events", template: .timeline, data: #"{"events":[\#(timelineEvents(1001))]}"#,
                 message: "data.events has 1001 entries; the limit is 1000"),
    ]

    private static func chartSeries(_ count: Int) -> String {
        (0..<count).map { #"{"name":"s\#($0)","points":[[1,1]]}"# }.joined(separator: ",")
    }

    private static func timelineEvents(_ count: Int) -> String {
        (0..<count).map { #"{"label":"e","start":\#($0)}"# }.joined(separator: ",")
    }

    /// Calls of the right shape and too many bytes: one long text, so no count
    /// limit is what refuses them.
    static let oversized: [ShowCase] = [
        ShowCase(name: "one node with a 240 KiB label", template: .graph, data: """
            {"nodes":[{"id":"a","label":"\(String(repeating: "x", count: DisplayLimits.maxShowDataBytes))"}]}
            """, message: "the limit is 245760 bytes"),
        ShowCase(name: "one point with a 240 KiB category", template: .chart, data: """
            {"series":[{"name":"a","points":[["\(String(repeating: "x", count: DisplayLimits.maxShowDataBytes))",1]]}]}
            """, message: "the limit is 245760 bytes"),
        ShowCase(name: "one event with a 240 KiB label", template: .timeline, data: """
            {"events":[{"label":"\(String(repeating: "x", count: DisplayLimits.maxShowDataBytes))","start":0}]}
            """, message: "the limit is 245760 bytes"),
    ]
}
