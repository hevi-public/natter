import Darwin
import Foundation
import WebKit

/// Every private WebKit API natter uses, and nothing else private anywhere.
///
/// ADR 0019 item 9 "Adopted switches": Hevi decided on 2026-10-03 to keep all
/// three guarded private switches (natter is not an App Store app; the cost
/// is fragility across macOS updates). A fourth, the DOM paste request
/// switch, was added the same day for item 2(g) (see `domPasteRequestsFeature`). Each one is used only after
/// `responds(to:)`, because an unknown KVC key raises an Objective-C
/// exception that aborts the process (spike, 2026-09-29). Whether each was
/// applied is returned, so it can be traced and tested;
/// `PrivateWebKitTests` FAILS, never skips, when a selector disappears.
///
/// All measured on macOS 27.0 (26A428), WebKit 22625.1.29.11.27, 2026-09-29
/// (`docs/design/2026-09-29-canvas-spike-results.md`).
@MainActor
public enum PrivateWebKit {
    /// `-[WKPreferences _setPeerConnectionEnabled:]`, reached by KVC key
    /// `peerConnectionEnabled`. NO leaves `RTCPeerConnection`,
    /// `RTCDataChannel` and `RTCSessionDescription` undefined (spike check 3).
    public static let peerConnectionSetter = "_setPeerConnectionEnabled:"

    /// `-[WKWebViewConfiguration _setLoadsFromNetwork:]`, KVC key
    /// `loadsFromNetwork`. NO blocked a plain `fetch` and `<img>` to
    /// 127.0.0.1 while `natter-canvas:` kept loading (spike check 2):
    /// defence in depth under the rule list and the CSP.
    public static let loadsFromNetworkSetter = "_setLoadsFromNetwork:"

    /// `-[WKWebView _killWebContentProcessAndResetState]`: kills a hung
    /// panel's WebContent process, idle or spinning; the public
    /// `webViewWebContentProcessDidTerminate` fires within 1 ms and a reload
    /// takes about 50 ms (spike check 5). `_killWebContentProcess` is NOT
    /// used: on macOS 27.0 it neither kills nor leaves the view usable.
    public static let killAndResetSelector = "_killWebContentProcessAndResetState"

    /// `-[WKWebView _webProcessIdentifier]`, the WebContent pid: the SIGKILL
    /// fallback when the kill selector is missing (spike check 5).
    public static let webProcessIdentifierGetter = "_webProcessIdentifier"

    /// `DOMPasteAccessRequestsEnabled`, an internal WebKit feature set
    /// through `+[WKPreferences _features]` and
    /// `-[WKPreferences _setEnabled:forFeature:]`. On (WebKit's default), a
    /// clipboard read from script that carries a user gesture, which every
    /// `callAsyncJavaScript` call and every real click does, makes the UI
    /// process pop up a native "Paste" menu and wait for the user; clicking it
    /// hands the real pasteboard to the page. Off, WebKit refuses the request
    /// without asking: `readText()` rejects with `NotAllowedError` and
    /// `execCommand('paste')` returns false (ADR 0019 item 2(g), measured on
    /// macOS 27.0.1, 2026-10-03). The menu's nested tracking loop also ended
    /// test processes with exit status 0 (Sources/NatterCanvas/README.md,
    /// "Open hazards"). WKUIDelegate has no public or private paste delegate
    /// method on macOS 27.0 (`WKUIDelegatePrivate` lists none, 2026-10-03).
    public static let domPasteRequestsFeature = "DOMPasteAccessRequestsEnabled"
    public static let featuresGetter = "_features"
    public static let setFeatureSelector = "_setEnabled:forFeature:"
    public static let isFeatureEnabledSelector = "_isEnabledForFeature:"

    /// Whether each private selector exists on this WebKit.
    public struct Availability: Sendable, Equatable {
        public let peerConnectionSetter: Bool
        public let loadsFromNetworkSetter: Bool
        public let killAndReset: Bool
        public let webProcessIdentifier: Bool
        /// The feature list, its setter and getter, and the paste feature in it.
        public let domPasteRequestsFeature: Bool
    }

    public static func availability() -> Availability {
        let configuration = WKWebViewConfiguration()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        return Availability(
            peerConnectionSetter: configuration.preferences.responds(to: NSSelectorFromString(peerConnectionSetter)),
            loadsFromNetworkSetter: configuration.responds(to: NSSelectorFromString(loadsFromNetworkSetter)),
            killAndReset: webView.responds(to: NSSelectorFromString(killAndResetSelector)),
            webProcessIdentifier: webView.responds(to: NSSelectorFromString(webProcessIdentifierGetter)),
            domPasteRequestsFeature: configuration.preferences.responds(to: NSSelectorFromString(setFeatureSelector))
                && configuration.preferences.responds(to: NSSelectorFromString(isFeatureEnabledSelector))
                && feature(domPasteRequestsFeature) != nil)
    }

    /// Turns WebRTC off. Returns whether the switch was applied.
    static func disablePeerConnection(_ preferences: WKPreferences) -> Bool {
        guard preferences.responds(to: NSSelectorFromString(peerConnectionSetter)) else { return false }
        preferences.setValue(false, forKey: "peerConnectionEnabled")
        return true
    }

    /// Turns engine-level network loads off. Returns whether it was applied.
    static func disableNetworkLoads(_ configuration: WKWebViewConfiguration) -> Bool {
        guard configuration.responds(to: NSSelectorFromString(loadsFromNetworkSetter)) else { return false }
        configuration.setValue(false, forKey: "loadsFromNetwork")
        return true
    }

    /// Turns DOM paste requests off, so a clipboard read is refused with no
    /// prompt. Returns whether it was applied and reads back off.
    static func disableDOMPasteRequests(_ preferences: WKPreferences) -> Bool {
        let setter = NSSelectorFromString(setFeatureSelector)
        guard preferences.responds(to: setter), let feature = feature(domPasteRequestsFeature) else { return false }
        typealias SetEnabled = @convention(c) (AnyObject, Selector, ObjCBool, AnyObject) -> Void
        unsafeBitCast(preferences.method(for: setter), to: SetEnabled.self)(preferences, setter, false, feature)
        return isEnabled(domPasteRequestsFeature, in: preferences) == false
    }

    /// A feature's value in `preferences` (`_isEnabledForFeature:`); nil
    /// when the selector or the feature is missing.
    static func isEnabled(_ key: String, in preferences: WKPreferences) -> Bool? {
        let getter = NSSelectorFromString(isFeatureEnabledSelector)
        guard preferences.responds(to: getter), let feature = feature(key) else { return nil }
        typealias IsEnabled = @convention(c) (AnyObject, Selector, AnyObject) -> ObjCBool
        return unsafeBitCast(preferences.method(for: getter), to: IsEnabled.self)(preferences, getter, feature).boolValue
    }

    /// The `_WKFeature` whose `key` is `key`, from `+[WKPreferences _features]`.
    static func feature(_ key: String) -> NSObject? {
        let getter = NSSelectorFromString(featuresGetter)
        let preferencesClass: AnyObject = WKPreferences.self
        guard preferencesClass.responds(to: getter),
              let features = preferencesClass.perform(getter)?.takeUnretainedValue() as? [NSObject]
        else { return nil }
        return features.first { $0.responds(to: NSSelectorFromString("key")) && ($0.value(forKey: "key") as? String) == key }
    }

    /// Reads `loadsFromNetwork` back from a web view's own configuration copy
    /// (`_loadsFromNetwork`), so a setting that did not stick shows.
    static func loadsFromNetwork(_ configuration: WKWebViewConfiguration) -> Bool? {
        guard configuration.responds(to: NSSelectorFromString("_loadsFromNetwork")) else { return nil }
        return (configuration.value(forKey: "loadsFromNetwork") as? NSNumber)?.boolValue
    }

    static func webProcessIdentifier(_ webView: WKWebView) -> pid_t? {
        guard webView.responds(to: NSSelectorFromString(webProcessIdentifierGetter)),
              let pid = (webView.value(forKey: webProcessIdentifierGetter) as? NSNumber)?.int32Value,
              pid > 0, pid != getpid()
        else { return nil }
        return pid
    }

    /// Kills the panel's WebContent process: the reset-state selector, else
    /// SIGKILL of its pid. Nil when neither was possible.
    static func killWebContentProcess(_ webView: WKWebView) -> CanvasKillMethod? {
        if webView.responds(to: NSSelectorFromString(killAndResetSelector)) {
            _ = webView.perform(NSSelectorFromString(killAndResetSelector))
            return .resetState
        }
        guard let pid = webProcessIdentifier(webView), kill(pid, SIGKILL) == 0 else { return nil }
        return .sigkill(pid: pid)
    }
}

/// How a panel's WebContent process was killed.
public enum CanvasKillMethod: Sendable, Equatable {
    case resetState
    case sigkill(pid: Int32)
}

/// Which private switches a panel's configuration actually received.
public struct CanvasPrivateSwitches: Sendable, Equatable {
    public let peerConnectionDisabled: Bool
    public let networkLoadsDisabled: Bool
    public let domPasteRequestsDisabled: Bool

    public init(peerConnectionDisabled: Bool, networkLoadsDisabled: Bool, domPasteRequestsDisabled: Bool) {
        self.peerConnectionDisabled = peerConnectionDisabled
        self.networkLoadsDisabled = networkLoadsDisabled
        self.domPasteRequestsDisabled = domPasteRequestsDisabled
    }
}
