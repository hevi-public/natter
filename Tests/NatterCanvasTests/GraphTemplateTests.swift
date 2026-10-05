import Foundation
import NatterCanvas
import NatterProtocol
import Testing

/// The `graph` template in a real page (ADR 0019 item 3, natter#215): agent
/// markup in ids, labels and groups is inert text, a step highlights the node
/// it names and its edges, bad data is an `error` status and never a crash,
/// and the page lays out the same data the same way every time.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct GraphTemplateTests {
    /// a -> b -> c -> d, and a -> c.
    static let chain = JSONValue.object([
        "nodes": .array(["a", "b", "c", "d"].map { .object(["id": .string($0)]) }),
        "edges": .array([("a", "b"), ("b", "c"), ("c", "d"), ("a", "c")].map {
            .object(["from": .string($0.0), "to": .string($0.1)])
        }),
    ])

    static func ids(_ panel: CanvasPanel, _ selector: StaticString) async throws -> [String] {
        let found = try await panel.evaluate(
            "return Array.from(document.querySelectorAll(selector), (el) => el.getAttribute('data-node-id') ?? el.getAttribute('data-edge'));",
            arguments: ["selector": .string("\(selector)")])
        return found.array?.compactMap(\.string) ?? []
    }

    // MARK: - security

    /// Every way markup in agent data could try to become live markup: in an
    /// id, a label, a group and an edge label, as text and as an attribute
    /// value. Each text sink is shown cut at 28 characters, so the payloads
    /// that go there are shorter than that: markup cut mid-tag is harmless
    /// even where it is wrongly parsed, and would let a broken sink pass. The
    /// ids and the tooltips carry text whole.
    static let hostile: JSONValue = .object([
        "nodes": .array([
            .object([
                "id": "</title><script>__x=5</script>",
                "label": "<script>__x='s'</script>",
                "group": "<iframe src=x></iframe>",
            ]),
            .object([
                "id": #"q" onmouseover="__x=4" x=""#,
                "label": "<img src=x onerror=__x=1>",
                "group": "<svg onload=__x=3>",
            ]),
            .object(["id": "b", "label": "<a href=javascript:__x=6>x</a>"]),
        ]),
        "edges": .array([
            .object(["from": "</title><script>__x=5</script>", "to": "b", "label": "<img src=x onerror=__x=2>"]),
        ]),
    ])

    @Test("markup in the ids, labels, groups and edge labels renders as visible, inert text and no script runs", .tags(.security))
    func markupIsInert() async throws {
        let panel = try await CanvasTest.templatePanel(.graph)
        defer { panel.close() }
        _ = try await panel.render(Self.hostile)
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
              live: root.querySelectorAll('script, iframe, img, image, object, embed, foreignObject, div, a, form, input, button, link, style, base, meta').length,
              handlers: all.filter((el) => Array.from(el.attributes).some((a) => a.name.startsWith('on'))).length,
              links: all.filter((el) => el.hasAttribute('href') || el.hasAttribute('src') || el.hasAttribute('xlink:href')).length,
              nodes: root.querySelectorAll('.node').length,
              edges: root.querySelectorAll('.edge').length,
              ids: Array.from(root.querySelectorAll('[data-node-id]'), (el) => el.getAttribute('data-node-id')),
              visible: Array.from(root.querySelectorAll('text, .legend li'), (el) => el.textContent),
              tips: Array.from(root.querySelectorAll('title'), (el) => el.textContent),
            };
            """)
        #expect(seen["pwned"] == "undefined")
        #expect(seen["live"] == 0)
        #expect(seen["handlers"] == 0)
        #expect(seen["links"] == 0)
        #expect(seen["nodes"] == 3 && seen["edges"] == 1, "no element came out of the markup")
        #expect(seen["ids"]?.array?.compactMap(\.string).contains(#"q" onmouseover="__x=4" x=""#) == true,
                "an id with quotes is one attribute value, whole")
        let visible = (seen["visible"]?.array ?? []).compactMap(\.string)
        for fragment in ["<script>__x='s'</script>", "<img src=x onerror=__x=1>", "<img src=x onerror=__x=2>",
                         "<iframe src=x></iframe>", "<svg onload=__x=3>"] {
            #expect(visible.contains { $0.contains(fragment) }, "shown as text: \(fragment)")
        }
        let tips = (seen["tips"]?.array ?? []).compactMap(\.string)
        for fragment in ["</title><script>__x=5</script>", "<a href=javascript:__x=6>x</a>", #"q" onmouseover="__x=4" x=""#] {
            #expect(tips.contains { $0.contains(fragment) }, "whole in a tooltip: \(fragment)")
        }
        #expect(panel.statuses.last == CanvasStatus(kind: .rendered))
    }

    // MARK: - render and step

    @Test("a step highlights the node it names and the edges that touch it, keeps its neighbours and dims the rest")
    func stepHighlightsTheNeighbourhood() async throws {
        let panel = try await CanvasTest.templatePanel(.graph)
        defer { panel.close() }
        let summary = try await panel.render(Self.chain)
        #expect(summary["nodes"] == 4 && summary["edges"] == 4 && summary["layers"] == 4)
        #expect(try await Self.ids(panel, ".node.is-highlighted").isEmpty, "nothing is highlighted before a step")

        #expect(try await panel.step(.object(["node": "b"])) == .object(["matched": 1]))
        #expect(try await Self.ids(panel, ".node.is-highlighted") == ["b"])
        #expect(try await Self.ids(panel, ".node.is-near") == ["a", "c"])
        #expect(try await Self.ids(panel, ".node.is-dimmed") == ["d"])
        #expect(try await Self.ids(panel, ".edge.is-highlighted") == ["0", "1"], "a to b and b to c")
        #expect(try await Self.ids(panel, ".edge.is-dimmed") == ["2", "3"])
        let arrows = try await panel.evaluate("""
            return Array.from(document.querySelectorAll('.edge path'), (p) => p.getAttribute('marker-end'));
            """)
        #expect(arrows == .array(["url(#natter-arrow-hot)", "url(#natter-arrow-hot)", "url(#natter-arrow)", "url(#natter-arrow)"]))
        #expect(try await panel.evaluate("return document.querySelector('svg').classList.contains('has-highlight');") == true)

        // The next step moves the highlight; nothing of the last one stays.
        #expect(try await panel.step(.object(["node": "d"])) == .object(["matched": 1]))
        #expect(try await Self.ids(panel, ".node.is-highlighted") == ["d"])
        #expect(try await Self.ids(panel, ".node.is-near") == ["c"])
        #expect(try await Self.ids(panel, ".edge.is-highlighted") == ["2"])
    }

    @Test("a step brings the node it names into view when the graph is taller than the panel")
    func stepScrollsTheNodeIntoView() async throws {
        let panel = try await CanvasTest.templatePanel(.graph)
        defer { panel.close() }
        let names = (0..<14).map { "n\($0)" }
        let tall = JSONValue.object([
            "nodes": .array(names.map { .object(["id": .string($0)]) }),
            "edges": .array(zip(names, names.dropFirst()).map { .object(["from": .string($0), "to": .string($1)]) }),
        ])
        _ = try await panel.render(tall)
        let scrolled: StaticString = "return {top: window.scrollY, tall: document.documentElement.scrollHeight > window.innerHeight};"
        let before = try await panel.evaluate(scrolled)
        #expect(before["tall"] == true, "the graph is taller than the panel")
        #expect(before["top"] == 0)
        _ = try await panel.step(.object(["node": "n13"]))
        let after = try await panel.evaluate(scrolled)
        #expect(try #require(after["top"]?.double) > 100, "scrolled down to the last node: \(after)")
        _ = try await panel.step(.object(["node": "n0"]))
        let top = try #require(try await panel.evaluate(scrolled)["top"]?.double)
        #expect(top < 60, "and back up, far enough to see the first node: \(top)")
    }

    @Test("a step that names nothing, or something absent, clears the highlight and never reports an error")
    func stepOnNothingClears() async throws {
        let panel = try await CanvasTest.templatePanel(.graph)
        defer { panel.close() }
        _ = try await panel.render(Self.chain)
        for payload: JSONValue in [.object([:]), .object(["node": "nope"]), .object(["node": .null]), .object(["node": 3]),
                                   .string("b"), .null, .array([])] {
            _ = try await panel.step(.object(["node": "b"]))
            #expect(try await panel.step(payload) == .object(["matched": 0]), "\(payload)")
            #expect(try await Self.ids(panel, ".is-highlighted, .is-near, .is-dimmed").isEmpty, "\(payload)")
            #expect(try await panel.evaluate("return document.querySelector('svg').classList.contains('has-highlight');") == false)
        }
        #expect(!panel.statuses.contains { $0.kind == .error }, "a step never moves the panel to failed")
        #expect(panel.statuses.last == CanvasStatus(kind: .rendered))
    }

    @Test("rendering again replaces the drawing and drops the highlight; the same data lays out identically")
    func renderReplaces() async throws {
        let panel = try await CanvasTest.templatePanel(.graph)
        defer { panel.close() }
        let positions: StaticString = """
            return Array.from(document.querySelectorAll('.node'), (el) => el.getAttribute('transform') + el.querySelector('rect').getAttribute('width'));
            """
        _ = try await panel.render(Self.chain)
        let first = try await panel.evaluate(positions)
        _ = try await panel.step(.object(["node": "b"]))

        let two = JSONValue.object(["nodes": .array([.object(["id": "x"]), .object(["id": "y"])]),
                                    "edges": .array([.object(["from": "x", "to": "y"])])])
        _ = try await panel.render(two)
        #expect(try await Self.ids(panel, ".node") == ["x", "y"])
        #expect(try await Self.ids(panel, ".is-highlighted, .is-dimmed").isEmpty)

        _ = try await panel.render(Self.chain)
        #expect(try await panel.evaluate(positions) == first, "the same data, the same coordinates")
        #expect(first.array?.count == 4)
    }

    @Test("groups take the categorical slots in order, the ninth is neutral, and the legend says which is which")
    func groupsAndLegend() async throws {
        let panel = try await CanvasTest.templatePanel(.graph)
        defer { panel.close() }
        let nodes = (1...9).map { JSONValue.object(["id": .string("n\($0)"), "group": .string("group \($0)")]) }
            + [.object(["id": "plain"])]
        _ = try await panel.render(.object(["nodes": .array(nodes)]))
        let seen = try await panel.evaluate("""
            return {
              classes: Array.from(document.querySelectorAll('.node'), (el) => el.getAttribute('class')),
              legend: Array.from(document.querySelectorAll('.legend li'), (li) => li.textContent + ':' + li.firstChild.getAttribute('class')),
            };
            """)
        #expect(seen["classes"]?.array?.compactMap(\.string)
                == (1...8).map { "node s\($0) is-card" } + ["node s0 is-card", "node is-card"], "a graph with groups draws cards")
        #expect(seen["legend"]?.array?.compactMap(\.string)
                    == (1...8).map { "group \($0):swatch s\($0)" } + ["1 more groups:swatch s0"])
    }

    @Test("in a graph with groups a node is a card naming its group over its label; an edge leaves from a port in its source's colour, its label in a pill")
    func cards() async throws {
        let panel = try await CanvasTest.templatePanel(.graph)
        defer { panel.close() }
        _ = try await panel.render(.object([
            "nodes": .array([.object(["id": "a", "group": "Core"]), .object(["id": "b", "group": "Shared"]), .object(["id": "c"])]),
            "edges": .array([.object(["from": "a", "to": "b", "label": "uses"]), .object(["from": "c", "to": "b"])]),
        ]))
        let seen = try await panel.evaluate("""
            const node = (id) => document.querySelector(`.node[data-node-id="${id}"]`);
            return {
              captions: ['a', 'b', 'c'].map((id) => node(id).querySelector('.caption').textContent),
              labels: ['a', 'b', 'c'].map((id) => node(id).querySelector('.label').textContent),
              height: Number(node('a').querySelector('.card').getAttribute('height')),
              panels: document.querySelectorAll('.node .panel').length,
              edges: Array.from(document.querySelectorAll('.edge'), (el) => el.getAttribute('class')),
              arrows: Array.from(document.querySelectorAll('.edge path'), (p) => p.getAttribute('marker-end')),
              ports: document.querySelectorAll('.edge .port').length,
              pills: Array.from(document.querySelectorAll('.edge-label'), (g) => [g.querySelector('.pill') !== null, g.querySelector('text').textContent]),
            };
            """)
        #expect(seen["captions"] == .array(["Core", "Shared", ""]), "an ungrouped node in a grouped graph has an empty caption")
        #expect(seen["labels"] == .array(["a", "b", "c"]))
        #expect(seen["height"] == 54)
        #expect(seen["panels"] == 3)
        #expect(seen["edges"] == .array(["edge s1", "edge"]), "an edge takes its source's group colour; an ungrouped source is neutral")
        #expect(seen["arrows"] == .array(["url(#natter-arrow-s1)", "url(#natter-arrow)"]))
        #expect(seen["ports"] == 2)
        #expect(seen["pills"] == (try .json(#"[[true,"uses"]]"#)))

        _ = try await panel.render(Self.chain)
        #expect(try await panel.evaluate("return [document.querySelectorAll('.is-card, .caption, .panel').length, document.querySelectorAll('.node .label').length];")
                == .array([0, 4]), "with no groups, compact nodes and no captions")
    }

    // MARK: - bad data

    @Test("data the page refuses is an error status and an empty page, never a crash, and the page draws the next call")
    func badDataReportsAnError() async throws {
        let panel = try await CanvasTest.templatePanel(.graph)
        defer { panel.close() }
        _ = try await panel.render(Self.chain)
        let bad: [JSONValue] = [
            .object([:]), .object(["nodes": .array([])]), .string("a"),
            .object(["nodes": .array([.object(["id": "a"])]), "edges": .array([.object(["from": "a", "to": "ghost"])])]),
        ]
        for data in bad {
            await #expect(throws: CanvasEvaluationError.self) { try await panel.render(data) }
            #expect(await CanvasTest.until { panel.statuses.last?.kind == .error }, "\(data)")
            #expect(try await panel.evaluate("return document.getElementById('stage').childElementCount;") == 0)
            #expect(try await panel.step(.object(["node": "a"])) == .object(["matched": 0]), "a step after a failed render has nothing to mark")
        }
        _ = try await panel.render(Self.chain)
        #expect(await CanvasTest.until { panel.statuses.last == CanvasStatus(kind: .rendered) })
        #expect(try await Self.ids(panel, ".node") == ["a", "b", "c", "d"])
    }

    // MARK: - theme

    @Test("the series colours follow the appearance natter declares, whatever the system says")
    func seriesColoursFollowTheDeclaredAppearance() async throws {
        let panel = try await CanvasTest.templatePanel(.graph)
        defer { panel.close() }
        let read: StaticString = """
            return [1, 2, 8].map((i) => getComputedStyle(document.documentElement).getPropertyValue('--natter-series-' + i).trim());
            """
        _ = try await panel.applyTheme(["appearance": "light"])
        #expect(try await panel.evaluate(read) == .array(["#2a78d6", "#eb6834", "#e34948"]))
        _ = try await panel.applyTheme(["appearance": "dark"])
        #expect(try await panel.evaluate(read) == .array(["#3987e5", "#d95926", "#e66767"]))
    }
}
