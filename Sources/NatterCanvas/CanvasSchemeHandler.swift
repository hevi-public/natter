import Foundation
import WebKit

/// One response of the `natter-canvas:` scheme, built before WebKit sees it
/// so a test can check it without a web view.
public struct CanvasResponse: Sendable, Equatable {
    public let statusCode: Int
    public let headers: [String: String]
    public let body: Data
}

/// Serves `natter-canvas://app/kit/<path>` from the bundled kit and
/// `natter-canvas://app/panel/<name>` from natter's in-memory documents, and
/// nothing else (ADR 0019 item 2(b)). Every response, a 404 included,
/// carries `CanvasPolicy.contentSecurityPolicy` (item 2(c)).
@MainActor
public final class CanvasSchemeHandler: NSObject, WKURLSchemeHandler {
    private let resolver: KitPathResolver
    private var documents: [String: Data] = [:]
    /// Requests answered with a 404, for tests and tracing.
    public private(set) var refusedCount = 0
    /// Always true in production; see `CanvasNetworkLayers`.
    var sendsContentSecurityPolicy = true

    public init(kit: DisplayKit) {
        resolver = KitPathResolver(root: kit.root)
    }

    /// Stores an HTML document natter wrote, servable at `CanvasPolicy.panelURL(name)`.
    public func setDocument(_ html: String, named name: String) throws {
        guard CanvasDocumentName.isValid(name) else { throw CanvasError.invalidDocumentName }
        documents[name] = Data(html.utf8)
    }

    public func removeDocument(named name: String) {
        documents[name] = nil
    }

    public func response(for url: URL) -> CanvasResponse {
        guard url.scheme == CanvasPolicy.scheme, url.host == CanvasPolicy.host else { return notFound() }
        let path = url.path(percentEncoded: true)
        if path.hasPrefix(CanvasPolicy.kitPathPrefix),
           let file = resolver.resolve(encodedPath: String(path.dropFirst(CanvasPolicy.kitPathPrefix.count))),
           let body = try? Data(contentsOf: file) {
            return ok(body, contentType: Self.contentType(forExtension: file.pathExtension))
        }
        if path.hasPrefix(CanvasPolicy.panelPathPrefix),
           let body = documents[String(path.dropFirst(CanvasPolicy.panelPathPrefix.count))] {
            return ok(body, contentType: "text/html; charset=utf-8")
        }
        return notFound()
    }

    public func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(CanvasError.notFound)
            return
        }
        let response = response(for: url)
        if response.statusCode != 200 { refusedCount += 1 }
        guard let http = HTTPURLResponse(
            url: url, statusCode: response.statusCode, httpVersion: "HTTP/1.1", headerFields: response.headers)
        else {
            urlSchemeTask.didFailWithError(CanvasError.notFound)
            return
        }
        urlSchemeTask.didReceive(http)
        urlSchemeTask.didReceive(response.body)
        urlSchemeTask.didFinish()
    }

    public func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}

    private func ok(_ body: Data, contentType: String) -> CanvasResponse {
        CanvasResponse(statusCode: 200, headers: headers(contentType: contentType), body: body)
    }

    private func notFound() -> CanvasResponse {
        CanvasResponse(
            statusCode: 404, headers: headers(contentType: "text/plain; charset=utf-8"), body: Data("not found".utf8))
    }

    private func headers(contentType: String) -> [String: String] {
        guard sendsContentSecurityPolicy else { return ["Content-Type": contentType] }
        return ["Content-Type": contentType, "Content-Security-Policy": CanvasPolicy.contentSecurityPolicy]
    }

    static func contentType(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "html": return "text/html; charset=utf-8"
        case "js", "mjs": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json": return "application/json"
        case "png": return "image/png"
        case "svg": return "image/svg+xml"
        case "woff2": return "font/woff2"
        case "ttf": return "font/ttf"
        case "txt", "md": return "text/plain; charset=utf-8"
        default: return "application/octet-stream"
        }
    }
}

public enum CanvasError: Error, Sendable, Equatable {
    case notFound
    case invalidDocumentName
    case ruleListUnavailable(String)
    case dataTooLarge(bytes: Int, limit: Int)
    case notJSON
    case noTemplateLoaded
}
