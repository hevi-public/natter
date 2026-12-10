import Foundation
import NatterProtocol
import WebKit

/// One display panel: one `WKWebView` inside ADR 0019 item 2's containment,
/// fed only through `callAsyncJavaScript` with JSON arguments and heard only
/// through the status bridge.
@MainActor
public final class CanvasPanel {
    /// For embedding in a window. Never handed to code that would evaluate
    /// strings in it: `evaluate` takes a `StaticString` on purpose.
    public let webView: WKWebView
    public let privateSwitches: CanvasPrivateSwitches
    public private(set) var template: CanvasTemplate?
    /// Status the page reported, in order.
    public private(set) var statuses: [CanvasStatus] = []
    public private(set) var droppedStatusCount = 0
    public var onEvent: (CanvasPanelEvent) -> Void = { _ in }

    private let scheme: CanvasSchemeHandler
    private let navigation = CanvasNavigationDelegate()
    private let ui = CanvasUIDelegate()
    private let receiver = CanvasStatusReceiver()
    let heartbeatPolicy: CanvasHeartbeatPolicy
    var currentURL: URL?
    private var loadWaiter: OneShot<CanvasLoadResult>?
    var terminationWaiter: OneShot<Bool>?
    var monitor: Task<Void, Never>?

    /// A panel over `kit`, with the shared compiled rule list.
    public static func make(
        kit: DisplayKit = .bundled(), heartbeat: CanvasHeartbeatPolicy = .standard
    ) async throws -> CanvasPanel {
        CanvasPanel(kit: kit, rules: try await CanvasContentRules.compiled(), heartbeat: heartbeat)
    }

    init(
        kit: DisplayKit, rules: WKContentRuleList, heartbeat: CanvasHeartbeatPolicy,
        layers: CanvasNetworkLayers = .all, webRTC: CanvasWebRTCVariant = .shipped
    ) {
        scheme = CanvasSchemeHandler(kit: kit)
        heartbeatPolicy = heartbeat
        let (configuration, switches) = CanvasConfiguration.make(
            scheme: scheme, rules: rules, receiver: receiver, layers: layers, webRTC: webRTC)
        privateSwitches = switches
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        webView.navigationDelegate = navigation
        webView.uiDelegate = ui
        wireDelegates()
    }

    private func wireDelegates() {
        navigation.report = { [weak self] in self?.emit($0) }
        ui.report = { [weak self] in self?.emit($0) }
        navigation.loadEnded = { [weak self] in self?.loadWaiter?.fire($0 ? .finished : .failed) }
        navigation.terminated = { [weak self] in
            self?.emit(.processTerminated)
            self?.terminationWaiter?.fire(true)
        }
        receiver.deliver = { [weak self] in self?.receive($0) }
    }

    func emit(_ event: CanvasPanelEvent) {
        onEvent(event)
    }

    private func receive(_ result: Result<CanvasStatus, CanvasStatusDrop>) {
        switch result {
        case .success(let status):
            statuses.append(status)
            emit(.status(status))
        case .failure(let drop):
            droppedStatusCount += 1
            emit(.statusDropped(drop))
        }
    }
}

// MARK: - Loading

extension CanvasPanel {
    /// Stores an HTML document natter wrote, for `load(document:)`. It is
    /// served under the same CSP as everything else.
    public func setDocument(_ html: String, named name: String) throws {
        try scheme.setDocument(html, named: name)
    }

    public func load(document name: String, timeout: Duration = .seconds(10)) async -> CanvasLoadResult {
        guard let url = CanvasPolicy.panelURL(name) else { return .refused }
        template = nil
        return await load(url, timeout: timeout)
    }

    public func load(template: CanvasTemplate, timeout: Duration = .seconds(10)) async -> CanvasLoadResult {
        guard let url = CanvasPolicy.kitURL(template.entryDocument) else { return .refused }
        self.template = template
        return await load(url, timeout: timeout)
    }

    /// The only way a navigation is allowed: armed here for exactly this URL.
    func load(_ url: URL, timeout: Duration) async -> CanvasLoadResult {
        currentURL = url
        statuses.removeAll()
        let waiter = OneShot<CanvasLoadResult>()
        loadWaiter = waiter
        navigation.allowedLoad = url
        webView.load(URLRequest(url: url))
        let result = await waiter.wait(timeout: timeout, fallback: .timedOut)
        loadWaiter = nil
        emit(result == .finished ? .loadFinished : .loadFailed)
        return result
    }
}

// MARK: - natter → page

extension CanvasPanel {
    /// Runs a fixed function body in the page world with JSON arguments and
    /// returns its JSON result. The body is a `StaticString`, so it is
    /// written in natter's source and never assembled from data (item 2(h)).
    public func evaluate(
        _ body: StaticString, arguments: [String: JSONValue] = [:], timeout: Duration = .seconds(5)
    ) async throws -> JSONValue {
        let shot = OneShot<EvaluationOutcome>()
        webView.callAsyncJavaScript(
            body.description, arguments: arguments.mapValues(\.foundationValue), in: nil, in: .page
        ) { result in
            switch result {
            case .success(let value): shot.fire(JSONValue(foundation: value).map { .value($0) } ?? .failure(.notJSON))
            case .failure(let error): shot.fire(.failure(.javaScript(String(describing: error))))
            }
        }
        switch await shot.wait(timeout: timeout, fallback: .failure(.timedOut)) {
        case .value(let value): return value
        case .failure(let error): throw error
        }
    }

    /// `window.natterCanvas.render(data)` on the loaded template, refused
    /// above the template's data limit.
    public func render(_ data: JSONValue, timeout: Duration = .seconds(5)) async throws -> JSONValue {
        guard let template else { throw CanvasError.noTemplateLoaded }
        let bytes = try data.encodedByteCount()
        guard bytes <= template.maxDataBytes else {
            throw CanvasError.dataTooLarge(bytes: bytes, limit: template.maxDataBytes)
        }
        return try await evaluate("return await window.natterCanvas.render(data);", arguments: ["data": data],
                                  timeout: timeout)
    }

    /// `window.natterCanvas.step(payload)`, for `present`.
    public func step(_ payload: JSONValue, timeout: Duration = .seconds(5)) async throws -> JSONValue {
        guard let template else { throw CanvasError.noTemplateLoaded }
        let bytes = try payload.encodedByteCount()
        guard bytes <= template.maxDataBytes else {
            throw CanvasError.dataTooLarge(bytes: bytes, limit: template.maxDataBytes)
        }
        return try await evaluate("return await window.natterCanvas.step(payload);", arguments: ["payload": payload],
                                  timeout: timeout)
    }

    /// `window.natterTheme.apply(tokens)` (the kit's `theme.js`): natter's
    /// appearance and colour tokens, so the page matches the native chrome
    /// (natter#206 phase B). False when the page has no theme script.
    @discardableResult
    public func applyTheme(_ tokens: [String: String], timeout: Duration = .seconds(5)) async throws -> Bool {
        let result = try await evaluate(
            "return window.natterTheme ? window.natterTheme.apply(tokens) : false;",
            arguments: ["tokens": .object(tokens.mapValues { .string($0) })], timeout: timeout)
        return result == .bool(true)
    }

    private enum EvaluationOutcome: Sendable {
        case value(JSONValue)
        case failure(CanvasEvaluationError)
    }
}
