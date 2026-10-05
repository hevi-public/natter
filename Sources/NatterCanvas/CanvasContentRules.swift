import Foundation
import WebKit

/// The compiled `CanvasPolicy.contentRuleListJSON` (ADR 0019 item 2(a)),
/// compiled once per process and shared by every panel.
@MainActor
public enum CanvasContentRules {
    public static let identifier = "natter-canvas-only-v1"
    private static var cached: WKContentRuleList?

    public static func compiled() async throws -> WKContentRuleList {
        if let cached { return cached }
        let list = try await compile()
        cached = list
        return list
    }

    /// A store in the temporary directory rather than `WKContentRuleListStore.default()`,
    /// which would write into the app's Library on every test run.
    private static func compile() async throws -> WKContentRuleList {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("natter-canvas-rules", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        guard let store = WKContentRuleListStore(url: url) else {
            throw CanvasError.ruleListUnavailable("no rule store at \(url.path)")
        }
        let compiled = try await store.compileContentRuleList(
            forIdentifier: identifier, encodedContentRuleList: CanvasPolicy.contentRuleListJSON)
        guard let compiled else { throw CanvasError.ruleListUnavailable("compiled to nothing") }
        return compiled
    }
}
