import Foundation
import NatterCanvas
import Testing

/// ADR 0019 item 2(e), (f): nothing but the panel's own load navigates, and
/// no page opens a window.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct CanvasNavigationTests {
    @Test(
        "assigning location to another canvas document or to https: is cancelled", .tags(.security),
        arguments: ["natter-canvas://app/panel/other.html", "https://example.com/"])
    func locationAssignmentIsCancelled(target: String) async throws {
        let panel = try await CanvasTest.selftestPanel()
        defer { panel.close() }
        try panel.setDocument("<p>other</p>", named: "other.html")
        let log = EventLog(panel)
        let before = panel.webView.url
        _ = try await panel.evaluate("location.href = target; return true;", arguments: ["target": .string(target)])
        let cancelled = await CanvasTest.until { log.count { if case .navigationCancelled = $0 { true } else { false } } == 1 }
        #expect(cancelled)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(panel.webView.url == before)
        #expect(try await panel.evaluate("return document.documentElement.dataset.kitScript;") == .string("ran"))
    }

    @Test("window.open returns null and opens nothing", .tags(.security))
    func windowOpenIsDenied() async throws {
        let panel = try await CanvasTest.selftestPanel()
        defer { panel.close() }
        let log = EventLog(panel)
        let result = try await panel.evaluate(
            "return window.open('natter-canvas://app/kit/templates/selftest/index.html') === null;")
        #expect(result == .bool(true))
        // WebKit asks the UI delegate even with javaScriptCanOpenWindowsAutomatically
        // off (measured 2026-10-03), so the delegate's refusal is the layer under test.
        #expect(log.count { $0 == .windowOpenDenied } == 1)
    }
}
