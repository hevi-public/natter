import AppKit
import Foundation
import NatterCanvas
import NatterProtocol
import Testing

/// ADR 0019 item 2(f), (g): a page reaches no microphone or camera and
/// cannot read the pasteboard. Nothing here writes the pasteboard: these
/// tests run on the owner's machine.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct CanvasDeviceAccessTests {
    /// WebKit holds a `getUserMedia` request pending while the page is
    /// hidden and never asks the UI delegate (measured 2026-10-03, macOS
    /// 27.0), so this test makes the page visible: an offscreen window plus
    /// the private `windowOcclusionDetectionEnabled = false`, test-only as
    /// in the spike (docs/design/2026-09-29-canvas-spike-results.md check 6).
    static func showOffscreen(_ panel: CanvasPanel) throws -> NSWindow {
        try #require(panel.webView.responds(to: NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")))
        panel.webView.setValue(false, forKey: "windowOcclusionDetectionEnabled")
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 400, height: 300),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = panel.webView
        window.orderFrontRegardless()
        return window
    }

    @Test("getUserMedia reaches the UI delegate and is denied", .tags(.security))
    func mediaCaptureIsDenied() async throws {
        let panel = try await CanvasTest.selftestPanel()
        let window = try Self.showOffscreen(panel)
        defer { window.close(); panel.close() }
        let log = EventLog(panel)
        #expect(await CanvasTest.eventually { (try? await panel.evaluate("return document.visibilityState;")) == .string("visible") })
        let outcome = try await panel.evaluate("""
            const timeout = new Promise((resolve) => setTimeout(() => resolve('timeout'), 3000));
            const ask = navigator.mediaDevices.getUserMedia({audio: true})
                .then(() => 'granted', (error) => 'denied:' + error.name);
            return await Promise.race([ask, timeout]);
            """, timeout: .seconds(5))
        #expect(outcome == .string("denied:NotAllowedError"))
        #expect(log.count { $0 == .mediaCaptureDenied } == 1)
    }

    /// Measured 2026-10-03 (macOS 27.0): `navigator.clipboard.readText()`
    /// and `document.execCommand('paste')` never settle; the WebContent
    /// process waits for a paste confirmation no one gives, and the page
    /// stops answering. The read yields nothing, and the panel's recovery
    /// brings it back. So "nothing" here is a timeout or a rejection, never data.
    @Test("a clipboard read from script yields nothing, and the panel recovers", .tags(.security))
    func clipboardReadYieldsNothing() async throws {
        let panel = try await CanvasTest.selftestPanel()
        defer { panel.close() }
        let read = await Self.outcome(of: panel) {
            try await $0.evaluate(
                "return await navigator.clipboard.readText().then(() => 'read', (error) => 'denied:' + error.name);",
                timeout: .seconds(2))
        }
        #expect(read == "timedOut" || read.hasPrefix("denied:"), "readText: \(read)")
        #expect(await panel.recover())
        let paste = await Self.outcome(of: panel) {
            try await $0.evaluate("return document.execCommand('paste');", timeout: .seconds(2))
        }
        #expect(paste == "timedOut" || paste == "false", "execCommand('paste'): \(paste)")
        #expect(await panel.recover())
    }

    /// A probe's result as a short string: the JS value, or the Swift error.
    static func outcome(of panel: CanvasPanel, _ probe: (CanvasPanel) async throws -> JSONValue) async -> String {
        do {
            switch try await probe(panel) {
            case .string(let text): return text
            case .bool(let flag): return String(flag)
            case let other: return "\(other)"
            }
        } catch let error as CanvasEvaluationError where error == .timedOut {
            return "timedOut"
        } catch {
            return "\(error)"
        }
    }
}
