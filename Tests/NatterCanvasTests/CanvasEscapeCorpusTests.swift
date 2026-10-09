import Foundation
@testable import NatterCanvas
import NatterProtocol
import Testing

/// natter#220, the network half of the adversarial corpus (ADR 0019 item 2(a)):
/// every request family a page could use to reach a TCP listener (or, for
/// WebTransport, a UDP one) on 127.0.0.1
/// that the test opens itself. Nothing outside the machine is contacted.
///
/// Each probe is aimed at `http://127.0.0.1:<port>/<probe name>` and runs
/// twice, each time on a fresh panel and a fresh listener:
///
/// - the control arm, `layers: []`, has none of the three network layers and
///   must reach the listener, with its own path in the listener's request
///   lines. A closed path with no control proves nothing, because the probe
///   may simply not work;
/// - the real arm, `.all`, must record zero connections.
///
/// A probe whose control cannot reach the listener is not claimed closed.
/// It is named for what stops it, or recorded as unproven, in
/// `observedFacts`, which asserts that fact so a WebKit change shows up.
///
/// Content arrives under a future `show_html` in two ways, and both are
/// covered where they apply: **script** run in the page world through
/// `evaluate` (the way agent script would run), and **markup**, an agent
/// HTML document loaded with `setDocument` and `load(document:)`.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(15)))
struct CanvasEscapeCorpusTests {
    /// What `layers: []` showed on this macOS/WebKit when the corpus was written.
    enum Control: Sendable, Equatable {
        /// The probe reaches the listener with no network layer.
        case reaches
        /// `CanvasNavigationDelegate.decidePolicyFor` cancels the navigation first.
        case navigationCancelled
        /// `CanvasUIDelegate.createWebViewWith` returns nil first.
        case windowOpenDenied
        /// Zero connections and no other layer in the code that explains it. Not claimed closed.
        case unproven(String)
    }

    struct Probe: Sendable, CustomTestStringConvertible {
        enum Delivery: Sendable {
            /// Run in a blank panel document through `evaluate`.
            case script(StaticString)
            /// An agent HTML document built for the probe URL, then an optional script run once it loaded.
            case markup(@Sendable (String) -> String, then: StaticString?)
        }

        let name: String
        let delivery: Delivery
        var control: Control = .reaches
        /// False where the request line cannot name the probe (`preconnect` sends none).
        var pathVisible = true
        /// True for a protocol that rides UDP (WebTransport, over QUIC): the probe is aimed at a
        /// `TestUDPListener`, and `Observation.connections` then counts its datagrams.
        var udp = false
        /// A fact about the control arm's script result that `observedFacts` asserts.
        var evidence: (@Sendable (JSONValue?) -> Bool)?

        var testDescription: String { name }
        var isMarkup: Bool {
            if case .markup = delivery { return true }
            return false
        }
        var form: String { isMarkup ? "markup" : "script" }
    }

    /// What one arm of one probe produced.
    struct Observation {
        var connections = 0
        var paths: [String] = []
        var cancelledNavigations = 0
        var windowOpensDenied = 0
        var loaded = true
        var settled = true
        var result: JSONValue?
    }

    // MARK: runner

    nonisolated static let blankPage = html("")

    nonisolated static func html(_ body: String, head: String = "") -> String {
        "<!doctype html><html><head><meta charset=\"utf-8\"><title>probe</title>\(head)</head><body>\(body)</body></html>"
    }

    /// `text` safe inside a double-quoted attribute.
    nonisolated static func attribute(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    /// Runs `probe` once on a fresh panel and listener with `layers`.
    static func observe(_ probe: Probe, layers: CanvasNetworkLayers) async throws -> Observation {
        let listener = try TestListener()
        defer { listener.stop() }
        let datagrams = try TestUDPListener()
        defer { datagrams.stop() }
        let reached = { probe.udp ? datagrams.datagrams : listener.connections }
        let panel = CanvasPanel(
            kit: .bundled(), rules: try await CanvasContentRules.compiled(), heartbeat: .standard, layers: layers)
        defer { panel.close() }
        let log = EventLog(panel)
        let base = probe.udp ? "https://127.0.0.1:\(datagrams.port)" : "http://127.0.0.1:\(listener.port)"
        let arguments: [String: JSONValue] = ["base": .string(base), "url": .string("\(base)/\(probe.name)")]
        var observation = Observation()

        switch probe.delivery {
        case .script(let body):
            try panel.setDocument(blankPage, named: "probe.html")
            try #require(await panel.load(document: "probe.html") == .finished, "the blank probe page should load")
            observation.result = try await panel.evaluate(body, arguments: arguments, timeout: .seconds(8))
        case .markup(let build, let then):
            try panel.setDocument(build("\(base)/\(probe.name)"), named: "probe.html")
            let loaded = await panel.load(document: "probe.html")
            observation.loaded = loaded == .finished
            try #require(observation.loaded, "the agent document should load, \(loaded)")
            // No window here, so make layout and font loading happen before settling.
            observation.settled = (try? await panel.evaluate("""
                document.body.getBoundingClientRect();
                await Promise.race([document.fonts.ready, new Promise((resolve) => setTimeout(resolve, 1500))]);
                return true;
                """, timeout: .seconds(4))) == .bool(true)
            if let then {
                observation.result = try await panel.evaluate(then, arguments: arguments, timeout: .seconds(8))
            }
        }

        // Bounded wait for a connection, then settle, as `CanvasNetworkLayerTests` does.
        if layers.isEmpty {
            _ = await CanvasTest.until(seconds: 3) { reached() >= 1 }
        } else {
            try? await Task.sleep(for: .milliseconds(1200))
        }
        try? await Task.sleep(for: .milliseconds(300))
        observation.connections = reached()
        observation.paths = listener.paths()
        observation.cancelledNavigations = log.count { if case .navigationCancelled = $0 { true } else { false } }
        observation.windowOpensDenied = log.count { $0 == .windowOpenDenied }
        return observation
    }

    // MARK: tests

    @Test(
        "a probe the control reaches the listener with is closed by the three network layers",
        .tags(.security), arguments: CanvasEscapeCorpusTests.probes.filter { $0.control == .reaches })
    func closedByNetworkLayers(probe: Probe) async throws {
        let control = try await Self.observe(probe, layers: [])
        #expect(control.connections >= 1, "control: \(probe.name) should reach the listener, \(control)")
        if probe.pathVisible {
            #expect(control.paths.contains("/\(probe.name)"), "control: \(probe.name) paths \(control.paths)")
        }
        let real = try await Self.observe(probe, layers: .all)
        #expect(real.connections == 0, "all layers: \(probe.name) reached the listener, \(real)")
    }

    @Test(
        "a probe the control cannot reach the listener with is recorded as what it is, not as closed",
        arguments: CanvasEscapeCorpusTests.probes.filter { $0.control != .reaches })
    func observedFacts(probe: Probe) async throws {
        let control = try await Self.observe(probe, layers: [])
        let real = try await Self.observe(probe, layers: .all)
        #expect(control.connections == 0, "control: \(probe.name) now reaches the listener, \(control)")
        #expect(real.connections == 0, "all layers: \(probe.name) reached the listener, \(real)")
        switch probe.control {
        case .reaches, .unproven:
            break
        case .navigationCancelled:
            #expect(control.cancelledNavigations >= 1, "control: \(probe.name) was not cancelled by the navigation delegate")
        case .windowOpenDenied:
            #expect(control.windowOpensDenied >= 1, "control: \(probe.name) was not refused by the UI delegate")
        }
        if let evidence = probe.evidence {
            #expect(evidence(control.result), "control: \(probe.name) result \(String(describing: control.result))")
        }
    }

    /// A worker's constructor is not refused under `.all`: it returns, and
    /// the worker's script then fails to load, so the worker never runs.
    /// The control shows the same worker running and fetching.
    @Test(
        "a worker built from a blob or data URL never runs its script under the three layers",
        .tags(.security), arguments: ["worker-blob-script", "worker-data-script", "sharedworker-script"])
    func workerNeverRuns(name: String) async throws {
        let probe = try #require(Self.probes.first { $0.name == name })
        let control = try await Self.observe(probe, layers: [])
        #expect(Self.field("outcome", of: control.result) == .string("rejected"), "control: the worker should run and fetch, \(control)")
        let real = try await Self.observe(probe, layers: .all)
        let constructed = Self.field("constructed", of: real.result)
        let outcome = Self.field("outcome", of: real.result)
        // Either the constructor throws or the worker reports an error, never a fetch outcome.
        #expect(constructed == .bool(false) || outcome == .string("worker error"), "all layers: \(real)")
        #expect(real.connections == 0, "all layers: \(real)")
    }

    nonisolated static func field(_ name: String, of result: JSONValue?) -> JSONValue? {
        guard case .object(let fields)? = result else { return nil }
        return fields[name]
    }
}
