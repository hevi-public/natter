import Foundation
@testable import NatterCanvas
import NatterProtocol
import Testing

/// natter#220, a measurement (owner's question, 2026-10-09): if a panel turns
/// on WebKit's public Lockdown Mode (`isLockdownModeEnabled`) on top of the
/// shipped canvas configuration (`CanvasWebRTCVariant.shippedPlusLockdown`),
/// do the bundled templates and d3 still work, and what changes? ADR 0019
/// item 9 measured Lockdown only for plain fetches and for the presence of
/// the WebRTC constructors.
///
/// These are observations, not containment, so nothing here is `.security`.
/// Every number and difference is printed on a line that starts with
/// `lockdown-spike:`; the `#expect`s only pin what the question needs to be
/// answered at all (the template ran, the variant really turned Lockdown on).
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct CanvasLockdownSpikeTests {
    nonisolated static let variants: [CanvasWebRTCVariant] = [.shipped, .shippedPlusLockdown]

    static func name(_ variant: CanvasWebRTCVariant) -> String {
        switch variant {
        case .shipped: "shipped"
        case .leftOn: "leftOn"
        case .lockdownOnly: "lockdownOnly"
        case .shippedPlusLockdown: "shippedPlusLockdown"
        }
    }

    static func say(_ line: String) {
        print("lockdown-spike: \(line)")
    }

    /// A bare panel in `variant`, nothing loaded.
    static func panel(_ variant: CanvasWebRTCVariant, layers: CanvasNetworkLayers = .all) async throws -> CanvasPanel {
        CanvasPanel(
            kit: .bundled(), rules: try await CanvasContentRules.compiled(), heartbeat: .standard,
            layers: layers, webRTC: variant)
    }

    /// A panel in `variant` showing `template`, loaded; whether `ready` arrived is the caller's to check.
    static func panel(_ variant: CanvasWebRTCVariant, template: CanvasTemplate) async throws -> (CanvasPanel, ready: Bool) {
        let panel = try await Self.panel(variant)
        try #require(await panel.load(template: template) == .finished, "the \(template) template should load")
        let ready = await CanvasTest.until { panel.statuses.contains(CanvasStatus(kind: .ready)) }
        return (panel, ready)
    }

    static func fields(_ value: JSONValue?) -> [String: JSONValue] {
        if case .object(let fields)? = value { return fields }
        return [:]
    }

    /// `value` as JSON with sorted keys, so two runs print the same text.
    static func text(_ value: JSONValue?) -> String {
        guard let value else { return "nil" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? String(decoding: encoder.encode(value), as: UTF8.self)) ?? String(describing: value)
    }

    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? .nan : sorted[sorted.count / 2]
    }

    // MARK: - The templates

    enum Subject: String, CaseIterable, Sendable {
        case markdown, chart, graph, timeline, code, diff, selftest

        var template: CanvasTemplate {
            self == .selftest ? .selftest : CanvasTemplateRegistry.builtIn[CanvasTemplateName(rawValue: rawValue)!]!
        }

        /// Representative data, the way that template's own tests load it.
        @MainActor func data() throws -> JSONValue {
            switch self {
            case .markdown:
                return .object(["markdown": "# Title\n\n```swift\nlet answer = 42\n```\n\n- first\n- second\n"])
            case .chart: return ChartTemplateTests.lines
            case .graph: return GraphTemplateTests.chain
            case .timeline: return TimelineTemplateTests.trace
            case .code:
                return .object(["path": "Sources/Long.swift", "text": .string(CodeTemplateTests.source(200))])
            case .diff:
                return try DiffTemplateTests.data([DiffTemplateTests.longFile("Sources/long.swift", count: 200, replacedAt: 100)])
            case .selftest: return "hello"
            }
        }

        /// A `present` step, the way that template's own tests send one.
        var step: JSONValue {
            switch self {
            case .markdown: .object(["heading": "x"])
            case .chart: .object(["series": "layout"])
            case .graph: .object(["node": "b"])
            case .timeline: .object(["start": 1900, "end": 2800])
            case .code: .object(["lines": "10-12"])
            case .diff: .object(["path": "Sources/long.swift", "lines": .object(["start": 100, "end": 101])])
            case .selftest: .object(["index": 2])
            }
        }

        /// What `render` returns for `data()`, where the template's tests pin it.
        var expectedRender: JSONValue? {
            switch self {
            case .chart: .object(["kind": "line", "series": 3, "points": 9])
            case .selftest: .object(["children": 0, "text": "hello"])
            default: nil
            }
        }

        /// What `step` returns, where the template's tests pin it.
        var expectedStep: JSONValue? {
            switch self {
            case .markdown: .null
            case .chart, .graph: .object(["matched": 1])
            case .timeline: .object(["matched": 2])
            case .selftest: .object(["step": .object(["index": 2])])
            case .code, .diff: nil
            }
        }

        /// The DOM the template's tests check, counted after the step.
        var domProbe: StaticString {
            switch self {
            case .markdown: """
                return {h1: document.querySelectorAll('#document h1').length, li: document.querySelectorAll('#document li').length,
                        keywords: document.querySelectorAll('#document pre code .hljs-keyword').length};
                """
            case .chart: """
                return {series: document.querySelectorAll('g.series').length, dots: document.querySelectorAll('.series .dot').length,
                        lines: document.querySelectorAll('.series .line').length, legend: document.querySelectorAll('.legend li').length,
                        highlighted: document.querySelectorAll('g.series.is-highlighted').length,
                        paths: document.querySelectorAll('#stage path').length};
                """
            case .graph: """
                return {nodes: document.querySelectorAll('.node').length, edges: document.querySelectorAll('.edge').length,
                        highlighted: document.querySelectorAll('.node.is-highlighted').length,
                        paths: document.querySelectorAll('.edge path').length};
                """
            case .timeline: """
                return {bars: document.querySelectorAll('.event rect.bar').length, instants: document.querySelectorAll('.event path.instant').length,
                        lanes: document.querySelectorAll('.lane-label').length, ticks: document.querySelectorAll('.axis .tick').length};
                """
            case .code: """
                return {rows: document.querySelectorAll('#rows .row').length, lit: document.querySelectorAll('#rows .row.lit').length,
                        keywords: document.querySelectorAll('#rows .hljs-keyword').length, name: document.getElementById('name').textContent};
                """
            case .diff: """
                return {rows: document.querySelectorAll('#rows .row').length, lit: document.querySelectorAll('#rows .row.lit').length,
                        files: document.querySelectorAll('#files .file').length, name: document.getElementById('name').textContent};
                """
            case .selftest: """
                return {out: document.getElementById('out').textContent, kitScript: document.documentElement.dataset.kitScript};
                """
            }
        }

        /// The DOM numbers every working render has, as `(key, minimum)`; exact counts where the fixture fixes them.
        var domMinimums: [(String, Double)] {
            switch self {
            case .markdown: [("h1", 1), ("li", 2), ("keywords", 1)]
            case .chart: [("series", 3), ("dots", 9), ("lines", 3), ("legend", 3), ("highlighted", 1), ("paths", 3)]
            case .graph: [("nodes", 4), ("edges", 4), ("highlighted", 1), ("paths", 4)]
            case .timeline: [("bars", 3), ("instants", 2), ("lanes", 3), ("ticks", 4)]
            case .code: [("rows", 1), ("lit", 3), ("keywords", 1)]
            case .diff: [("rows", 1), ("lit", 4), ("files", 1)]
            case .selftest: []
            }
        }
    }

    /// Everything one template run showed.
    struct Observed {
        var ready = false, rendered = false
        var renderResult: JSONValue?, stepResult: JSONValue?, dom: JSONValue?
        var renderError: String?, stepError: String?
        var statusErrors: [CanvasStatus] = [], pageErrors: [String] = []
    }

    static let installErrorCatcher: StaticString = """
        window.__natterErrors = [];
        window.addEventListener('error', (e) => window.__natterErrors.push('error: ' + e.message));
        window.addEventListener('unhandledrejection', (e) => window.__natterErrors.push('rejection: ' + String(e.reason)));
        return null;
        """

    static func observe(_ subject: Subject, _ variant: CanvasWebRTCVariant) async throws -> Observed {
        let (panel, ready) = try await Self.panel(variant, template: subject.template)
        defer { panel.close() }
        var seen = Observed(ready: ready)
        guard ready else { return seen }
        _ = try? await panel.evaluate(installErrorCatcher)
        do { seen.renderResult = try await panel.render(try subject.data()) } catch { seen.renderError = String(describing: error) }
        seen.rendered = await CanvasTest.until { panel.statuses.last == CanvasStatus(kind: .rendered) }
        do { seen.stepResult = try await panel.step(subject.step) } catch { seen.stepError = String(describing: error) }
        seen.dom = try? await panel.evaluate(subject.domProbe)
        seen.statusErrors = panel.statuses.filter { $0.kind == .error }
        if case .array(let errors)? = try? await panel.evaluate("return window.__natterErrors;") {
            seen.pageErrors = errors.compactMap(\.string)
        }
        return seen
    }

    @Test("each built-in template loads, renders, draws its DOM and takes a step under the shipped panel and under Lockdown",
          arguments: Subject.allCases, variants)
    func templateWorks(subject: Subject, variant: CanvasWebRTCVariant) async throws {
        let seen = try await Self.observe(subject, variant)
        Self.say("template=\(subject.rawValue) variant=\(Self.name(variant)) ready=\(seen.ready) rendered=\(seen.rendered) "
                 + "render=\(Self.text(seen.renderResult)) renderError=\(seen.renderError ?? "none") "
                 + "step=\(Self.text(seen.stepResult)) stepError=\(seen.stepError ?? "none") "
                 + "dom=\(Self.text(seen.dom)) statusErrors=\(seen.statusErrors.count) "
                 + "pageErrors=\(seen.pageErrors)")
        #expect(seen.ready, "\(subject) ready")
        #expect(seen.renderError == nil, "\(subject) render: \(seen.renderError ?? "")")
        #expect(seen.rendered, "\(subject) rendered")
        if let expected = subject.expectedRender { #expect(seen.renderResult == expected, "\(subject) render result") }
        #expect(seen.stepError == nil, "\(subject) step: \(seen.stepError ?? "")")
        if let expected = subject.expectedStep { #expect(seen.stepResult == expected, "\(subject) step result") }
        let dom = Self.fields(seen.dom)
        for (key, minimum) in subject.domMinimums {
            guard case .number(let found)? = dom[key] else {
                Issue.record("\(subject) DOM \(key): \(dom[key].map(String.init(describing:)) ?? "missing")")
                continue
            }
            #expect(found >= minimum, "\(subject) DOM \(key) = \(found), wanted at least \(minimum)")
        }
        #expect(seen.statusErrors.isEmpty, "\(subject) error statuses: \(seen.statusErrors)")
        #expect(seen.pageErrors.isEmpty, "\(subject) page errors: \(seen.pageErrors)")
    }

    // MARK: - d3

    static let d3Probe: StaticString = """
        const out = {typeofD3: typeof d3};
        if (typeof d3 !== 'object' && typeof d3 !== 'function') return out;
        out.version = typeof d3.version === 'string' ? d3.version : 'none';
        out.scale = d3.scaleLinear().domain([0, 10]).range([0, 100])(5);
        const svg = d3.select('#stage').append('svg').attr('class', 'spike');
        const joined = svg.selectAll('g.probe').data([1, 2, 3]).join('g').attr('class', 'probe');
        out.joinSize = joined.size();
        out.joinAttr = joined.nodes().map((n) => n.getAttribute('class')).join(',');
        out.line = d3.line()([[0, 0], [10, 10]]);
        out.band = d3.scaleBand().domain(['a', 'b']).range([0, 100]).bandwidth();
        out.time = typeof d3.scaleTime === 'function' ? String(d3.scaleTime().domain([new Date(0), new Date(1000)]).range([0, 10])(new Date(500))) : 'none';
        out.transition = typeof d3.transition;
        out.interpolate = d3.interpolateRgb('#000000', '#ffffff')(0.5);
        out.extent = JSON.stringify(d3.extent([3, 1, 2]));
        return out;
        """

    @Test("d3 loads and its scale, selection and join work under the shipped panel and under Lockdown", arguments: variants)
    func d3Works(variant: CanvasWebRTCVariant) async throws {
        let (panel, ready) = try await Self.panel(variant, template: CanvasTemplateRegistry.builtIn[.chart]!)
        defer { panel.close() }
        try #require(ready, "the chart template should be ready")
        let seen = Self.fields(try await panel.evaluate(Self.d3Probe))
        Self.say("d3 variant=\(Self.name(variant)) \(Self.text(.object(seen)))")
        #expect(seen["typeofD3"] != nil)
        #expect(seen["scale"] == .number(50), "a linear scale maps 5 of 0...10 onto 50 of 0...100")
        #expect(seen["joinSize"] == .number(3), "a join of three data creates three groups")
    }

    // MARK: - Fonts, CSS, SVG and the page's globals

    /// A probe document: nothing from the kit, so the only styling is the browser's.
    static let featureProbe: StaticString = """
        const out = {};
        const sample = 'The quick brown fox jumps over 0123456789 \\u2014 \\u00f1\\u00e9 \\u65e5\\u672c\\u8a9e';
        const families = ['system-ui', '-apple-system', 'ui-monospace', 'Menlo', 'SF Mono', 'Helvetica', 'Times', 'serif', 'sans-serif',
                          'monospace', 'cursive', 'fantasy', 'math', 'nonexistent-font-xyz'];
        const ctx = document.createElement('canvas').getContext('2d');
        for (const f of families) { ctx.font = '16px ' + f; out['canvas width: ' + f] = ctx.measureText(sample).width.toFixed(3); }
        const svgNS = 'http://www.w3.org/2000/svg';
        const svg = document.createElementNS(svgNS, 'svg');
        document.body.appendChild(svg);
        for (const f of families) {
          const t = document.createElementNS(svgNS, 'text');
          t.setAttribute('style', 'font: 16px ' + f);
          t.textContent = sample;
          svg.appendChild(t);
          out['svg bbox width: ' + f] = t.getBBox().width.toFixed(3);
          out['svg computed length: ' + f] = t.getComputedTextLength().toFixed(3);
        }
        for (const f of families) {
          const s = document.createElement('span');
          s.style.cssText = 'position:absolute;white-space:nowrap;font:16px ' + f;
          s.textContent = sample;
          document.body.appendChild(s);
          out['html width: ' + f] = s.getBoundingClientRect().width.toFixed(3);
        }
        out['body font-family'] = getComputedStyle(document.body).fontFamily;
        out['body font-size'] = getComputedStyle(document.body).fontSize;
        for (const f of ['Menlo', 'Helvetica', 'SF Mono', 'system-ui']) { out['fonts.check: ' + f] = String(document.fonts.check('16px ' + f)); }
        out['FontFace'] = typeof FontFace;
        const supported = [['color', 'color-mix(in srgb, red 50%, blue)'], ['backdrop-filter', 'blur(2px)'], ['container-type', 'inline-size'],
                           ['display', 'grid'], ['aspect-ratio', '1'], ['font-variant-numeric', 'tabular-nums'],
                           ['color', 'oklch(0.5 0.1 200)'], ['text-wrap', 'balance'], ['mask-image', 'linear-gradient(red, blue)'],
                           ['position', 'sticky'], ['scroll-snap-type', 'x mandatory'], ['accent-color', 'red'], ['inset', '0'],
                           ['text-rendering', 'optimizeLegibility'], ['-webkit-font-smoothing', 'antialiased']];
        for (const [property, value] of supported) { out['css.supports: ' + property + ': ' + value] = String(CSS.supports(property, value)); }
        out['css.supports: selector(:has(a))'] = String(CSS.supports('selector(:has(a))'));
        const filter = document.createElementNS(svgNS, 'filter');
        const blur = document.createElementNS(svgNS, 'feGaussianBlur');
        filter.appendChild(blur);
        out['svg feGaussianBlur'] = blur instanceof SVGElement ? blur.constructor.name : 'not svg';
        const path = document.createElementNS(svgNS, 'path');
        path.setAttribute('d', 'M0,0 L30,40');
        svg.appendChild(path);
        out['svg path getTotalLength'] = path.getTotalLength().toFixed(3);
        out['svg isPointInFill'] = String(typeof path.isPointInFill);
        out['svg foreignObject'] = typeof SVGForeignObjectElement;
        out['svg marker'] = typeof SVGMarkerElement;
        out['element.animate'] = typeof document.body.animate;
        out['matchMedia dark'] = String(matchMedia('(prefers-color-scheme: dark)').matches);
        out['WebAssembly'] = typeof WebAssembly;
        out['SharedArrayBuffer'] = typeof SharedArrayBuffer;
        out['OffscreenCanvas'] = typeof OffscreenCanvas;
        out['Worker'] = typeof Worker;
        out['SharedWorker'] = typeof SharedWorker;
        out['IntersectionObserver'] = typeof IntersectionObserver;
        out['ResizeObserver'] = typeof ResizeObserver;
        out['structuredClone'] = typeof structuredClone;
        out['MathMLElement'] = typeof MathMLElement;
        out['Intl.Segmenter'] = typeof Intl.Segmenter;
        out['canvas toDataURL'] = ctx.canvas.toDataURL().length > 100 ? 'works' : 'empty';
        let gl = null;
        try { gl = document.createElement('canvas').getContext('webgl'); } catch (e) { gl = 'threw:' + e.name; }
        out['webgl context'] = gl === null ? 'null' : typeof gl === 'string' ? gl : 'context';
        out['window property count'] = String(Object.getOwnPropertyNames(window).length);
        out['window properties'] = Object.getOwnPropertyNames(window).sort().join(',');
        return out;
        """

    static func features(_ variant: CanvasWebRTCVariant) async throws -> [String: String] {
        let panel = try await Self.panel(variant)
        defer { panel.close() }
        try panel.setDocument("<!doctype html><html><body><p>probe</p></body></html>", named: "probe.html")
        try #require(await panel.load(document: "probe.html") == .finished, "the probe document should load")
        return Self.fields(try await panel.evaluate(featureProbe, timeout: .seconds(15)))
            .compactMapValues { if case .string(let text) = $0 { text } else { nil } }
    }

    @Test("Lockdown against the shipped panel: fonts, text widths, CSS, SVG and page globals, every difference printed (observation)")
    func featuresCompared() async throws {
        let shipped = try await Self.features(.shipped)
        let locked = try await Self.features(.shippedPlusLockdown)
        try #require(!shipped.isEmpty && !locked.isEmpty, "both probes should answer")
        var differences = 0
        for key in Set(shipped.keys).union(locked.keys).sorted() where key != "window properties" {
            let a = shipped[key] ?? "(missing)", b = locked[key] ?? "(missing)"
            if a != b { differences += 1 }
            Self.say("feature \(a == b ? "same" : "DIFF") \(key): shipped=\(a) lockdown=\(b)")
        }
        let shippedNames = Set((shipped["window properties"] ?? "").split(separator: ",").map(String.init))
        let lockedNames = Set((locked["window properties"] ?? "").split(separator: ",").map(String.init))
        Self.say("window globals only on the shipped panel: \(shippedNames.subtracting(lockedNames).sorted())")
        Self.say("window globals only under Lockdown: \(lockedNames.subtracting(shippedNames).sorted())")
        Self.say("feature differences (excluding the globals list): \(differences)")
        #expect(locked["WebAssembly"] != nil, "the probe reports WebAssembly")
        #expect(shippedNames.count > 100 && lockedNames.count > 100)
    }

    @Test("the variant really turns Lockdown on: its page has no WebAssembly and none of the RTC* globals the shipped panel keeps")
    func lockdownIsOn() async throws {
        let shipped = try await Self.panel(.shipped)
        defer { shipped.close() }
        let locked = try await Self.panel(.shippedPlusLockdown)
        defer { locked.close() }
        for panel in [shipped, locked] {
            try panel.setDocument("<!doctype html><html><body><p>probe</p></body></html>", named: "probe.html")
            try #require(await panel.load(document: "probe.html") == .finished)
        }
        let shippedSeen = try await CanvasWebRTCEscapeTests.realms(shipped)
        let lockedSeen = try await CanvasWebRTCEscapeTests.realms(locked)
        let wasm: StaticString = "return typeof WebAssembly;"
        let shippedWasm = try await shipped.evaluate(wasm), lockedWasm = try await locked.evaluate(wasm)
        Self.say("typeof WebAssembly: shipped=\(shippedWasm) lockdown=\(lockedWasm)")
        Self.say("RTC* globals on the page: shipped=\(shippedSeen["scan page"] ?? "nil") lockdown=\(lockedSeen["scan page"] ?? "nil")")
        #expect(locked.privateSwitches.peerConnectionDisabled, "the private switch is applied too")
        #expect(lockedSeen["scan page"] == "", "Lockdown also removes the three RTC* globals the shipped switch leaves")
        #expect(shippedSeen["scan page"] != "", "the shipped panel keeps them (the control)")
    }

    // MARK: - Timing

    static let loop: StaticString = """
        const start = performance.now();
        let sum = 0;
        for (let i = 0; i < count; i++) { sum += Math.sqrt(i) * (i % 7); }
        return {ms: performance.now() - start, sum};
        """

    static func bigChart() -> JSONValue {
        .object([
            "series": .array((0..<3).map { at in
                .object(["name": .string("s\(at)"), "points": .array((0..<400).map { x in
                    .array([.number(Double(x)), .number(Double((x * (at + 3)) % 97))])
                })])
            }),
        ])
    }

    static func ms(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }

    static func summary(_ values: [Double]) -> String {
        "median \(String(format: "%.2f", median(values))) ms of " + values.map { String(format: "%.2f", $0) }.joined(separator: ", ")
    }

    @Test("a 200k-iteration loop and a chart render, timed under each variant, median of five (numbers only)", arguments: variants)
    func timings(variant: CanvasWebRTCVariant) async throws {
        let (panel, ready) = try await Self.panel(variant, template: CanvasTemplateRegistry.builtIn[.chart]!)
        defer { panel.close() }
        try #require(ready, "the chart template should be ready")
        let clock = ContinuousClock()
        var small: [Double] = [], smallSwift: [Double] = [], large: [Double] = [], renders: [Double] = [], bigRenders: [Double] = []
        for _ in 0..<5 {
            small.append(Self.fields(try await panel.evaluate(Self.loop, arguments: ["count": 200_000]))["ms"]?.double ?? .nan)
            smallSwift.append(Self.ms(try await clock.measure { _ = try await panel.evaluate(Self.loop, arguments: ["count": 200_000]) }))
            large.append(Self.fields(try await panel.evaluate(Self.loop, arguments: ["count": 20_000_000], timeout: .seconds(60)))["ms"]?.double ?? .nan)
            renders.append(Self.ms(try await clock.measure { _ = try await panel.render(ChartTemplateTests.lines) }))
            bigRenders.append(Self.ms(try await clock.measure { _ = try await panel.render(Self.bigChart()) }))
        }
        let name = Self.name(variant)
        Self.say("timing variant=\(name) loop 200k iterations (in-page performance.now, 1 ms resolution): \(Self.summary(small))")
        Self.say("timing variant=\(name) loop 200k iterations (Swift clock around the evaluate): \(Self.summary(smallSwift))")
        Self.say("timing variant=\(name) loop 20M iterations (in-page performance.now): \(Self.summary(large))")
        Self.say("timing variant=\(name) chart render 3 series x 3 points (Swift clock, includes the round trip): \(Self.summary(renders))")
        Self.say("timing variant=\(name) chart render 3 series x 400 points (Swift clock): \(Self.summary(bigRenders))")
        #expect((small + smallSwift + large + renders + bigRenders).allSatisfy { $0.isFinite && $0 >= 0 })
    }

    /// The heaviest realistic payload each other template is sent.
    static func workload(_ name: String) throws -> (CanvasTemplate, JSONValue) {
        switch name {
        case "code": return (CanvasTemplateRegistry.builtIn[.code]!, .object(["path": "Sources/Long.swift", "text": .string(CodeTemplateTests.source(2000))]))
        case "diff":
            return (CanvasTemplateRegistry.builtIn[.diff]!, try DiffTemplateTests.data([DiffTemplateTests.longFile("Sources/long.swift", count: 2000, replacedAt: 1200)]))
        case "graph":
            let ids = (0..<100).map { "n\($0)" }
            return (CanvasTemplateRegistry.builtIn[.graph]!, .object([
                "nodes": .array(ids.map { .object(["id": .string($0)]) }),
                "edges": .array(zip(ids, ids.dropFirst()).map { .object(["from": .string($0), "to": .string($1)]) }),
            ]))
        case "timeline":
            return (CanvasTemplateRegistry.builtIn[.timeline]!, .object(["events": .array((0..<500).map {
                .object(["label": .string("e\($0)"), "start": .number(Double($0 * 10)), "end": .number(Double($0 * 10 + 8)), "lane": .string("l\($0 % 5)")])
            })]))
        default:
            let paragraphs = (0..<200).map { "Paragraph \($0) with `code` and **bold** text." }
            let blocks = (0..<20).map { _ in "```swift\n" + CodeTemplateTests.source(20) + "```" }
            return (CanvasTemplateRegistry.builtIn[.markdown]!, .object(["markdown": .string((paragraphs + blocks).joined(separator: "\n\n"))]))
        }
    }

    @Test("the heaviest realistic render of each other template, timed under each variant, median of five (numbers only)", arguments: variants)
    func heavyRenders(variant: CanvasWebRTCVariant) async throws {
        let clock = ContinuousClock()
        for name in ["code", "diff", "graph", "timeline", "markdown"] {
            let (template, data) = try Self.workload(name)
            let (panel, ready) = try await Self.panel(variant, template: template)
            defer { panel.close() }
            try #require(ready, "\(name) should be ready")
            var runs: [Double] = []
            for _ in 0..<5 { runs.append(Self.ms(try await clock.measure { _ = try await panel.render(data, timeout: .seconds(30)) })) }
            Self.say("timing variant=\(Self.name(variant)) heavy \(name) render (Swift clock): \(Self.summary(runs))")
            #expect(runs.allSatisfy { $0.isFinite && $0 >= 0 })
        }
    }

    // MARK: - WebRTC by place

    @Test("under shipped + Lockdown, the five WebRTC constructors are undefined on the page and in both iframe realms")
    func webRTCUndefinedUnderBoth() async throws {
        let panel = try await Self.panel(.shippedPlusLockdown)
        defer { panel.close() }
        try panel.setDocument("<!doctype html><html><body><p>probe</p></body></html>", named: "probe.html")
        try #require(await panel.load(document: "probe.html") == .finished)
        let seen = try await CanvasWebRTCEscapeTests.realms(panel)
        Self.say("webrtc shippedPlusLockdown: \(seen.filter { !$0.key.hasPrefix("page new Function") }.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" })")
        for attempt in ["page window", "page globalThis", "page descriptors up the prototype chain",
                        "about:blank iframe contentWindow", "srcdoc iframe contentWindow"] {
            for name in CanvasWebRTCEscapeTests.constructors {
                #expect(seen["\(attempt): \(name)"] == "undefined", "\(attempt): \(name)")
            }
        }
        #expect(seen["worker"] != nil)
    }

    @Test("Lockdown alone (switch not applied): where the five constructors are undefined, including a Blob worker and an about:blank iframe",
          arguments: [CanvasNetworkLayers.all, []])
    func lockdownAloneByPlace(layers: CanvasNetworkLayers) async throws {
        let panel = try await Self.panel(.lockdownOnly, layers: layers)
        defer { panel.close() }
        try panel.setDocument("<!doctype html><html><body><p>probe</p></body></html>", named: "probe.html")
        try #require(await panel.load(document: "probe.html") == .finished)
        #expect(panel.privateSwitches.peerConnectionDisabled == false, "the private switch is not applied")
        let seen = try await CanvasWebRTCEscapeTests.realms(panel)
        let worker = seen["worker"] ?? "nil"
        Self.say("webrtc lockdownOnly layers=\(layers.isEmpty ? "none" : "all") worker=\(worker)")
        Self.say("webrtc lockdownOnly layers=\(layers.isEmpty ? "none" : "all") scan page=\(seen["scan page"] ?? "nil") "
                 + "scan about:blank iframe=\(seen["scan about:blank iframe"] ?? "nil") scan srcdoc iframe=\(seen["scan srcdoc iframe"] ?? "nil")")
        for name in CanvasWebRTCEscapeTests.constructors {
            #expect(seen["page window: \(name)"] == "undefined", "page window: \(name)")
            #expect(seen["about:blank iframe contentWindow: \(name)"] == "undefined", "about:blank iframe: \(name)")
        }
        if worker.hasPrefix("ran:") {
            let inWorker = try JSONDecoder().decode([String: String].self, from: Data(worker.dropFirst(4).utf8))
            for name in CanvasWebRTCEscapeTests.constructors {
                #expect(inWorker[name] == "undefined", "Blob URL worker self.\(name)")
            }
        } else if !layers.isEmpty {
            Self.say("webrtc lockdownOnly: with every network layer on, the Blob worker is stopped before it can answer: \(worker)")
        } else {
            Issue.record("with no network layer the Blob worker should run under Lockdown: \(worker)")
        }
    }

    @Test("under shipped + Lockdown with no network layer, a Blob worker either does not exist or has no WebRTC constructor")
    func workerUnderBoth() async throws {
        let panel = try await Self.panel(.shippedPlusLockdown, layers: [])
        defer { panel.close() }
        try panel.setDocument("<!doctype html><html><body><p>probe</p></body></html>", named: "probe.html")
        try #require(await panel.load(document: "probe.html") == .finished)
        let worker = try await CanvasWebRTCEscapeTests.realms(panel)["worker"] ?? "nil"
        Self.say("webrtc shippedPlusLockdown layers=none worker=\(worker)")
        if worker.hasPrefix("ran:") {
            let inWorker = try JSONDecoder().decode([String: String].self, from: Data(worker.dropFirst(4).utf8))
            for name in CanvasWebRTCEscapeTests.constructors { #expect(inWorker[name] == "undefined", "worker self.\(name)") }
        } else {
            #expect(worker == "did not start" || worker == "timed out" || worker.hasPrefix("threw:"), "\(worker)")
        }
    }

    // MARK: - The network layers

    /// `CanvasNetworkLayerTests.pageConnections` in `variant`.
    static func pageConnections(_ variant: CanvasWebRTCVariant, layers: CanvasNetworkLayers) async throws -> Int {
        let listener = try TestListener()
        defer { listener.stop() }
        let panel = try await Self.panel(variant, layers: layers)
        defer { panel.close() }
        try #require(await panel.load(template: .selftest) == .finished)
        _ = try await panel.evaluate("""
            try { await fetch(base + '/fetch'); } catch (e) {}
            const timeout = new Promise((resolve) => setTimeout(resolve, 3000));
            await Promise.race([timeout, new Promise((resolve) => {
              const img = new Image();
              img.onload = resolve;
              img.onerror = resolve;
              img.src = base + '/img.png';
              document.body.appendChild(img);
            })]);
            return true;
            """, arguments: ["base": .string("http://127.0.0.1:\(listener.port)")], timeout: .seconds(8))
        try? await Task.sleep(for: .milliseconds(300))
        return listener.connections
    }

    @Test("under shipped + Lockdown a plain fetch and a plain img reach nothing on 127.0.0.1, and with no layer they do (the control)")
    func networkLayersUnderLockdown() async throws {
        let blocked = try await Self.pageConnections(.shippedPlusLockdown, layers: .all)
        let control = try await Self.pageConnections(.shippedPlusLockdown, layers: [])
        Self.say("network shippedPlusLockdown: connections with every layer=\(blocked), with no layer=\(control)")
        #expect(blocked == 0)
        #expect(control >= 2, "the control: both requests reach the listener when no layer is on")
        for layers in [CanvasNetworkLayers.ruleList, .cspHeader, .loadsFromNetworkOff] {
            let alone = try await Self.pageConnections(.shippedPlusLockdown, layers: layers)
            Self.say("network shippedPlusLockdown: connections with layer rawValue=\(layers.rawValue) alone=\(alone)")
        }
    }

    static let kitProbe: StaticString = """
        const out = {d3: typeof d3, sheets: document.styleSheets.length, scripts: document.scripts.length};
        out.scriptLoaded = await new Promise((resolve) => {
          const script = document.createElement('script');
          script.onload = () => resolve('loaded');
          script.onerror = () => resolve('error');
          script.src = selftestScript;
          document.head.appendChild(script);
          setTimeout(() => resolve('timed out'), 3000);
        });
        out.themeVar = getComputedStyle(document.documentElement).getPropertyValue('--natter-size-body').trim();
        return out;
        """

    @Test("under shipped + Lockdown, kit subresources on natter-canvas: still load: scripts, the stylesheet and a late script tag")
    func kitSubresourcesLoad() async throws {
        let (panel, ready) = try await Self.panel(.shippedPlusLockdown, template: CanvasTemplateRegistry.builtIn[.chart]!)
        defer { panel.close() }
        try #require(ready)
        let seen = Self.fields(try await panel.evaluate(Self.kitProbe, arguments: ["selftestScript": .string(CanvasTest.selftestScript)]))
        Self.say("kit subresources under shippedPlusLockdown: \(Self.text(.object(seen)))")
        #expect(seen["d3"] == .string("object") || seen["d3"] == .string("function"))
        #expect(seen["scriptLoaded"] == .string("loaded"))
        #expect(seen["themeVar"] == .string("14px"), "theme.css applied")
        let themed = try await panel.applyTheme(["--natter-background": "#123456"])
        Self.say("kit theme under shippedPlusLockdown: applyTheme returned \(themed)")
        #expect(themed, "theme.js applies natter's tokens")
    }
}
