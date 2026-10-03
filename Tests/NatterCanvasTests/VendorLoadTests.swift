import Foundation
import NatterCanvas
import Testing

/// The vendored libraries load as kit `<script src>` under the canvas CSP
/// (no `'unsafe-eval'`) and work offline. A smoke test for the templates
/// that will use them (natter#206 markdown, #205 code, #215 d3).
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct VendorLoadTests {
    static let page = """
    <!doctype html><html><head><meta charset="utf-8">
    <link rel="stylesheet" href="natter-canvas://app/kit/vendor/highlight.js/github.min.css">
    <script src="natter-canvas://app/kit/vendor/markdown-it/markdown-it.min.js"></script>
    <script src="natter-canvas://app/kit/vendor/highlight.js/highlight.min.js"></script>
    <script src="natter-canvas://app/kit/vendor/d3/d3.min.js"></script>
    </head><body></body></html>
    """

    @Test("markdown-it, highlight.js and d3 load and run under the canvas CSP")
    func librariesLoad() async throws {
        let panel = try await CanvasTest.panel(showing: Self.page)
        defer { panel.close() }
        let seen = try await panel.evaluate("""
            const md = markdownit({html: false});
            return {
              markdown: md.render('**b** <script>x</script>'),
              swift: hljs.getLanguage('swift') !== undefined && hljs.getLanguage('diff') !== undefined,
              d3: d3.select('body').append('svg').attr('width', 10).node().getAttribute('width'),
              styles: document.styleSheets.length,
            };
            """)
        #expect(seen == .object([
            "markdown": .string("<p><strong>b</strong> &lt;script&gt;x&lt;/script&gt;</p>\n"),
            "swift": .bool(true), "d3": .string("10"), "styles": .number(1),
        ]))
    }
}
