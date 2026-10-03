import Foundation
import WebKit

/// The three layers that each block a network load on their own (spike
/// check 2, 2026-09-29). Production always uses `.all`; the subsets exist
/// only so `CanvasNetworkLayerTests` (via `@testable import`) can show each
/// layer blocking alone. There is deliberately no public way to drop one.
struct CanvasNetworkLayers: OptionSet, Sendable {
    let rawValue: Int
    static let ruleList = CanvasNetworkLayers(rawValue: 1 << 0)
    static let cspHeader = CanvasNetworkLayers(rawValue: 1 << 1)
    static let loadsFromNetworkOff = CanvasNetworkLayers(rawValue: 1 << 2)
    static let all: CanvasNetworkLayers = [.ruleList, .cspHeader, .loadsFromNetworkOff]
}

/// Builds one panel's `WKWebViewConfiguration` with every containment layer
/// of ADR 0019 item 2 in place.
@MainActor
enum CanvasConfiguration {
    static let natterWorld = WKContentWorld.world(name: CanvasStatusBridge.worldName)

    static func make(
        scheme: CanvasSchemeHandler, rules: WKContentRuleList, receiver: CanvasStatusReceiver,
        layers: CanvasNetworkLayers = .all
    ) -> (WKWebViewConfiguration, CanvasPrivateSwitches) {
        let configuration = WKWebViewConfiguration()
        // (d) nothing survives the panel. No WKProcessPool per panel: the
        // macOS 27 SDK says extra pools have no effect (spike, 2026-09-29).
        configuration.websiteDataStore = .nonPersistent()
        // (a), (b), (c): only natter-canvas: loads, from the scheme handler.
        configuration.setURLSchemeHandler(scheme, forURLScheme: CanvasPolicy.scheme)
        if layers.contains(.ruleList) { configuration.userContentController.add(rules) }
        scheme.sendsContentSecurityPolicy = layers.contains(.cspHeader)
        // (f): no popups even before the UI delegate is asked, no AirPlay.
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.allowsAirPlayForMediaPlayback = false
        installStatusBridge(configuration.userContentController, receiver: receiver)
        let switches = CanvasPrivateSwitches(
            peerConnectionDisabled: PrivateWebKit.disablePeerConnection(configuration.preferences),
            networkLoadsDisabled: layers.contains(.loadsFromNetworkOff) && PrivateWebKit.disableNetworkLoads(configuration),
            // (g): a clipboard read is refused with no native "Paste" prompt.
            domPasteRequestsDisabled: PrivateWebKit.disableDOMPasteRequests(configuration.preferences))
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
