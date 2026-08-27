import Combine
import Foundation

/// One recorded answer to a tool-permission prompt, for the settings list.
/// Seeds the future permissions panel — for now it just has to be inspectable.
public struct ToolDecisionRecord: Codable, Equatable, Identifiable {
    public var id: UUID
    public var toolName: String
    public var friendlyName: String
    public var summary: String
    public var decision: PermissionDecision
    public var at: Date

    public init(ask: PermissionAsk, decision: PermissionDecision, at: Date = Date()) {
        self.id = UUID()
        self.toolName = ask.toolName
        self.friendlyName = ask.friendlyName
        self.summary = ask.inputSummary
        self.decision = decision
        self.at = at
    }
}

private struct ToolPermissionFile: Codable {
    var alwaysAllowed: [String] = []
    var decisions: [ToolDecisionRecord] = []
}

/// Persisted tool-permission rules and decision history.
///
/// SCOPE: "always allow" is **global, per tool name** — an
/// `mcp__github__get_me` is the same capability in every conversation, and a
/// per-chat rule would re-prompt in every new one, which is the annoyance the
/// approval flow exists to remove. Rules live in this app's own file, never in
/// the workspace's `.claude/settings.local.json`: approving a tool here must
/// not silently widen what the user's project grants everything else.
///
/// Lives in the core, not the app: the CLI honors the same rules, which is
/// also what makes the flow testable headlessly (scripts/verify-permission.sh).
/// Mirrors the app's `ChatStore`: same directory, same
/// tolerate-a-missing-or-corrupt-file policy (a broken file means "no rules",
/// never a crash).
@MainActor
public final class ToolPermissionStore: ObservableObject {
    /// Tool names the user chose "always allow" for.
    @Published public private(set) var alwaysAllowed: Set<String> = []
    /// Newest first, capped — the inspectable record of what was decided.
    @Published public private(set) var decisions: [ToolDecisionRecord] = []

    private static let historyLimit = 200
    private let fileURL: URL

    public init() {
        // Overridable so a probe can exercise the real persistence path
        // without rewriting the user's actual rules
        // (scripts/verify-permission.sh a).
        if let override = ProcessInfo.processInfo.environment["SPEECHCHAT_PERMISSIONS_FILE"],
           !override.isEmpty {
            self.fileURL = URL(fileURLWithPath: override)
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            let dir = base.appendingPathComponent("SpeechChat", isDirectory: true)
            self.fileURL = dir.appendingPathComponent("tool-permissions.json")
        }
        load()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let file = try? decoder.decode(ToolPermissionFile.self, from: data) else { return }
        alwaysAllowed = Set(file.alwaysAllowed)
        decisions = file.decisions
    }

    /// Records an answer, and promotes it to a standing rule when the user
    /// chose "always allow".
    public func record(_ ask: PermissionAsk, decision: PermissionDecision) {
        if decision == .allowAlways { alwaysAllowed.insert(ask.toolName) }
        decisions.insert(ToolDecisionRecord(ask: ask, decision: decision), at: 0)
        if decisions.count > Self.historyLimit {
            decisions.removeLast(decisions.count - Self.historyLimit)
        }
        save()
    }

    /// Drops a standing rule. Takes effect for engines built after this —
    /// a conversation already running keeps its in-session copy until it is
    /// rebuilt (the settings UI says so).
    public func revoke(_ toolName: String) {
        guard alwaysAllowed.remove(toolName) != nil else { return }
        save()
    }

    public func clearHistory() {
        guard !decisions.isEmpty else { return }
        decisions.removeAll()
        save()
    }

    private func save() {
        let file = ToolPermissionFile(alwaysAllowed: alwaysAllowed.sorted(), decisions: decisions)
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(file).write(to: fileURL, options: .atomic)
        } catch {
            print("ToolPermissionStore: failed to save: \(error)")
        }
    }
}
