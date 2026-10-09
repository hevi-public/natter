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

/// What a panel does about WebRTC. Production always uses `.shipped`
/// (`peerConnectionEnabled = NO`, ADR 0019 item 9). The other three exist only
/// for natter#220's tests (added 2026-10-09, via `@testable import`): a
/// control showing the ICE probes work with the switch left on, what Lockdown
/// Mode alone does, and the shipped switch plus Lockdown, the configuration
/// ADR 0019 item 3 decides for future `show_html` panels. As with
/// `CanvasNetworkLayers`, there is deliberately no public way to choose one.
enum CanvasWebRTCVariant: Sendable, Equatable {
    /// The shipped panel: the private switch turns WebRTC off.
    case shipped
    /// The switch is not applied, so WebRTC keeps WebKit's default, on.
    case leftOn
    /// The switch is not applied; public `isLockdownModeEnabled` is on instead.
    case lockdownOnly
    /// The private switch is applied and public `isLockdownModeEnabled` is on
    /// too, as a second layer (natter#220, the spike of 2026-10-09 that asks
    /// whether the templates still work under Lockdown Mode). Not shipped.
    case shippedPlusLockdown
}

/// Builds one panel's `WKWebViewConfiguration` with every containment layer
/// of ADR 0019 item 2 in place.
@MainActor
enum CanvasConfiguration {
    static let natterWorld = WKContentWorld.world(name: CanvasStatusBridge.worldName)

    static func make(
        scheme: CanvasSchemeHandler, rules: WKContentRuleList, receiver: CanvasStatusReceiver,
        layers: CanvasNetworkLayers = .all, webRTC: CanvasWebRTCVariant = .shipped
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
        if webRTC == .lockdownOnly || webRTC == .shippedPlusLockdown { configuration.defaultWebpagePreferences.isLockdownModeEnabled = true }
        let switches = CanvasPrivateSwitches(
            peerConnectionDisabled: (webRTC == .shipped || webRTC == .shippedPlusLockdown) && PrivateWebKit.disablePeerConnection(configuration.preferences),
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
