import AppKit
@testable import NatterApp
import NatterCanvas
import NatterProtocol

/// A canvas panel with no web view behind it (natter#206 phase B): records
/// what `CanvasPanels` asked of it, and lets a test play the page's part by
/// sending events through `onEvent`.
@MainActor
final class StubCanvasHost: CanvasPanelHosting {
    let view = NSView()
    var onEvent: (CanvasPanelEvent) -> Void = { _ in }
    private(set) var loaded: [String] = []
    private(set) var rendered: [JSONValue] = []
    private(set) var steps: [JSONValue] = []
    private(set) var themesApplied = 0
    private(set) var isMonitoring = false
    private(set) var isClosed = false

    func load(template: CanvasTemplate, timeout: Duration) async -> CanvasLoadResult {
        loaded.append(template.id)
        return .finished
    }

    func render(_ data: JSONValue, timeout: Duration) async throws -> JSONValue {
        rendered.append(data)
        onEvent(.status(CanvasStatus(kind: .rendered)))
        return .null
    }

    func step(_ payload: JSONValue, timeout: Duration) async throws -> JSONValue {
        steps.append(payload)
        return .null
    }

    func applyTheme(_ tokens: [String: String], timeout: Duration) async throws -> Bool {
        themesApplied += 1
        return true
    }

    func startMonitoring() { isMonitoring = true }

    func close() { isClosed = true }

    /// A store whose every panel is a stub, each kept in `made` in order.
    static func store(recording made: StubCanvasHosts = StubCanvasHosts()) -> CanvasPanels {
        CanvasPanels(factory: {
            let host = StubCanvasHost()
            made.hosts.append(host)
            return host
        }, theme: { ["appearance": "light"] })
    }

    /// A diff panel over stubs (natter#214), each kept in `made` in order.
    static func diffPanel(_ name: String, recording made: StubCanvasHosts = StubCanvasHosts()) -> DiffCanvasPanel {
        DiffCanvasPanel(name: name, factory: {
            let host = StubCanvasHost()
            made.hosts.append(host)
            return host
        }, theme: { ["appearance": "light"] })
    }
}

/// The stubs a store made, oldest first.
@MainActor
final class StubCanvasHosts {
    var hosts: [StubCanvasHost] = []
}
