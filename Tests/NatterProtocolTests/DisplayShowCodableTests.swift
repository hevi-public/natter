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
