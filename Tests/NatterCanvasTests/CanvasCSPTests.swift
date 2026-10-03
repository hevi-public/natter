import Foundation
import NatterCanvas
import NatterProtocol
import Testing

/// ADR 0019 item 2(c): the CSP response header is honoured, and a `<meta>`
/// policy can only tighten it (spike check 1, 2026-09-29).
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct CanvasCSPTests {
    /// An inline script, an inline handler, a kit script, and a `data:` image.
    static func page(meta: String? = nil) -> String {
        let metaTag = meta.map { #"<meta http-equiv="Content-Security-Policy" content="\#($0)">"# } ?? ""
        return """
        <!doctype html><html><head><meta charset="utf-8">\(metaTag)
        <script>document.documentElement.dataset.inline = 'ran';</script>
        <script src="\(CanvasTest.selftestScript)"></script>
        </head><body><main id="out"></main>
        <img id="data" src="\(CanvasTest.pngDataURI)">
        <img id="handler" src="natter-canvas://app/kit/missing.png" onerror="document.documentElement.dataset.handler = 'ran'">
        </body></html>
        """
    }

    /// What ran and what loaded, read from the page world after `didFinish`
    /// (the load event waits for both images).
    static func observe(_ panel: CanvasPanel) async throws -> JSONValue {
        try await panel.evaluate("""
            const d = document.documentElement.dataset;
            return {inline: d.inline || null, handler: d.handler || null, kit: d.kitScript || null,
                    dataImage: document.getElementById('data').naturalWidth};
            """)
    }

    static func expected(inline: Bool = false, kit: Bool = true, dataImage: Bool) -> JSONValue {
        .object([
            "inline": inline ? .string("ran") : .null, "handler": .null,
            "kit": kit ? .string("ran") : .null, "dataImage": .number(dataImage ? 1 : 0),
        ])
    }

    @Test("the header blocks inline script and inline handlers, runs kit script, loads data: images", .tags(.security))
    func headerAlone() async throws {
        let panel = try await CanvasTest.panel(showing: Self.page())
        defer { panel.close() }
        #expect(try await Self.observe(panel) == Self.expected(dataImage: true))
    }

    @Test("a stricter <meta> policy tightens the header", .tags(.security))
    func stricterMetaTightens() async throws {
        let panel = try await CanvasTest.panel(showing: Self.page(meta: "img-src 'none'"))
        defer { panel.close() }
        #expect(try await Self.observe(panel) == Self.expected(dataImage: false))
    }

    @Test("a looser <meta> policy does not loosen the header", .tags(.security))
    func looserMetaDoesNotLoosen() async throws {
        let panel = try await CanvasTest.panel(showing: Self.page(meta: "script-src 'unsafe-inline' natter-canvas:; img-src *"))
        defer { panel.close() }
        #expect(try await Self.observe(panel) == Self.expected(dataImage: true))
    }
}
