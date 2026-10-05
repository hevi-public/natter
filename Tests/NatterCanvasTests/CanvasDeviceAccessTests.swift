import AppKit
import Foundation
import NatterCanvas
import NatterProtocol
import Synchronization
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

    /// With WebKit's default, a clipboard read from script that carries a
    /// user gesture (every `callAsyncJavaScript` call does) pops up a native
    /// "Paste" menu and waits for the user to click it; clicking it hands the
    /// real pasteboard to the page. That menu showed on the owner's screen
    /// while tests ran, and its nested tracking loop ended the test process
    /// with exit status 0 (2026-10-03; Sources/NatterCanvas/README.md, "Open
    /// hazards"). With `DOMPasteAccessRequestsEnabled` off, WebKit refuses at
    /// once and asks no one: a pending read is a failure here, not a pass.
    @Test("a clipboard read from script is refused at once, with no paste menu", .tags(.security))
    func clipboardReadIsRefusedWithoutAPrompt() async throws {
        let panel = try await CanvasTest.selftestPanel()
        defer { panel.close() }
        let menus = MenuTrackingCount()
        let read = await Self.outcome(of: panel) {
            try await $0.evaluate(
                "return await navigator.clipboard.readText().then(() => 'read', (error) => 'denied:' + error.name);")
        }
        #expect(read == "denied:NotAllowedError", "readText: \(read)")
        let paste = await Self.outcome(of: panel) { try await $0.evaluate("return document.execCommand('paste');") }
        #expect(paste == "false", "execCommand('paste'): \(paste)")
        #expect(menus.count == 0, "a native menu began tracking during the clipboard reads")
        #expect(await panel.isResponsive())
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

/// Counts `NSMenu.didBeginTrackingNotification` while alive. WebKit's paste
/// prompt is an `NSMenu` popped up over the web view (seen in backtraces,
/// 2026-10-03); whether that pop-up posts this notification was not
/// observed, so the prompt rejection above is the primary check.
final class MenuTrackingCount {
    private let observer: NSObjectProtocol
    private let counter = Counter()
    var count: Int { counter.value }

    init() {
        observer = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil
        ) { [counter] _ in counter.increment() }
    }

    deinit { NotificationCenter.default.removeObserver(observer) }

    private final class Counter: Sendable {
        private let storage = Mutex(0)
        var value: Int { storage.withLock { $0 } }
        func increment() { storage.withLock { $0 += 1 } }
    }
}
