import Foundation

/// The fixed strings of ADR 0019 item 2's containment, in one place so a test
/// can assert each one exactly. Every value was measured by the natter#213
/// spike on 2026-09-29 (`docs/design/2026-09-29-canvas-spike-results.md`).
public enum CanvasPolicy {
    /// The only scheme a canvas page loads from (ADR 0019 item 2(a), (b)).
    public static let scheme = "natter-canvas"

    /// The one host the scheme handler answers for. Any other host is a 404.
    public static let host = "app"

    /// Kit files are served under this path, panel documents under `panelPathPrefix`.
    public static let kitPathPrefix = "/kit/"
    public static let panelPathPrefix = "/panel/"

    /// Sent on every response, 404s included (item 2(c), spike check 1).
    /// `connect-src` falls back to `'none'`, so a template cannot fetch:
    /// data arrives over the bridge only.
    public static let contentSecurityPolicy =
        "default-src 'none'; script-src natter-canvas:; style-src natter-canvas: 'unsafe-inline'; "
        + "img-src natter-canvas: data:; font-src natter-canvas:"

    /// Blocks every load, then exempts `natter-canvas:` (item 2(a), spike check 2).
    public static let contentRuleListJSON =
        #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}},"#
        + #"{"trigger":{"url-filter":"^natter-canvas:"},"action":{"type":"ignore-previous-rules"}}]"#

    /// `natter-canvas://app/kit/<path>`. `path` is natter's own constant, never page input.
    public static func kitURL(_ path: String) -> URL? {
        URL(string: "\(scheme)://\(host)\(kitPathPrefix)\(path)")
    }

    /// `natter-canvas://app/panel/<name>`, for a name `CanvasDocumentName` accepts.
    public static func panelURL(_ name: String) -> URL? {
        guard CanvasDocumentName.isValid(name) else { return nil }
        return URL(string: "\(scheme)://\(host)\(panelPathPrefix)\(name)")
    }
}

/// In-memory panel documents are named from a small alphabet, so a name never
/// needs percent-decoding and can never spell a path.
public enum CanvasDocumentName {
    public static func isValid(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 64, name.first != "." else { return false }
        return name.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "-_.".unicodeScalars.contains(scalar))
        }
    }
}
