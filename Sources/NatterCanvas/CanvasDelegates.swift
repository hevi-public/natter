import Foundation
import WebKit

/// Cancels every navigation except the one load the panel itself started
/// (ADR 0019 item 2(e)). Following a link on click, after native UI has
/// shown its URL, is a later phase; until then a link is simply cancelled.
@MainActor
final class CanvasNavigationDelegate: NSObject, WKNavigationDelegate {
    /// The one URL the next main-frame navigation may go to; cleared once used.
    var allowedLoad: URL?
    var report: (CanvasPanelEvent) -> Void = { _ in }
    var loadEnded: (Bool) -> Void = { _ in }
    var terminated: () -> Void = {}

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction)
        async -> WKNavigationActionPolicy
    {
        let isMain = navigationAction.targetFrame?.isMainFrame == true
        if isMain, !navigationAction.shouldPerformDownload, let allowed = allowedLoad,
           navigationAction.request.url == allowed {
            allowedLoad = nil
            return .allow
        }
        report(.navigationCancelled(scheme: navigationAction.request.url?.scheme))
        return .cancel
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse)
        async -> WKNavigationResponsePolicy
    {
        navigationResponse.isForMainFrame && navigationResponse.canShowMIMEType ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.cancel { _ in }
        report(.downloadCancelled)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.cancel { _ in }
        report(.downloadCancelled)
    }

    func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge)
        async -> (URLSession.AuthChallengeDisposition, URLCredential?)
    {
        report(.authenticationChallengeCancelled)
        return (.cancelAuthenticationChallenge, nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loadEnded(true)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        loadEnded(false)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        loadEnded(false)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        terminated()
    }
}

/// Denies everything a page could use to reach a device or another window
/// (ADR 0019 item 2(f)): `window.open`, media capture (the microphone is
/// natter's), and file pickers. Downloads are cancelled by the navigation
/// delegate. Geolocation has no public delegate method on macOS; WebKit
/// denies it when nothing answers (not tested here, 2026-10-03).
@MainActor
final class CanvasUIDelegate: NSObject, WKUIDelegate {
    var report: (CanvasPanelEvent) -> Void = { _ in }

    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        report(.windowOpenDenied)
        return nil
    }

    func webView(
        _ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
        initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType
    ) async -> WKPermissionDecision {
        report(.mediaCaptureDenied)
        return .deny
    }

    func webView(
        _ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo
    ) async -> [URL]? {
        report(.filePickerDenied)
        return nil
    }
}

/// Receives what the relay posts in the `natter` world. Retained by the
/// user content controller, so it holds its sink only through a closure the
/// panel sets with a weak capture.
@MainActor
final class CanvasStatusReceiver: NSObject, WKScriptMessageHandler {
    var deliver: (Result<CanvasStatus, CanvasStatusDrop>) -> Void = { _ in }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.world.name == CanvasStatusBridge.worldName else { return deliver(.failure(.wrongWorld)) }
        guard message.frameInfo.isMainFrame else { return deliver(.failure(.notMainFrame)) }
        deliver(CanvasStatusBridge.validate(message.body))
    }
}
