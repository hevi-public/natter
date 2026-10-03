import Foundation
import NatterCanvas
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
    }

    @Test("a panel reports both configuration switches applied, and loadsFromNetwork reads back off", .tags(.security))
    func switchesApplied() async throws {
        let panel = try await CanvasTest.panel()
        defer { panel.close() }
        #expect(panel.privateSwitches == CanvasPrivateSwitches(peerConnectionDisabled: true, networkLoadsDisabled: true))
        let readBack = panel.webView.configuration.value(forKey: "loadsFromNetwork") as? Bool
        #expect(readBack == false)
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
