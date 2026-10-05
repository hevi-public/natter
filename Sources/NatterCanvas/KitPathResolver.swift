import Foundation

/// Resolves a request path to a file under the kit root, or refuses it
/// (ADR 0019 item 2(b)). A refusal is a 404 at the scheme handler.
///
/// Each `/`-separated component is percent-decoded on its own and must then
/// be a plain name: not empty (so no absolute path and no `//`), not `.` or
/// `..`, and free of `/`, `\` and NUL (so `%2e%2e` and `%2F` cannot smuggle
/// a traversal in). The result is then resolved through symlinks and must
/// still lie under the resolved root, so a link out of the kit is refused too.
public struct KitPathResolver: Sendable {
    /// The kit root with symlinks resolved, the form every candidate is compared against.
    public let root: URL

    public init(root: URL) {
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
    }

    /// `encodedPath` is everything after `/kit/`, still percent-encoded.
    public func resolve(encodedPath: String) -> URL? {
        guard let parts = Self.components(of: encodedPath) else { return nil }
        let candidate = parts.reduce(root) { $0.appendingPathComponent($1) }
        let resolved = candidate.resolvingSymlinksInPath()
        guard resolved.path.hasPrefix(root.path + "/") else { return nil }
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory)
        return exists && !isDirectory.boolValue ? resolved : nil
    }

    /// The decoded components, or nil if any of them is not a plain name.
    static func components(of encodedPath: String) -> [String]? {
        var parts: [String] = []
        for raw in encodedPath.split(separator: "/", omittingEmptySubsequences: false) {
            guard let part = String(raw).removingPercentEncoding, isPlainName(part) else { return nil }
            parts.append(part)
        }
        return parts.isEmpty ? nil : parts
    }

    static func isPlainName(_ part: String) -> Bool {
        !part.isEmpty && part != "." && part != ".."
            && !part.contains("/") && !part.contains("\\") && !part.contains("\0")
    }
}
