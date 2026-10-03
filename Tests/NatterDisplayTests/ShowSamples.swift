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
    ]

    /// Calls of the right shape and too many bytes: one long text, so no count
    /// limit is what refuses them.
    static let oversized: [ShowCase] = [
        ShowCase(name: "one node with a 240 KiB label", template: .graph, data: """
            {"nodes":[{"id":"a","label":"\(String(repeating: "x", count: DisplayLimits.maxShowDataBytes))"}]}
            """, message: "the limit is 245760 bytes"),
    ]
}
