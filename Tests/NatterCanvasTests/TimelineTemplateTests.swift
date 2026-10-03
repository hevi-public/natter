import Foundation
import NatterCanvas
import NatterProtocol
import Testing

/// The `timeline` template in a real page (ADR 0019 item 3, natter#215):
/// agent markup in labels, lanes and the unit is inert text, a step washes its
/// time range over the lanes and highlights the events it touches, bad data is
/// an `error` status and never a crash, and the same data draws the same way
/// every time.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct TimelineTemplateTests {
    /// A listen, a thinking and a reply bar, and two instants, in three lanes.
    static let trace = JSONValue.object([
        "unit": "ms",
        "events": .array([
            .object(["label": "listen", "start": 0, "end": 1800, "lane": "mic"]),
            .object(["label": "endpoint", "start": 1800, "lane": "mic"]),
            .object(["label": "thinking", "start": 1850, "end": 2700, "lane": "agent"]),
            .object(["label": "reply", "start": 2700, "end": 6100, "lane": "agent"]),
            .object(["label": "barge-in", "start": 6000, "lane": "speaker"]),
        ]),
    ])

    static let schedule = JSONValue.object([
        "events": .array([
            .object(["label": "spike", "start": "2026-09-29T09:00:00Z", "end": "2026-09-29T17:30:00Z", "lane": "natter#213"]),
            .object(["label": "host", "start": "2026-10-03T08:00", "end": "2026-10-03T16:20+02:00", "lane": "natter#206"]),
            .object(["label": "review", "start": "2026-10-04T10:00:00.5Z"]),
        ]),
    ])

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

    /// Markup in every place the agent's text goes. A label is shown cut at 40
    /// characters and a lane name at 20, so the payloads that go there are
    /// short enough to arrive whole: markup cut mid-tag is harmless even where
    /// it is wrongly parsed, and would let a broken sink pass. The tooltips
    /// carry the lane name whole, so one long one tests that sink.
    static let hostile: JSONValue = .object([
        "unit": "<img src=x onerror=__x=1>",
        "events": .array([
            .object(["label": "<script>__x=2</script>", "start": 0, "end": 10, "lane": "<svg onload=__x=3>"]),
            .object(["label": "<img src=x onerror=__x=4>", "start": 5, "lane": "<svg onload=__x=3>"]),
            .object(["label": "<iframe src=x></iframe>", "start": 8, "end": 12, "lane": "</title><script>__x=6</script>"]),
        ]),
    ])

    static let benign: JSONValue = .object([
        "unit": "ms",
        "events": .array([
            .object(["label": "one", "start": 0, "end": 10, "lane": "lane a"]),
            .object(["label": "two", "start": 5, "lane": "lane a"]),
            .object(["label": "three", "start": 8, "end": 12, "lane": "lane b"]),
        ]),
    ])

    @Test("markup in labels, lane names and the unit renders as visible, inert text and no script runs", .tags(.security))
    func markupIsInert() async throws {
        let panel = try await CanvasTest.templatePanel(.timeline)
        defer { panel.close() }
        _ = try await panel.render(Self.benign)
        let expected = try await Self.tagCounts(panel)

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
              visible: Array.from(root.querySelectorAll('text'), (el) => el.textContent),
              tips: Array.from(root.querySelectorAll('title'), (el) => el.textContent),
            };
            """)
        #expect(seen["pwned"] == "undefined")
        #expect(seen["live"] == 0)
        #expect(seen["handlers"] == 0)
        #expect(seen["links"] == 0)
        #expect(try await Self.tagCounts(panel) == expected, "the same elements as the plain-text twin: none came out of the markup")
        let visible = (seen["visible"]?.array ?? []).compactMap(\.string)
        for fragment in ["<script>__x=2</script>", "<img src=x onerror=__x=4>", "<iframe src=x></iframe>",
                         "<svg onload=__x=3>", "<img src=x onerror=__x=1>"] {
            #expect(visible.contains { $0.contains(fragment) }, "shown as text: \(fragment)")
        }
        let tips = (seen["tips"]?.array ?? []).compactMap(\.string)
        #expect(tips.contains { $0.contains("</title><script>__x=6</script>") }, "whole in a tooltip")
        #expect(panel.statuses.last == CanvasStatus(kind: .rendered))
    }

    // MARK: - render and step

    @Test("bars and instants, lanes in order with their names, the unit, and a tooltip for every event")
    func drawsTheTrace() async throws {
        let panel = try await CanvasTest.templatePanel(.timeline)
        defer { panel.close() }
        let summary = try await panel.render(Self.trace)
        #expect(summary == .object(["events": 5, "lanes": 3]))
        #expect(try await panel.evaluate("return document.querySelectorAll('.event rect.bar').length;") == 3)
        #expect(try await panel.evaluate("return document.querySelectorAll('.event path.instant').length;") == 2)
        #expect(try await Self.attributes(panel, ".event", "data-event") == ["0", "1", "2", "3", "4"])
        let lanes = try await panel.evaluate("return Array.from(document.querySelectorAll('.lane-label'), (t) => t.textContent);")
        #expect(lanes == .array(["mic", "agent", "speaker"]))
        let unit = try await panel.evaluate("return Array.from(document.querySelectorAll('.unit'), (t) => t.textContent);")
        #expect(unit == .array(["ms"]))
        let tip = try await panel.evaluate("return document.querySelector('.event[data-event=\"3\"] title').textContent;")
        #expect(tip == "reply\nagent\n2700 \u{2192} 6100 ms")
        #expect(try await panel.evaluate("return document.querySelectorAll('.axis .tick').length > 3;") == true)
    }

    @Test("an event with no lane is shown under a dash when others have one, and a trace with no lanes has no lane names")
    func unnamedLanes() async throws {
        let panel = try await CanvasTest.templatePanel(.timeline)
        defer { panel.close() }
        _ = try await panel.render(.object(["events": .array([
            .object(["label": "a", "start": 0, "lane": "x"]), .object(["label": "b", "start": 1]),
        ])]))
        let labels = try await panel.evaluate("return Array.from(document.querySelectorAll('.lane-label'), (t) => t.textContent);")
        #expect(labels == .array(["x", "\u{2014}"]))
        _ = try await panel.render(.object(["events": .array([.object(["label": "a", "start": 0])])]))
        #expect(try await panel.evaluate("return document.querySelectorAll('.lane-label').length;") == 0)
        #expect(try await panel.evaluate("return document.querySelectorAll('.unit').length;") == 0, "no unit, no unit label")
    }

    @Test("a step washes its time range over the lanes, highlights the events that overlap it and dims the rest")
    func stepHighlightsARange() async throws {
        let panel = try await CanvasTest.templatePanel(.timeline)
        defer { panel.close() }
        _ = try await panel.render(Self.trace)
        #expect(try await Self.attributes(panel, ".event.is-highlighted", "data-event").isEmpty, "nothing is highlighted before a step")
        #expect(try await panel.evaluate("return document.querySelector('.range').classList.contains('is-shown');") == false)

        #expect(try await panel.step(.object(["start": 1900, "end": 2800])) == .object(["matched": 2]))
        #expect(try await Self.attributes(panel, ".event.is-highlighted", "data-event") == ["2", "3"])
        #expect(try await Self.attributes(panel, ".event.is-dimmed", "data-event") == ["0", "1", "4"])
        #expect(try await panel.evaluate("return document.querySelector('svg').classList.contains('has-highlight');") == true)
        let band = try await panel.evaluate("""
            const r = document.querySelector('.range');
            return {shown: r.classList.contains('is-shown'), x: Number(r.getAttribute('x')), width: Number(r.getAttribute('width'))};
            """)
        #expect(band["shown"] == true)
        #expect(try #require(band["x"]?.double) > 150, "to the right of the lane names")
        #expect(try #require(band["width"]?.double) > 40)

        // The range is closed: starting exactly where an event ends touches it, and an instant inside it does too.
        #expect(try await panel.step(.object(["start": 6100, "end": 7000])) == .object(["matched": 1]))
        #expect(try await Self.attributes(panel, ".event.is-highlighted", "data-event") == ["3"], "reply ends at 6100; the instant at 6000 is before the range")
        #expect(try await panel.step(.object(["start": 6000, "end": 7000])) == .object(["matched": 2]))
        #expect(try await Self.attributes(panel, ".event.is-highlighted", "data-event") == ["3", "4"])
        // A valid range that touches nothing still shows the wash and dims everything.
        #expect(try await panel.step(.object(["start": 9000])) == .object(["matched": 0]))
        #expect(try await Self.attributes(panel, ".event.is-dimmed", "data-event").count == 5)
    }

    @Test("a step in ISO-8601 times works on ISO-8601 data, offsets and all")
    func stepOnATimeAxis() async throws {
        let panel = try await CanvasTest.templatePanel(.timeline)
        defer { panel.close() }
        let summary = try await panel.render(Self.schedule)
        #expect(summary == .object(["events": 3, "lanes": 3]))
        let step = JSONValue.object(["start": "2026-10-03T12:00:00Z", "end": "2026-10-03T15:00:00Z"])
        #expect(try await panel.step(step) == .object(["matched": 1]))
        #expect(try await Self.attributes(panel, ".event.is-highlighted", "data-event") == ["1"])
        #expect(try await panel.step(.object(["start": 5])) == .object(["matched": 0]), "a number is not a time here")
        #expect(try await Self.attributes(panel, ".is-highlighted, .is-dimmed", "class").isEmpty)
    }

    @Test("a step that names no range, a reversed one or one of the wrong kind clears the highlight and never reports an error")
    func stepOnNothingClears() async throws {
        let panel = try await CanvasTest.templatePanel(.timeline)
        defer { panel.close() }
        _ = try await panel.render(Self.trace)
        for payload: JSONValue in [.object([:]), .object(["start": "2026-10-03"]), .object(["start": 5, "end": 2]),
                                   .object(["start": .null]), .object(["end": 5]), .string("5"), .null, .array([])] {
            _ = try await panel.step(.object(["start": 0, "end": 100]))
            #expect(try await panel.step(payload) == .object(["matched": 0]), "\(payload)")
            #expect(try await Self.attributes(panel, ".is-highlighted, .is-dimmed", "class").isEmpty, "\(payload)")
            #expect(try await panel.evaluate("return document.querySelector('.range').classList.contains('is-shown');") == false)
            #expect(try await panel.evaluate("return document.querySelector('svg').classList.contains('has-highlight');") == false)
        }
        #expect(!panel.statuses.contains { $0.kind == .error }, "a step never moves the panel to failed")
        #expect(panel.statuses.last == CanvasStatus(kind: .rendered))
    }

    @Test("rendering again replaces the drawing and drops the highlight; the same data draws the same markup")
    func renderReplaces() async throws {
        let panel = try await CanvasTest.templatePanel(.timeline)
        defer { panel.close() }
        let markup: StaticString = "return document.getElementById('stage').innerHTML;"
        _ = try await panel.render(Self.trace)
        let first = try await panel.evaluate(markup)
        _ = try await panel.step(.object(["start": 0, "end": 100]))
        _ = try await panel.render(Self.schedule)
        #expect(try await Self.attributes(panel, ".event", "data-event") == ["0", "1", "2"])
        #expect(try await Self.attributes(panel, ".is-highlighted, .is-dimmed", "class").isEmpty)
        _ = try await panel.render(Self.trace)
        #expect(try await panel.evaluate(markup) == first, "the same data, the same markup")
        #expect(first.string?.isEmpty == false)
    }

    // MARK: - bad data

    @Test("data the page refuses is an error status and an empty page, never a crash, and the page draws the next call")
    func badDataReportsAnError() async throws {
        let panel = try await CanvasTest.templatePanel(.timeline)
        defer { panel.close() }
        _ = try await panel.render(Self.trace)
        let bad: [JSONValue] = [
            .object([:]), .object(["events": .array([])]), .string("a"),
            .object(["events": .array([.object(["label": "a", "start": "soon"])])]),
            .object(["events": .array([.object(["label": "a", "start": 5, "end": 4])])]),
            .object(["events": .array([.object(["label": "a", "start": 1]), .object(["label": "b", "start": "2026-10-03"])])]),
        ]
        for data in bad {
            await #expect(throws: CanvasEvaluationError.self) { try await panel.render(data) }
            #expect(await CanvasTest.until { panel.statuses.last?.kind == .error }, "\(data)")
            #expect(try await panel.evaluate("return document.getElementById('stage').childElementCount;") == 0)
            #expect(try await panel.step(.object(["start": 0])) == .object(["matched": 0]), "a step after a failed render has nothing to mark")
        }
        _ = try await panel.render(Self.trace)
        #expect(await CanvasTest.until { panel.statuses.last == CanvasStatus(kind: .rendered) })
        #expect(try await Self.attributes(panel, ".event", "data-event") == ["0", "1", "2", "3", "4"])
    }
}
