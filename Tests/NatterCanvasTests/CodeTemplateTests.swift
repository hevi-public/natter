import Foundation
import NatterCanvas
import NatterProtocol
import Testing

/// The `code` template in a real panel (natter#205, 2026-10-03): a file's
/// text renders as inert text with line numbers and highlight.js colouring,
/// a `present` step lights its lines and scrolls the first a quarter down, a
/// notice replaces the content, and malformed data is reported. The
/// arithmetic is `CodeModelTests`' business; this is the DOM around it.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct CodeTemplateTests {
    static func fields(_ value: JSONValue) -> [String: JSONValue] {
        if case .object(let fields) = value { return fields }
        return [:]
    }

    /// Every way a file's content could try to become live markup.
    static let script = "<script>window.__natterPwned = 'script'</script>"
    static let image = "<img src=x onerror=\"window.__natterPwned = 'img'\">"

    @Test("markup in a file's text or path renders as visible, inert text and no script runs", .tags(.security))
    func markupIsInert() async throws {
        let panel = try await CanvasTest.templatePanel(.code)
        defer { panel.close() }
        let hostile = Self.script + "\n" + Self.image + "\n"
        // Plain text, then a language highlight.js parses (HTML), then Swift.
        for path in ["notes\(Self.image).txt", "page.html", "View.swift"] {
            _ = try await panel.render(.object([
                "path": .string("dir/\(Self.script)\(Self.image)/\(path)"), "text": .string(hostile + "let x = \"\(Self.image)\"\n"),
                "lines": .string("1-2"),
            ]))
            _ = try await panel.step(.object(["lines": .string("2")]))
            let seen = Self.fields(try await panel.evaluate("""
                await new Promise((resolve) => setTimeout(resolve, 100));
                const all = Array.from(document.body.querySelectorAll('*'));
                return {
                  pwned: typeof window.__natterPwned,
                  live: document.body.querySelectorAll('script, img, iframe, object, embed, style, link').length,
                  handlers: all.filter((el) => Array.from(el.attributes).some((a) => a.name.startsWith('on'))).length,
                  rows: document.getElementById('rows').textContent,
                  header: document.getElementById('header').textContent,
                };
                """))
            #expect(seen["pwned"] == .string("undefined"), "\(path)")
            #expect(seen["live"] == .number(0), "\(path)")
            #expect(seen["handlers"] == .number(0), "\(path)")
            for key in ["rows", "header"] {
                guard case .string(let text)? = seen[key] else { Issue.record("no \(key) text"); continue }
                #expect(text.contains("<script>window.__natterPwned"), "\(path): \(key) shows the script tag as text")
                #expect(text.contains("<img src=x onerror="), "\(path): \(key) shows the img tag as text")
            }
        }
        #expect(panel.statuses.last == CanvasStatus(kind: .rendered))
    }

    /// `count` lines, "line 1" … "line N", as Swift.
    static func source(_ count: Int) -> String {
        (1...count).map { "let line\($0) = \"line \($0)\"" }.joined(separator: "\n") + "\n"
    }

    @Test("lines render numbered and coloured, and a step lights its range and scrolls the first of it a quarter down")
    func stepHighlightsAndScrolls() async throws {
        let panel = try await CanvasTest.templatePanel(.code)
        defer { panel.close() }
        let rendered = Self.fields(try await panel.render(.object([
            "path": .string("Sources/Long.swift"), "text": .string(Self.source(2000)),
        ])))
        #expect(rendered["lines"] == .number(2000))
        #expect(rendered["language"] == .string("swift"))
        #expect(rendered["highlighted"] == .number(0))
        let step = Self.fields(try await panel.step(.object(["lines": .string("1200-1202")])))
        #expect(step["highlighted"] == .number(3))
        #expect(step["scrollRow"] == .number(1199))
        let seen = Self.fields(try await panel.evaluate("""
            const body = document.getElementById('body');
            const lit = Array.from(document.querySelectorAll('#rows .row.lit'));
            return {
              scrollTop: body.scrollTop,
              expected: natterCodeModel.scrollTopFor(1199, 18, body.clientHeight),
              lit: lit.map((row) => row.querySelector('.number').textContent),
              coloured: document.querySelectorAll('#rows .hljs-keyword').length > 0,
              name: document.getElementById('name').textContent,
            };
            """))
        #expect(seen["lit"] == .array(["1200", "1201", "1202"].map(JSONValue.string)))
        #expect(seen["scrollTop"] == seen["expected"])
        if case .number(let top)? = seen["scrollTop"] { #expect(top > 20_000, "scrolled down to line 1200") }
        #expect(seen["coloured"] == .bool(true))
        #expect(seen["name"] == .string("Long.swift"))
        let cleared = Self.fields(try await panel.step(.object([:])))
        #expect(cleared["highlighted"] == .number(0))
    }

    @Test("a step before the first render, or lines in the data, light their range when it renders")
    func stepBeforeRenderAndInitialLines() async throws {
        let panel = try await CanvasTest.templatePanel(.code)
        defer { panel.close() }
        let early = Self.fields(try await panel.step(.object(["lines": .string("900")])))
        #expect(early["pending"] == .bool(true))
        let rendered = Self.fields(try await panel.render(.object([
            "path": .string("a.swift"), "text": .string(Self.source(1000)),
        ])))
        #expect(rendered["scrollRow"] == .number(899))
        let withLines = Self.fields(try await panel.render(.object([
            "path": .string("a.swift"), "text": .string(Self.source(1000)), "lines": .string("10-11"),
        ])))
        #expect(withLines["highlighted"] == .number(2))
    }

    @Test("a notice replaces the content, and data without a path or text is reported as an error")
    func noticeAndMalformed() async throws {
        let panel = try await CanvasTest.templatePanel(.code)
        defer { panel.close() }
        _ = try await panel.render(.object(["path": .string("big.bin"), "notice": .string("Too large to show.")]))
        let seen = Self.fields(try await panel.evaluate("""
            return {message: document.getElementById('message').textContent,
                    hidden: document.getElementById('message').hidden,
                    rows: document.querySelectorAll('#rows .row').length};
            """))
        #expect(seen["message"] == .string("Too large to show."))
        #expect(seen["hidden"] == .bool(false))
        #expect(seen["rows"] == .number(0))
        for bad: JSONValue in [.object(["text": .string("x")]), .object(["path": .string("a")]), .string("x")] {
            await #expect(throws: CanvasEvaluationError.self) { try await panel.render(bad) }
        }
        #expect(panel.statuses.contains { $0.kind == .error })
    }
}
