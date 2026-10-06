import AppKit
import Foundation
@testable import NatterApp
import NatterCanvas
import NatterPersistence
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
    /// Its clock stands still at `StubCanvasHost.shownAt` unless a test passes
    /// one, so a `CanvasPanelState` can be compared against a literal
    /// (natter#228).
    static func store(
        recording made: StubCanvasHosts = StubCanvasHosts(),
        now: (@MainActor () -> Date)? = nil,
        archiveStore: CanvasArchiveStore? = nil
    ) -> CanvasPanels {
        let clock = now ?? { StubCanvasHost.shownAt }
        return CanvasPanels(factory: {
            let host = StubCanvasHost()
            made.hosts.append(host)
            return host
        }, theme: { ["appearance": "light"] }, now: clock, archiveStore: archiveStore)
    }

    /// The one instant a stub store's clock reads.
    static let shownAt = Date(timeIntervalSince1970: 1_000_000)

    /// A clock that moves one second on every reading, for a test that cares
    /// which panel was shown when.
    static func tickingClock() -> @MainActor () -> Date {
        let ticks = Ticks()
        return {
            ticks.count += 1
            return shownAt.addingTimeInterval(TimeInterval(ticks.count))
        }
    }

    @MainActor
    private final class Ticks {
        var count = 0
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
