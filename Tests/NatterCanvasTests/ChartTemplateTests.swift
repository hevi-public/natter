import Foundation
import NatterCanvas
import NatterProtocol
import Testing

/// The `chart` template in a real page (ADR 0019 item 3, natter#215): agent
/// markup in series names, categories and axis titles is inert text, a step
/// highlights the series it names in the plot, the legend and the table, bad
/// data is an `error` status and never a crash, and the same data draws the
/// same way every time.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChartTemplateTests {
    /// Three lines over x = 0, 1, 2.
    static let lines = JSONValue.object([
        "x": .object(["label": "step"]), "y": .object(["label": "ms"]),
        "series": .array(["parse", "layout", "render"].enumerated().map { at, name in
            .object(["name": .string(name), "points": .array((0..<3).map { .array([.number(Double($0)), .number(Double(10 * (at + 1) + $0))]) })])
        }),
    ])

    static let bars = JSONValue.object([
        "kind": "bar",
        "series": .array([
            .object(["name": "a", "points": .array([.array(["x", 5]), .array(["y", 0]), .array(["z", -3])])]),
            .object(["name": "b", "points": .array([.array(["x", 2]), .array(["z", 8])])]),
        ]),
    ])

    /// The values of `attribute` on the elements matching `selector`.
    static func attributes(_ panel: CanvasPanel, _ selector: String, _ attribute: String) async throws -> [String] {
        let found = try await panel.evaluate(
            "return Array.from(document.querySelectorAll(selector), (el) => el.getAttribute(attribute));",
            arguments: ["selector": .string(selector), "attribute": .string(attribute)])
        return found.array?.compactMap(\.string) ?? []
    }

    static func tagCounts(_ panel: CanvasPanel) async throws -> JSONValue {
        try await panel.evaluate("""
            const counts = {};
            for (const el of document.querySelectorAll('#stage *')) { counts[el.tagName] = (counts[el.tagName] ?? 0) + 1; }
            return counts;
            """)
    }

    // MARK: - security

    /// Markup in every place the agent's text goes, as a bar chart and as a
    /// line chart. Each text sink is cut to what fits, so payloads are short
    /// enough to arrive whole: markup cut mid-tag is harmless even where it is
    /// wrongly parsed, and would let a broken sink pass.
    static func hostile(kind: String) -> JSONValue {
        let name1 = "<iframe src=x></iframe>", name2 = "</title><script>__x=5</script>"
        let category1 = "<svg onload=__x=3>", category2 = #"q" onmouseover="__x=4" x=""#, category3 = "<a href=javascript:__x=6>x</a>"
        func point(_ at: Int, _ category: String, _ y: Double) -> JSONValue {
            kind == "bar" ? .array([.string(category), .number(y)]) : .array([.number(Double(at)), .number(y)])
        }
        return .object([
            "kind": .string(kind),
            "x": .object(["label": "<img src=x onerror=__x=1>"]), "y": .object(["label": "<script>__x=2</script>"]),
            "series": .array([
                .object(["name": .string(name1), "points": .array([point(0, category1, 1), point(1, category2, 2)])]),
                .object(["name": .string(name2), "points": .array([point(0, category1, 3), point(1, category3, 4)])]),
            ]),
        ])
    }

    /// The same shape with plain text everywhere: what the page draws when
    /// nothing is markup, to compare the elements against.
    static func benign(kind: String) -> JSONValue {
        func point(_ at: Int, _ category: String, _ y: Double) -> JSONValue {
            kind == "bar" ? .array([.string(category), .number(y)]) : .array([.number(Double(at)), .number(y)])
        }
        return .object([
            "kind": .string(kind), "x": .object(["label": "x axis"]), "y": .object(["label": "y axis"]),
            "series": .array([
                .object(["name": "one", "points": .array([point(0, "c1", 1), point(1, "c2", 2)])]),
                .object(["name": "two", "points": .array([point(0, "c1", 3), point(1, "c3", 4)])]),
            ]),
        ])
    }

    @Test("markup in series names, categories and axis titles renders as visible, inert text and no script runs", .tags(.security),
          arguments: ["bar", "line"])
    func markupIsInert(_ kind: String) async throws {
        let panel = try await CanvasTest.templatePanel(.chart)
        defer { panel.close() }
        _ = try await panel.render(Self.benign(kind: kind))
        let expected = try await Self.tagCounts(panel)

        _ = try await panel.render(Self.hostile(kind: kind))
        _ = try await panel.evaluate("""
            for (const el of document.querySelectorAll('#stage *')) { el.dispatchEvent(new MouseEvent('click', {bubbles: true})); }
            await new Promise((resolve) => setTimeout(resolve, 200));
            return null;
            """)
        let seen = try await panel.evaluate("""
            const root = document.getElementById('stage');
            const all = Array.from(root.querySelectorAll('*'));
            return {
              pwned: typeof window.__x,
              live: root.querySelectorAll('script, iframe, img, image, object, embed, foreignObject, a, form, input, link, style, base, meta').length,
              handlers: all.filter((el) => Array.from(el.attributes).some((a) => a.name.startsWith('on'))).length,
              links: all.filter((el) => el.hasAttribute('href') || el.hasAttribute('src') || el.hasAttribute('xlink:href')).length,
              names: Array.from(root.querySelectorAll('[data-series]'), (el) => el.getAttribute('data-series')),
              visible: Array.from(root.querySelectorAll('text, .legend li, th, td'), (el) => el.textContent),
              tips: Array.from(root.querySelectorAll('.readout .name'), (el) => el.textContent),
            };
            """)
        #expect(seen["pwned"] == "undefined")
        #expect(seen["live"] == 0)
        #expect(seen["handlers"] == 0)
        #expect(seen["links"] == 0)
        #expect(try await Self.tagCounts(panel) == expected, "the same elements as the plain-text twin: none came out of the markup")
        let names = (seen["names"]?.array ?? []).compactMap(\.string)
        #expect(names.contains("<iframe src=x></iframe>") && names.contains("</title><script>__x=5</script>"),
                "a series name is one attribute value, whole")
        let visible = (seen["visible"]?.array ?? []).compactMap(\.string)
        for fragment in ["<img src=x onerror=__x=1>", "<script>__x=2</script>", "<iframe src=x></iframe>",
                         "</title><script>__x=5</script>"] {
            #expect(visible.contains { $0.contains(fragment) }, "shown as text: \(fragment)")
        }
        if kind == "bar" {
            for fragment in ["<svg onload=__x=3>", #"q" onmouseover="__x=4" x=""#, "<a href=javascript:__x=6>x</a>"] {
                #expect(visible.contains { $0.contains(fragment) }, "a category shown as text: \(fragment)")
            }
        }
        let tips = (seen["tips"]?.array ?? []).compactMap(\.string)
        #expect(tips.contains { $0 == "</title><script>__x=5</script>" }, "whole in the hover readout")
        #expect(panel.statuses.last == CanvasStatus(kind: .rendered))
    }

    // MARK: - render and step

    @Test("each series is drawn in the colour of its position, with a legend entry, in the plot and in the table")
    func drawsEachSeries() async throws {
        let panel = try await CanvasTest.templatePanel(.chart)
        defer { panel.close() }
        let summary = try await panel.render(Self.lines)
        #expect(summary == .object(["kind": "line", "series": 3, "points": 9]))
        #expect(try await Self.attributes(panel, "g.series", "class") == ["series s1", "series s2", "series s3"])
        #expect(try await Self.attributes(panel, "g.series", "data-series") == ["parse", "layout", "render"])
        #expect(try await Self.attributes(panel, ".legend li", "data-series") == ["parse", "layout", "render"])
        #expect(try await Self.attributes(panel, ".legend li", "class") == ["s1", "s2", "s3"])
        #expect(try await Self.attributes(panel, "th.col", "data-series") == ["parse", "layout", "render"])
        #expect(try await panel.evaluate("return document.querySelectorAll('.series .dot').length;") == 9, "a marker for every point")
        #expect(try await panel.evaluate("return document.querySelectorAll('.series .line').length;") == 3)
        let titles = try await panel.evaluate("return Array.from(document.querySelectorAll('.axis-title'), (t) => t.textContent);")
        #expect(titles == .array(["step", "ms"]))
    }

    @Test("a step highlights the series it names in the plot, the legend and the table, and dims the rest")
    func stepHighlightsASeries() async throws {
        let panel = try await CanvasTest.templatePanel(.chart)
        defer { panel.close() }
        _ = try await panel.render(Self.lines)
        #expect(try await Self.attributes(panel, ".is-highlighted", "data-series").isEmpty, "nothing is highlighted before a step")

        #expect(try await panel.step(.object(["series": "layout"])) == .object(["matched": 1]))
        #expect(try await Self.attributes(panel, "g.series.is-highlighted", "data-series") == ["layout"])
        #expect(try await Self.attributes(panel, "g.series.is-dimmed", "data-series").sorted() == ["parse", "render"])
        #expect(try await Self.attributes(panel, ".legend li.is-highlighted", "data-series") == ["layout"])
        #expect(try await Self.attributes(panel, ".legend li.is-dimmed", "data-series").sorted() == ["parse", "render"])
        #expect(try await Self.attributes(panel, "th.is-highlighted", "data-series") == ["layout"])
        #expect(try await Self.attributes(panel, "td.is-highlighted", "data-series") == ["layout", "layout", "layout"])
        #expect(try await panel.evaluate("return document.getElementById('stage').classList.contains('has-highlight');") == true)

        #expect(try await panel.step(.object(["series": "render"])) == .object(["matched": 1]))
        #expect(try await Self.attributes(panel, "g.series.is-highlighted", "data-series") == ["render"])
        #expect(try await Self.attributes(panel, "g.series.is-dimmed", "data-series").sorted() == ["layout", "parse"])
    }

    @Test("a step that names nothing, or something absent, clears the highlight and never reports an error")
    func stepOnNothingClears() async throws {
        let panel = try await CanvasTest.templatePanel(.chart)
        defer { panel.close() }
        _ = try await panel.render(Self.lines)
        for payload: JSONValue in [.object([:]), .object(["series": "nope"]), .object(["series": .null]), .object(["series": 2]),
                                   .object(["node": "parse"]), .string("parse"), .null, .array([])] {
            _ = try await panel.step(.object(["series": "parse"]))
            #expect(try await panel.step(payload) == .object(["matched": 0]), "\(payload)")
            #expect(try await Self.attributes(panel, ".is-highlighted, .is-dimmed", "class").isEmpty, "\(payload)")
            #expect(try await panel.evaluate("return document.getElementById('stage').classList.contains('has-highlight');") == false)
        }
        #expect(!panel.statuses.contains { $0.kind == .error }, "a step never moves the panel to failed")
        #expect(panel.statuses.last == CanvasStatus(kind: .rendered))
    }

    @Test("the table button swaps the plot for the same numbers as text, and back")
    func tableToggle() async throws {
        let panel = try await CanvasTest.templatePanel(.chart)
        defer { panel.close() }
        _ = try await panel.render(Self.bars)
        let state: StaticString = """
            return {
              plot: document.querySelector('.plot').hasAttribute('hidden'), table: document.querySelector('.table').hasAttribute('hidden'),
              button: document.querySelector('.toggle').textContent, pressed: document.querySelector('.toggle').getAttribute('aria-pressed'),
            };
            """
        #expect(try await panel.evaluate(state) == .object(["plot": false, "table": true, "button": "Table", "pressed": "false"]))
        _ = try await panel.evaluate("document.querySelector('.toggle').click(); return null;")
        #expect(try await panel.evaluate(state) == .object(["plot": true, "table": false, "button": "Chart", "pressed": "true"]))
        let cells = try await panel.evaluate("""
            return Array.from(document.querySelectorAll('.table tr'), (tr) => Array.from(tr.children, (c) => c.textContent));
            """)
        #expect(cells == (try .json(#"[["x","a","b"],["x","5","2"],["y","0",""],["z","-3","8"]]"#)))
        _ = try await panel.evaluate("document.querySelector('.toggle').click(); return null;")
        #expect(try await panel.evaluate(state) == .object(["plot": false, "table": true, "button": "Table", "pressed": "false"]))
    }

    @Test("bars have a rounded data end, none for a zero, and the legend keys them as bars")
    func barsAreDrawn() async throws {
        let panel = try await CanvasTest.templatePanel(.chart)
        defer { panel.close() }
        let summary = try await panel.render(Self.bars)
        #expect(summary == .object(["kind": "bar", "series": 2, "points": 5]))
        let paths = try await Self.attributes(panel, "path.bar", "d")
        #expect(paths.count == 5)
        #expect(paths.filter { $0.isEmpty }.count == 1, "the zero has no bar")
        #expect(paths.filter { !$0.isEmpty }.allSatisfy { $0.hasPrefix("M") && $0.contains("Q") && $0.hasSuffix("Z") })
        #expect(try await Self.attributes(panel, ".legend .key", "class") == ["key bar-key", "key bar-key"])
        let thickest = try await panel.evaluate("""
            return Math.max(...Array.from(document.querySelectorAll('path.bar'), (p) => p.getBBox().width));
            """)
        #expect(try #require(thickest.double) <= 24.5, "no bar is thicker than 24 px")
    }

    @Test("a series with no point at a category leaves a gap in its line")
    func gapsInALine() async throws {
        let panel = try await CanvasTest.templatePanel(.chart)
        defer { panel.close() }
        // The categories are p, q, r, in the order they first appear; a has no q.
        _ = try await panel.render(.object([
            "series": .array([
                .object(["name": "b", "points": .array([.array(["p", 2]), .array(["q", 2]), .array(["r", 2])])]),
                .object(["name": "a", "points": .array([.array(["p", 1]), .array(["r", 3])])]),
            ]),
        ]))
        let paths = try await Self.attributes(panel, "path.line", "d")
        #expect(paths.map { $0.filter { $0 == "M" }.count } == [1, 2], "b is whole; a is cut at q")
    }

    @Test("many categories are thinned to what the axis can label, each cut to its room")
    func categoriesAreThinned() async throws {
        let panel = try await CanvasTest.templatePanel(.chart)
        defer { panel.close() }
        let points = (0..<40).map { JSONValue.array([.string("a long category name number \($0)"), .number(Double($0))]) }
        _ = try await panel.render(.object(["kind": "bar", "series": .array([.object(["name": "a", "points": .array(points)])])]))
        let labels = try await panel.evaluate("return Array.from(document.querySelectorAll('.x-axis .tick text'), (t) => t.textContent);")
        let shown = (labels.array ?? []).compactMap(\.string)
        #expect(shown.count == 10, "every fourth of 40, so at most 12 are labelled: \(shown.count)")
        // The chart is drawn at the page's own width (natter#228), so a tick's
        // room is the drawn plot's width over the ten labels, at 6.5 px a character.
        let plotWidth = try #require(try await panel.evaluate("return Number(document.querySelector('.hit-area').getAttribute('width'));").double)
        let room = Int((plotWidth / 10 / 6.5).rounded(.down))
        #expect((8...14).contains(room), "a plausible plot width: \(plotWidth)")
        #expect(shown.allSatisfy { $0.count <= room }, "each cut to the \(room) characters one tick has room for")
        #expect(shown.first?.hasSuffix("\u{2026}") == true)
    }

    @Test("rendering again replaces the drawing and drops the highlight; the same data draws the same markup")
    func renderReplaces() async throws {
        let panel = try await CanvasTest.templatePanel(.chart)
        defer { panel.close() }
        let markup: StaticString = "return document.querySelector('.plot').innerHTML;"
        _ = try await panel.render(Self.lines)
        let first = try await panel.evaluate(markup)
        _ = try await panel.step(.object(["series": "parse"]))
        _ = try await panel.render(Self.bars)
        #expect(try await Self.attributes(panel, "g.series", "data-series") == ["a", "b"])
        #expect(try await Self.attributes(panel, ".is-highlighted, .is-dimmed", "class").isEmpty)
        _ = try await panel.render(Self.lines)
        #expect(try await panel.evaluate(markup) == first, "the same data, the same markup")
        #expect(first.string?.isEmpty == false)
    }

    // MARK: - its own width, the readout, end labels (natter#228)

    /// The width the chart is drawn at, after the stage is made `width` CSS
    /// pixels wide, once the page has drawn again (or nil if it never did).
    static func redrawn(_ panel: CanvasPanel, stageWidth width: Int) async throws -> Double? {
        let drawn = try await panel.evaluate("""
            const stage = document.getElementById('stage');
            const before = document.querySelector('svg');
            stage.style.width = `${width}px`;
            for (let i = 0; i < 100 && document.querySelector('svg') === before; i++) {
              await new Promise((resolve) => setTimeout(resolve, 20));
            }
            return document.querySelector('svg') === before ? null : Number(document.querySelector('svg').getAttribute('width'));
            """, arguments: ["width": .number(Double(width))])
        return drawn.double
    }

    @Test("the chart is drawn at the page's own width, and again at a new width with its step and its table state kept")
    func drawsAtItsOwnWidth() async throws {
        let panel = try await CanvasTest.templatePanel(.chart)
        defer { panel.close() }
        _ = try await panel.render(Self.lines)
        let first = try await panel.evaluate("""
            const svg = document.querySelector('svg');
            return {width: svg.getAttribute('width'), viewBox: svg.getAttribute('viewBox'), plot: document.querySelector('.plot').clientWidth};
            """)
        #expect(first["width"]?.string.flatMap(Double.init) == first["plot"]?.double, "as wide as the plot box, so text is drawn at its own size")
        #expect(first["viewBox"]?.string?.hasPrefix("0 0 \(first["width"]?.string ?? "?") ") == true, "one viewBox unit is one CSS pixel")

        _ = try await panel.step(.object(["series": "layout"]))
        #expect(try await Self.redrawn(panel, stageWidth: 520) == 480, "a 520 px stage less its 40 px of padding")
        #expect(try await Self.attributes(panel, "g.series.is-highlighted", "data-series") == ["layout"], "the step survives the redraw")
        #expect(try await Self.attributes(panel, ".legend li.is-highlighted", "data-series") == ["layout"])

        _ = try await panel.evaluate("document.querySelector('.toggle').click(); return null;")
        #expect(try await panel.evaluate("""
            document.getElementById('stage').style.width = '700px';
            await new Promise((resolve) => setTimeout(resolve, 300));
            return document.querySelector('.table').hasAttribute('hidden');
            """) == false, "the table, once shown, stays shown")
        #expect(panel.statuses.filter { $0.kind == .rendered }.count == 1, "a redraw is not a render: no second rendered status")
    }

    @Test("hovering the plot shows every series' value at the nearest x, as text; the arrow keys move it; leaving hides it", .tags(.security))
    func hoverReadout() async throws {
        let panel = try await CanvasTest.templatePanel(.chart)
        defer { panel.close() }
        _ = try await panel.render(Self.hostile(kind: "line"))
        let hover: StaticString = """
            const hit = document.querySelector('.hit-area');
            const box = hit.getBoundingClientRect();
            hit.dispatchEvent(new PointerEvent('pointermove', {bubbles: true, clientX: box.right - 2, clientY: box.top + 5}));
            const card = document.querySelector('.readout');
            return {
              hidden: card.hasAttribute('hidden'),
              x: card.querySelector('.readout-x').textContent,
              rows: Array.from(card.querySelectorAll('.readout-row'), (row) => [row.querySelector('.value').textContent, row.querySelector('.name').textContent]),
              guide: document.querySelector('.guide').getAttribute('visibility'),
              markup: card.querySelectorAll('*').length,
            };
            """
        let shown = try await panel.evaluate(hover)
        #expect(shown["hidden"] == false)
        #expect(shown["x"] == "1", "the nearest x to the right edge is the last")
        #expect(shown["rows"] == (try .json(#"[["2","<iframe src=x></iframe>"],["4","</title><script>__x=5</script>"]]"#)), "value first, the name as text")
        #expect(shown["guide"] == "visible")
        #expect(shown["markup"] == 9, "a heading and two rows of key, value and name: nothing came out of the names")
        #expect(try await panel.evaluate("return typeof window.__x;") == "undefined")

        let keyed = try await panel.evaluate("""
            const svg = document.querySelector('svg');
            svg.dispatchEvent(new KeyboardEvent('keydown', {key: 'ArrowLeft', bubbles: true}));
            return document.querySelector('.readout-x').textContent;
            """)
        #expect(keyed == "0", "the left arrow moves the readout one x back")

        let left = try await panel.evaluate("""
            document.querySelector('.hit-area').dispatchEvent(new PointerEvent('pointerleave'));
            return [document.querySelector('.readout').hasAttribute('hidden'), document.querySelector('.guide').getAttribute('visibility')];
            """)
        #expect(left == .array([true, "hidden"]))
    }

    @Test("two to four lines that end apart are named at their ends, in text ink; lines that end together are not")
    func endLabels() async throws {
        let panel = try await CanvasTest.templatePanel(.chart)
        defer { panel.close() }
        _ = try await panel.render(Self.lines)
        #expect(try await Self.attributes(panel, ".end-label", "data-series") == ["parse", "layout", "render"])
        #expect(try await panel.evaluate("return Array.from(document.querySelectorAll('.end-label text'), (t) => t.textContent);")
                == .array(["parse", "layout", "render"]))
        _ = try await panel.step(.object(["series": "render"]))
        #expect(try await Self.attributes(panel, ".end-label.is-highlighted", "data-series") == ["render"])

        _ = try await panel.render(.object(["series": .array([
            .object(["name": "a", "points": .array([.array([0, 1]), .array([1, 10])])]),
            .object(["name": "b", "points": .array([.array([0, 2]), .array([1, 10])])]),
        ])]))
        #expect(try await panel.evaluate("return document.querySelectorAll('.end-label').length;") == 0, "they end at one point: the legend names them")
    }

    // MARK: - bad data

    @Test("data the page refuses is an error status and an empty page, never a crash, and the page draws the next call")
    func badDataReportsAnError() async throws {
        let panel = try await CanvasTest.templatePanel(.chart)
        defer { panel.close() }
        _ = try await panel.render(Self.lines)
        let bad: [JSONValue] = [
            .object([:]), .object(["series": .array([])]), .string("a"),
            .object(["series": .array([.object(["name": "a", "points": .array([.array([1, "two"])])])])]),
            .object(["kind": "pie", "series": .array([.object(["name": "a", "points": .array([.array([1, 2])])])])]),
        ]
        for data in bad {
            await #expect(throws: CanvasEvaluationError.self) { try await panel.render(data) }
            #expect(await CanvasTest.until { panel.statuses.last?.kind == .error }, "\(data)")
            #expect(try await panel.evaluate("return document.getElementById('stage').childElementCount;") == 0)
            #expect(try await panel.step(.object(["series": "parse"])) == .object(["matched": 0]), "a step after a failed render has nothing to mark")
        }
        _ = try await panel.render(Self.lines)
        #expect(await CanvasTest.until { panel.statuses.last == CanvasStatus(kind: .rendered) })
        #expect(try await Self.attributes(panel, "g.series", "data-series") == ["parse", "layout", "render"])
    }
}
