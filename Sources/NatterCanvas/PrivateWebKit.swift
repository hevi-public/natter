import Darwin
import Foundation
import WebKit

/// Every private WebKit API natter uses, and nothing else private anywhere.
///
/// ADR 0019 item 9 "Adopted switches": Hevi decided on 2026-10-03 to keep all
/// three guarded private switches (natter is not an App Store app; the cost
/// is fragility across macOS updates). Each one is used only after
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

    /// Whether each private selector exists on this WebKit.
    public struct Availability: Sendable, Equatable {
        public let peerConnectionSetter: Bool
        public let loadsFromNetworkSetter: Bool
        public let killAndReset: Bool
        public let webProcessIdentifier: Bool
    }

    public static func availability() -> Availability {
        let configuration = WKWebViewConfiguration()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        return Availability(
            peerConnectionSetter: configuration.preferences.responds(to: NSSelectorFromString(peerConnectionSetter)),
            loadsFromNetworkSetter: configuration.responds(to: NSSelectorFromString(loadsFromNetworkSetter)),
            killAndReset: webView.responds(to: NSSelectorFromString(killAndResetSelector)),
            webProcessIdentifier: webView.responds(to: NSSelectorFromString(webProcessIdentifierGetter)))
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

    public init(peerConnectionDisabled: Bool, networkLoadsDisabled: Bool) {
        self.peerConnectionDisabled = peerConnectionDisabled
        self.networkLoadsDisabled = networkLoadsDisabled
    }
}
