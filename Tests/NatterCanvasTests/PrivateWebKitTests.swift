import Foundation
@testable import NatterCanvas
import Testing

/// The guarded private switches Hevi decided to keep on 2026-10-03 (ADR
/// 0019 item 9). These FAIL, never skip, when WebKit stops offering a
/// selector, so a macOS update that removes one is caught here rather than
/// by a containment layer silently going missing.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct PrivateWebKitTests {
    @Test("every private selector natter relies on still exists", .tags(.security))
    func selectorsExist() {
        let available = PrivateWebKit.availability()
        #expect(available.peerConnectionSetter, "WKPreferences \(PrivateWebKit.peerConnectionSetter) is gone")
        #expect(available.loadsFromNetworkSetter, "WKWebViewConfiguration \(PrivateWebKit.loadsFromNetworkSetter) is gone")
        #expect(available.killAndReset, "WKWebView \(PrivateWebKit.killAndResetSelector) is gone")
        #expect(available.webProcessIdentifier, "WKWebView \(PrivateWebKit.webProcessIdentifierGetter) is gone")
        #expect(available.domPasteRequestsFeature, "WKPreferences feature \(PrivateWebKit.domPasteRequestsFeature) is gone")
    }

    @Test(
        "a panel reports every configuration switch applied, and each reads back off from the web view",
        .tags(.security))
    func switchesApplied() async throws {
        let panel = try await CanvasTest.panel()
        defer { panel.close() }
        #expect(panel.privateSwitches == CanvasPrivateSwitches(
            peerConnectionDisabled: true, networkLoadsDisabled: true, domPasteRequestsDisabled: true))
        let readBack = panel.webView.configuration.value(forKey: "loadsFromNetwork") as? Bool
        #expect(readBack == false)
        let preferences = panel.webView.configuration.preferences
        #expect(PrivateWebKit.isEnabled(PrivateWebKit.domPasteRequestsFeature, in: preferences) == false)
    }

    /// The two WebKit preferences that would hand a page the pasteboard with
    /// no prompt at all must keep their default, off (ADR 0019 item 2(g)).
    @Test("the preferences that would grant a clipboard read without asking stay off", .tags(.security))
    func clipboardGrantsStayOff() async throws {
        let panel = try await CanvasTest.panel()
        defer { panel.close() }
        let preferences = panel.webView.configuration.preferences
        for key in ["domPasteAllowed", "javaScriptCanAccessClipboard"] {
            try #require(preferences.responds(to: NSSelectorFromString("_\(key)")), "WKPreferences _\(key) is gone")
            #expect(preferences.value(forKey: key) as? Bool == false, "\(key)")
        }
    }

    @Test("WebRTC's constructors are undefined in a panel", .tags(.security))
    func webRTCIsUndefined() async throws {
        let panel = try await CanvasTest.selftestPanel()
        defer { panel.close() }
        let seen = try await panel.evaluate(
            "return [typeof RTCPeerConnection, typeof RTCDataChannel, typeof RTCSessionDescription].join(',');")
        #expect(seen == .string("undefined,undefined,undefined"))
    }
}
