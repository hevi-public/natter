import Foundation
import NatterProtocol
import Testing

/// `JSONValue`: the one JSON type on the display wire and the canvas bridge
/// (moved here from NatterCanvas's `CanvasJSON`, natter#206 phase B).
struct JSONValueTests {
    @Test("Codable round trip keeps bools, numbers and nesting apart")
    func codableRoundTrip() throws {
        let value = JSONValue.object([
            "b": .bool(true), "n": .number(1), "s": .string("1"), "z": .null,
            "a": .array([.bool(false), .number(0), .object([:])]),
        ])
        let decoded = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
        #expect(decoded == value)
    }

    @Test("a non-finite number has no encoded size, so no template accepts it")
    func nonFiniteIsRefused() {
        #expect(throws: (any Error).self) { try JSONValue.number(.nan).encodedByteCount() }
        #expect(throws: (any Error).self) { try JSONValue.array([.number(.infinity)]).encodedByteCount() }
    }

    @Test("JSONSerialization's output converts, keeping a JSON true apart from the number 1")
    func foundationBridging() throws {
        let parsed = try JSONSerialization.jsonObject(with: Data(#"{"t":true,"one":1,"s":"x","n":null,"a":[1.5]}"#.utf8))
        #expect(JSONValue(foundation: parsed) == .object([
            "t": .bool(true), "one": .number(1), "s": .string("x"), "n": .null, "a": .array([.number(1.5)]),
        ]))
        #expect(JSONValue(foundation: Date()) == nil, "not JSON")
    }
}

/// `DisplayCommand.show` and `showElided` (natter#206 phase B, 2026-10-03):
/// pinned wire forms, like `DisplayCommandLinesCodableTests` for `showDiff`.
struct DisplayShowCodableTests {
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    static let cases: [(DisplayCommand, String)] = [
        (.show(template: .markdown, data: .object(["markdown": .string("# Hi")]), title: "Notes"),
         ##"{"show":{"data":{"markdown":"# Hi"},"template":"markdown","title":"Notes"}}"##),
        (.show(template: .markdown, data: .object(["markdown": .string("x")])),
         #"{"show":{"data":{"markdown":"x"},"template":"markdown"}}"#),
        // natter#215: a d3 template's name is its wire form, and its data is the agent's JSON, key for key.
        (.show(template: .graph, data: .object([
            "nodes": .array([.object(["id": .string("a")]), .object(["id": .string("b"), "group": .string("g")])]),
            "edges": .array([.object(["from": .string("a"), "to": .string("b")])]),
        ]), title: "Modules"),
         ##"{"show":{"data":{"edges":[{"from":"a","to":"b"}],"nodes":[{"id":"a"},{"group":"g","id":"b"}]},"template":"graph","title":"Modules"}}"##),
        (.show(template: .chart, data: .object([
            "kind": .string("bar"),
            "series": .array([.object(["name": .string("n"), "points": .array([.array([.string("a"), .number(1)])])])]),
        ])),
         ##"{"show":{"data":{"kind":"bar","series":[{"name":"n","points":[["a",1]]}]},"template":"chart"}}"##),
        (.show(template: .timeline, data: .object([
            "events": .array([.object(["label": .string("listen"), "start": .number(0), "end": .number(1800)])]),
        ]), title: "Trace"),
         ##"{"show":{"data":{"events":[{"end":1800,"label":"listen","start":0}]},"template":"timeline","title":"Trace"}}"##),
        (.showElided(template: .graph), #"{"showElided":{"template":"graph"}}"#),
        (.showElided(template: .markdown, title: "Notes"),
         #"{"showElided":{"template":"markdown","title":"Notes"}}"#),
        (.showElided(template: .markdown),
         #"{"showElided":{"template":"markdown"}}"#),
    ]

    @Test("show and showElided encode to their pinned JSON and round-trip", arguments: 0..<cases.count)
    func pinnedForms(_ index: Int) throws {
        let (command, json) = Self.cases[index]
        #expect(String(decoding: try Self.encoder.encode(command), as: UTF8.self) == json)
        #expect(try JSONDecoder().decode(DisplayCommand.self, from: Data(json.utf8)) == command)
    }

    @Test("a show inside ServerMessage.display carries its panel as a bare string")
    func insideServerMessage() throws {
        let message = ServerMessage.display(
            PanelID(rawValue: "notes"), .show(template: .markdown, data: .object(["markdown": .string("x")])))
        let json = String(decoding: try Self.encoder.encode(message), as: UTF8.self)
        #expect(json == #"{"display":{"_0":"notes","_1":{"show":{"data":{"markdown":"x"},"template":"markdown"}}}}"#)
        #expect(try JSONDecoder().decode(ServerMessage.self, from: Data(json.utf8)) == message)
    }

    @Test("an unknown template does not decode")
    func unknownTemplateDoesNotDecode() {
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(
                DisplayCommand.self, from: Data(#"{"show":{"data":{},"template":"html"}}"#.utf8))
        }
    }
}

/// The canvas panel-name rule `show` and NatterCanvas's document names share.
struct PanelIDCanvasNameTests {
    @Test("names drawn from the alphabet are canvas panels",
          arguments: ["notes", "a", "panel-0f3a9c21", "v1.2_draft", String(repeating: "x", count: 64)])
    func valid(_ name: String) {
        #expect(PanelID(rawValue: name).isCanvasPanel)
    }

    @Test("anything else is not, and neither is the Workspace tab's id",
          arguments: ["", ".hidden", "a/b", "../x", "a b", "café", "x%2F", String(repeating: "x", count: 65), "changes"])
    func invalid(_ name: String) {
        #expect(!PanelID(rawValue: name).isCanvasPanel)
    }

    @Test("a minted id is a valid canvas panel, and two are distinct")
    func minted() {
        let first = PanelID.mintCanvas()
        #expect(first.isCanvasPanel)
        #expect(first != PanelID.mintCanvas())
    }
}
