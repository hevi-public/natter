import Foundation
import WebKit

// ADR 0019 item 2(j): a runaway page cannot freeze natter or other panels,
// but with public API alone it cannot be recovered either — `reload()` never
// completes and the spinning WebContent process outlives its WKWebView
// (spike check 5, 2026-09-29). So natter detects a hung panel with its own
// heartbeat, kills the panel's process (`PrivateWebKit.killWebContentProcess`),
// waits for the public termination callback, and loads the page again.

extension CanvasPanel {
    /// One heartbeat: does the page answer `return 1` within the policy's timeout?
    public func isResponsive() async -> Bool {
        (try? await evaluate("return 1;", timeout: heartbeatPolicy.timeout)) == .number(1)
    }

    /// Kills the WebContent process and loads the current document again.
    /// True once the reloaded page answers a heartbeat.
    @discardableResult
    public func recover() async -> Bool {
        guard let url = currentURL else {
            emit(.recoveryFailed)
            return false
        }
        await killProcess()
        let reloaded = await load(url, timeout: .seconds(10)) == .finished
        let ok = reloaded ? await isResponsive() : false
        emit(ok ? .recovered : .recoveryFailed)
        return ok
    }

    /// Heartbeats every `interval`; a miss recovers the panel.
    public func startMonitoring() {
        monitor?.cancel()
        let interval = heartbeatPolicy.interval
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard let self, !Task.isCancelled else { return }
                // A cancelled heartbeat ends unanswered (`OneShot`), which is
                // a stop, not a miss.
                if await !self.isResponsive(), !Task.isCancelled {
                    self.emit(.heartbeatMissed)
                    // Not cancelled with the monitor: a recovery stopped
                    // between kill and reload would leave the panel blank.
                    _ = await Task { await self.recover() }.value
                }
            }
        }
    }

    public func stopMonitoring() {
        monitor?.cancel()
        monitor = nil
    }

    /// The WebContent pid (private getter), for tracing and the verify script.
    public var webProcessIdentifier: Int32? {
        PrivateWebKit.webProcessIdentifier(webView)
    }

    /// Closing kills the process first: a spinning page's process otherwise
    /// keeps a core busy until natter quits (spike check 5).
    public func close() {
        stopMonitoring()
        if PrivateWebKit.webProcessIdentifier(webView) != nil, let method = PrivateWebKit.killWebContentProcess(webView) {
            emit(.processKilled(method))
        }
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webView.configuration.userContentController.removeAllUserScripts()
        currentURL = nil
    }

    /// Kills the process if there is one, and waits for WebKit to confirm.
    func killProcess() async {
        let waiter = OneShot<Bool>()
        terminationWaiter = waiter
        defer { terminationWaiter = nil }
        guard PrivateWebKit.webProcessIdentifier(webView) != nil, let method = PrivateWebKit.killWebContentProcess(webView) else { return }
        emit(.processKilled(method))
        _ = await waiter.wait(timeout: .seconds(3), fallback: false)
    }
}
