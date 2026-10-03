import Foundation
import NatterCanvas
import NatterProtocol
import Testing

/// natter → page: `callAsyncJavaScript` with JSON arguments only (ADR 0019
/// item 2(h)), and the template page contract (`render`/`step`).
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct CanvasPageContractTests {
    /// Markup, quoting, unicode and number edge cases, all below 2^53.
    static let payload = JSONValue.object([
        "s": .string("quote \" apostrophe ' backtick ` backslash \\ </script><script>alert(1)</script> ${x}"),
        "u": .string("café ☃ 日本語 𝄞 😀 \u{2028}\u{2029} tab\tnewline\ncr\r nul\u{0}end"),
        "n": .array([.number(0), .number(-1), .number(3.5), .number(1e21), .number(1e-7), .number(9_007_199_254_740_991)]),
        "b": .array([.bool(true), .bool(false)]),
        "z": .null,
        "empty": .object(["object": .object([:]), "array": .array([]), "string": .string("")]),
        "nested": .object(["a": .object(["b": .array([.object(["c": .string("deep")])])])]),
    ])

    @Test("a nested JSON payload round-trips unchanged, as an object and as a JSON string", .tags(.security))
    func payloadRoundTrips() async throws {
        let panel = try await CanvasTest.selftestPanel()
        defer { panel.close() }
        let echoed = try await panel.evaluate("return data;", arguments: ["data": Self.payload])
        #expect(echoed == Self.payload)
        let text = try await panel.evaluate("return JSON.stringify(data);", arguments: ["data": Self.payload])
        guard case .string(let json) = text else {
            Issue.record("expected a string, got \(text)")
            return
        }
        #expect(try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)) == Self.payload)
    }

    @Test("render puts markup in the data on the page as inert text", .tags(.security))
    func renderIsText() async throws {
        let panel = try await CanvasTest.selftestPanel()
        defer { panel.close() }
        let markup = "<script>document.documentElement.dataset.injected = 1</script><img src=x onerror=alert(1)>"
        let result = try await panel.render(.string(markup))
        #expect(result == .object(["children": .number(0), "text": .string(markup)]))
        #expect(await CanvasTest.until { panel.statuses.last == CanvasStatus(kind: .rendered) })
        #expect(try await panel.evaluate("return document.scripts.length;") == .number(1))
    }

    @Test("render refuses data above the template's limit before it reaches the page")
    func renderEnforcesLimit() async throws {
        let panel = try await CanvasTest.selftestPanel()
        defer { panel.close() }
        let big = JSONValue.string(String(repeating: "x", count: CanvasTemplate.selftest.maxDataBytes))
        await #expect(throws: CanvasError.dataTooLarge(bytes: CanvasTemplate.selftest.maxDataBytes + 2,
                                                         limit: CanvasTemplate.selftest.maxDataBytes)) {
            try await panel.render(big)
        }
    }

    @Test("step reaches the template's step function")
    func stepReachesTemplate() async throws {
        let panel = try await CanvasTest.selftestPanel()
        defer { panel.close() }
        #expect(try await panel.step(.object(["index": .number(2)])) == .object(["step": .object(["index": .number(2)])]))
    }
}
