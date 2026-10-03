import Foundation
import NatterCanvas
import Testing

/// A source-level guard for the d3 templates (natter#215, 2026-10-03). The
/// behavioural tests (`markupIsInert` per template) prove what the pages do
/// with hostile data today; this one fails the moment a template's source
/// reaches for something ADR 0019 item 3 rules out, before any data is
/// involved: agent data is text and attributes only (d3 `.text()` and
/// `.attr()`), nothing needs a timer or a frame (a hidden page gets no
/// `requestAnimationFrame`), and the page has no network and no `eval`
/// (`d3.min.js` carries d3-dsv's parsers, which use `new Function` and throw
/// under the canvas CSP, so a template must not call them; its loaders need
/// the network, which is closed).
@Suite(.timeLimit(.minutes(1)))
struct D3TemplateHygieneTests {
    /// What a d3 template must not contain, each with the reason.
    static let forbidden: [(pattern: String, why: String)] = [
        (#"\.html\s*\("#, "agent data is text: .text() and .attr(), never .html()"),
        (#"\binnerHTML\b"#, "agent data is text, never markup"),
        (#"\bouterHTML\b"#, "agent data is text, never markup"),
        (#"\binsertAdjacentHTML\b"#, "agent data is text, never markup"),
        (#"\bdocument\.write"#, "agent data is text, never markup"),
        (#"\bDOMParser\b"#, "no template parses markup"),
        (#"\bcreateContextualFragment\b"#, "no template parses markup"),
        (#"\beval\s*\("#, "the CSP has no 'unsafe-eval'"),
        (#"\bnew\s+Function\b"#, "the CSP has no 'unsafe-eval'"),
        (#"\bFunction\s*\("#, "the CSP has no 'unsafe-eval'"),
        (#"\bimport\s*\("#, "kit code is loaded by the page, not by itself"),
        (#"\bfetch\s*\("#, "the page has no network (connect-src is 'none')"),
        (#"\bXMLHttpRequest\b"#, "the page has no network"),
        (#"\bWebSocket\b"#, "the page has no network"),
        (#"\bEventSource\b"#, "the page has no network"),
        (#"\bsendBeacon\b"#, "the page has no network"),
        (#"\blocalStorage\b"#, "a panel keeps nothing (ADR 0019 item 2(d))"),
        (#"\bsessionStorage\b"#, "a panel keeps nothing"),
        (#"\bindexedDB\b"#, "a panel keeps nothing"),
        (#"\bdocument\.cookie\b"#, "a panel keeps nothing"),
        (#"\bwindow\.open\b"#, "a panel opens nothing"),
        (#"\blocation\b"#, "a panel navigates nowhere (ADR 0019 item 2(e))"),
        (#"\bwebkit\b"#, "the bridge belongs to natter's relay, never to a template"),
        (#"\brequestAnimationFrame\b"#, "a hidden page gets no animation frames"),
        (#"\bsetTimeout\b"#, "a template owns no timer"),
        (#"\bsetInterval\b"#, "a template owns no timer"),
        (#"\.transition\s*\("#, "d3 transitions run on timers and frames"),
        (#"\bd3\.(timer|timeout|interval)\b"#, "a template owns no timer"),
        (#"\bd3\.(csv|tsv|dsv)\b"#, "d3's loaders need the network"),
        (#"\b(csvParse|tsvParse|dsvFormat|csvParseRows|tsvParseRows|autoType)\b"#, "d3-dsv uses new Function, which the CSP refuses"),
        (#"\bd3\.(json|text|xml|html|image|blob|buffer|svg)\s*\("#, "d3's loaders need the network"),
    ]

    /// Every script the three d3 templates own, and the two they share.
    static func files() throws -> [String] {
        let root = DisplayKit.bundled().root
        var found = ["canvas-logic.js", "canvas-page.js"]
        for template in ["graph", "chart", "timeline"] {
            let directory = root.appendingPathComponent("templates/\(template)")
            let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            found += names.filter { $0.hasSuffix(".js") }.sorted().map { "templates/\(template)/\($0)" }
        }
        return found
    }

    /// The code with its comments removed, so a rule in a comment's prose is not mistaken for a use.
    static func code(_ source: String) -> String {
        var text = source
        for pattern in [#"/\*[\s\S]*?\*/"#, #"(?m)//.*$"#] {
            text = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        return text
    }

    @Test("every script the d3 templates own is found, and a template without one is a template that moved")
    func filesAreFound() throws {
        let files = try Self.files()
        for template in ["graph", "chart", "timeline"] {
            #expect(files.contains("templates/\(template)/\(template).js"), "\(template).js")
            #expect(files.contains("templates/\(template)/\(template)-logic.js"), "\(template)-logic.js")
        }
        #expect(files.count == 8)
    }

    @Test("no d3 template reaches for markup, a timer, a frame, eval, the network, storage, navigation or d3's loaders and parsers",
          .tags(.security))
    func sourceUsesNothingForbidden() throws {
        let root = DisplayKit.bundled().root
        for file in try Self.files() {
            let source = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            let code = Self.code(source)
            for (pattern, why) in Self.forbidden {
                let found = code.range(of: pattern, options: .regularExpression)
                #expect(found == nil, "\(file) uses \(pattern): \(why)")
            }
        }
    }

    @Test("the scan reads code, not comments, and does find what it is looking for")
    func scanWorks() {
        let sample = "// .html( in a comment\n/* eval( too */\nconst x = d3.select(a).html(b);"
        let code = Self.code(sample)
        #expect(code.range(of: #"\.html\s*\("#, options: .regularExpression) != nil)
        #expect(code.range(of: #"\beval\s*\("#, options: .regularExpression) == nil)
        #expect(Self.forbidden.count > 25)
    }
}
