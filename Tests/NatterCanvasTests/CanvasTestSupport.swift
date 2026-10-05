import Foundation
import NatterCanvas
import NatterProtocol
import Testing

/// Shared helpers for the WKWebView tests. Every wait here suspends with
/// `await`; pumping `RunLoop.main` from a main-actor test deadlocks WebKit
/// (docs/design/2026-09-29-canvas-spike-results.md check 6). No
/// NSApplication and no window: nothing here needs rAF or `visible`.
@MainActor
enum CanvasTest {
    /// A panel over the bundled kit, with a fast heartbeat.
    static func panel(heartbeat: CanvasHeartbeatPolicy = .init(interval: .seconds(60), timeout: .seconds(2)))
        async throws -> CanvasPanel
    {
        try await CanvasPanel.make(kit: .bundled(), heartbeat: heartbeat)
    }

    /// A panel showing `html` as an in-memory document, loaded.
    static func panel(showing html: String, name: String = "test.html") async throws -> CanvasPanel {
        let panel = try await panel()
        try panel.setDocument(html, named: name)
        let result = await panel.load(document: name)
        try #require(result == .finished, "the panel's own document should load")
        return panel
    }

    /// A panel showing the self-test template, after its `ready` arrived.
    static func selftestPanel() async throws -> CanvasPanel {
        let panel = try await panel()
        let result = await panel.load(template: .selftest)
        try #require(result == .finished, "the self-test template should load")
        try #require(await until { panel.statuses.contains(CanvasStatus(kind: .ready)) }, "ready should arrive")
        return panel
    }

    /// A panel showing a built-in template, after its `ready` arrived.
    static func templatePanel(_ name: CanvasTemplateName) async throws -> CanvasPanel {
        let template = try #require(CanvasTemplateRegistry.builtIn[name])
        let panel = try await panel()
        let result = await panel.load(template: template)
        try #require(result == .finished, "the \(name) template should load")
        try #require(await until { panel.statuses.contains(CanvasStatus(kind: .ready)) }, "ready should arrive")
        return panel
    }

    /// Polls `condition` every 10 ms until it holds or `seconds` pass.
    static func until(seconds: Double = 5, _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
        while !condition() {
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    /// `until` for a condition that has to ask the page.
    static func eventually(seconds: Double = 5, _ condition: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
        while await !condition() {
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    /// The kit's self-test script, the one kit `<script src>` test pages use.
    static let selftestScript = "natter-canvas://app/kit/templates/selftest/selftest.js"

    /// A 1×1 PNG.
    static let pngDataURI =
        "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg=="
}

/// Collects a panel's events for assertions.
@MainActor
final class EventLog {
    private(set) var events: [CanvasPanelEvent] = []

    init(_ panel: CanvasPanel) {
        panel.onEvent = { [weak self] in self?.events.append($0) }
    }

    func count(_ match: (CanvasPanelEvent) -> Bool) -> Int {
        events.filter(match).count
    }
}
