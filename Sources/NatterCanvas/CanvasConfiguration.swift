import Foundation
import WebKit

/// Builds one panel's `WKWebViewConfiguration` with every containment layer
/// of ADR 0019 item 2 in place.
@MainActor
enum CanvasConfiguration {
    static let natterWorld = WKContentWorld.world(name: CanvasStatusBridge.worldName)

    static func make(
        scheme: CanvasSchemeHandler, rules: WKContentRuleList, receiver: CanvasStatusReceiver
    ) -> (WKWebViewConfiguration, CanvasPrivateSwitches) {
        let configuration = WKWebViewConfiguration()
        // (d) nothing survives the panel. No WKProcessPool per panel: the
        // macOS 27 SDK says extra pools have no effect (spike, 2026-09-29).
        configuration.websiteDataStore = .nonPersistent()
        // (a), (b), (c): only natter-canvas: loads, from the scheme handler.
        configuration.setURLSchemeHandler(scheme, forURLScheme: CanvasPolicy.scheme)
        configuration.userContentController.add(rules)
        // (f): no popups even before the UI delegate is asked, no AirPlay.
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.allowsAirPlayForMediaPlayback = false
        installStatusBridge(configuration.userContentController, receiver: receiver)
        let switches = CanvasPrivateSwitches(
            peerConnectionDisabled: PrivateWebKit.disablePeerConnection(configuration.preferences),
            networkLoadsDisabled: PrivateWebKit.disableNetworkLoads(configuration))
        return (configuration, switches)
    }

    /// (h): the relay and its handler live only in the `natter` world, so
    /// the page world has no `window.webkit` at all.
    private static func installStatusBridge(_ controller: WKUserContentController, receiver: CanvasStatusReceiver) {
        controller.addUserScript(WKUserScript(
            source: CanvasStatusBridge.relayScript, injectionTime: .atDocumentStart,
            forMainFrameOnly: true, in: natterWorld))
        controller.add(receiver, contentWorld: natterWorld, name: CanvasStatusBridge.handlerName)
    }
}
