import Combine
import Foundation
import NatterPersistence
import NatterProtocol
import NatterSupport

// Moved whole from `SpeechChatCore/ToolPermissionStore.swift` in PR 5.1 (plan
// §3 Phase 5), renamed `ToolPermissionStore` -> `PermissionRuleStore`.
//
// PR 7.4 paid the split PR 5.1 left owed: the on-disk half — the file format,
// the load/save pair, the debounce-free immediate write, the atomic replace and
// the encoder settings — is `NatterPersistence.JSONFileStore<PermissionRuleFile>`
// now, and what is left here is the rules, the history cap and the `@Published`
// mirrors SettingsSheet binds to. The path, including the
// `NATTER_PERMISSIONS_FILE` override that PR 5.1 routed through
// `ProcessEnvironment`, is `NatterSupport.AppSupportLocator`'s.
//
// The edge this adds — NatterApprovals → NatterPersistence — is the plan's own
// (§1.1 puts `PermissionRuleStore`'s disk half in NatterPersistence); it points
// this way rather than the other because PR 5.1 decided, and recorded, that the
// RULES stay beside the rest of the approval logic. NatterPersistence imports
// only the three shared leaves, so the graph stays acyclic.

/// One recorded answer to a tool-permission prompt, for the settings list.
/// Seeds the future permissions panel — for now it just has to be inspectable.
public struct ToolDecisionRecord: Codable, Equatable, Identifiable, Sendable {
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

/// The file's shape. `public` since PR 7.4 only because it is the `Value` of a
/// generic `JSONFileStore`; nothing outside this file constructs one.
///
/// `alwaysAllowed` is Claude Code's rules and keeps its key, so a file written
/// before rules were kept per agent (ADR 0023 decision 8, 2026-12-02) reads as
/// it always did. Every other agent's rules are under `alwaysAllowedByAgent`,
/// keyed by `HarnessKind.rawValue`; the key is absent while there are none, so
/// a Claude-only file is byte-identical to before. A key naming an agent this
/// build does not know is dropped on load.
public struct PermissionRuleFile: Codable, Sendable {
    public var alwaysAllowed: [String] = []
    public var alwaysAllowedByAgent: [String: [String]]?
    public var decisions: [ToolDecisionRecord] = []

    public init(
        alwaysAllowed: [String] = [], alwaysAllowedByAgent: [String: [String]]? = nil,
        decisions: [ToolDecisionRecord] = []
    ) {
        self.alwaysAllowed = alwaysAllowed
        self.alwaysAllowedByAgent = alwaysAllowedByAgent
        self.decisions = decisions
    }
}

/// Persisted tool-permission rules and decision history.
///
/// SCOPE: "always allow" is **global, per agent and per tool name** (per
/// agent since 2026-12-02, ADR 0023 decision 8: a rule granted to Claude Code,
/// whose shell can be sandboxed, must not also let GitHub Copilot's through,
/// which cannot). Within one agent — an
/// `mcp__github__get_me` is the same capability in every conversation, and a
/// per-chat rule would re-prompt in every new one, which is the annoyance the
/// approval flow exists to remove. Rules live in this app's own file, never in
/// the workspace's `.claude/settings.local.json`: approving a tool here must
/// not silently widen what the user's project grants everything else.
///
/// Lives below the app, not in it: the CLI honors the same rules, which is
/// also what makes the flow testable headlessly (scripts/verify-permission.sh).
/// Mirrors the app's `ChatStore`: same directory, same
/// tolerate-a-missing-or-corrupt-file policy (a broken file means "no rules",
/// never a crash).
@MainActor
public final class PermissionRuleStore: ObservableObject {
    /// Tool names the user chose "always allow" for, by the agent they were
    /// granted to. An agent with no rules has no entry.
    @Published public private(set) var alwaysAllowedByAgent: [HarnessKind: Set<String>] = [:]

    /// The rules that apply to a conversation `harness` runs: its own, and no
    /// other agent's.
    public func alwaysAllowed(for harness: HarnessKind) -> Set<String> {
        alwaysAllowedByAgent[harness] ?? []
    }
    /// Newest first, capped — the inspectable record of what was decided.
    @Published public private(set) var decisions: [ToolDecisionRecord] = []

    private static let historyLimit = 200
    private let file: JSONFileStore<PermissionRuleFile>

    /// Where the rules are, for a caller that wants to say so in a diagnostic.
    public var fileURL: URL { file.fileURL }

    /// `fileURL` is for tests only: a temp file, so the real persistence path runs
    /// against something disposable. It exists because the alternative — setting
    /// `NATTER_PERMISSIONS_FILE` from a test — means `setenv` in a process
    /// whose other tests read the environment, and `setenv` racing `getenv` on
    /// another thread is undefined behaviour, not merely untidy. Measured: doing
    /// that made `NatterSupportTests`' `ProcessEnvironment` rows fail ~1 run in 20
    /// and is the likeliest cause of a replay-harness timeout in the same runs
    /// (PR 5.2b, 2026-09-13). Production passes nil and the env seam — now
    /// `AppSupportLocator`'s — is unchanged, so `scripts/verify-permission.sh a`
    /// still works as it did.
    public init(fileURL: URL? = nil) {
        self.file = JSONFileStore(
            fileURL: fileURL ?? AppSupportLocator.fromProcessEnvironment().permissionRulesFile,
            label: "PermissionRuleStore")
        load()
    }

    private func load() {
        guard let stored = file.load() else {
            // A missing file means "no rules", which is a first launch, not a
            // fault. A corrupt one also means "no rules" — unchanged — but now
            // says so instead of disappearing silently.
            if let diagnostic = file.lastLoadDiagnostic, diagnostic.isFault {
                print(diagnostic.message)
            }
            return
        }
        var rules: [HarnessKind: Set<String>] = [:]
        if !stored.alwaysAllowed.isEmpty { rules[.claudeCLI] = Set(stored.alwaysAllowed) }
        for (name, tools) in stored.alwaysAllowedByAgent ?? [:] {
            // Claude's rules have their own key; a second copy here is ignored
            // rather than merged, so one key is the whole truth about them.
            guard let harness = HarnessKind(rawValue: name), harness != .claudeCLI, !tools.isEmpty else { continue }
            rules[harness] = Set(tools)
        }
        alwaysAllowedByAgent = rules
        decisions = stored.decisions
    }

    /// Records an answer, and promotes it to a standing rule for `harness`,
    /// the agent that asked, when the user chose "always allow". `harness`
    /// has no default on purpose: a caller that forgot it would file Copilot's
    /// rule under Claude.
    public func record(_ ask: PermissionAsk, decision: PermissionDecision, harness: HarnessKind) {
        if decision == .allowAlways { alwaysAllowedByAgent[harness, default: []].insert(ask.toolName) }
        decisions.insert(ToolDecisionRecord(ask: ask, decision: decision), at: 0)
        if decisions.count > Self.historyLimit {
            decisions.removeLast(decisions.count - Self.historyLimit)
        }
        save()
    }

    /// Drops a standing rule. Takes effect for engines built after this —
    /// a conversation already running keeps its in-session copy until it is
    /// rebuilt (the settings UI says so).
    public func revoke(_ toolName: String, harness: HarnessKind) {
        guard alwaysAllowedByAgent[harness]?.remove(toolName) != nil else { return }
        if alwaysAllowedByAgent[harness]?.isEmpty == true { alwaysAllowedByAgent[harness] = nil }
        save()
    }

    public func clearHistory() {
        guard !decisions.isEmpty else { return }
        decisions.removeAll()
        save()
    }

    /// Immediate, not debounced: a standing rule the user just granted has to
    /// survive a crash in the next second, and the write is one small file.
    private func save() {
        var others: [String: [String]] = [:]
        for (harness, tools) in alwaysAllowedByAgent where harness != .claudeCLI && !tools.isEmpty {
            others[harness.rawValue] = tools.sorted()
        }
        file.saveNow(PermissionRuleFile(
            alwaysAllowed: alwaysAllowed(for: .claudeCLI).sorted(),
            alwaysAllowedByAgent: others.isEmpty ? nil : others,
            decisions: decisions))
    }
}

// `public typealias ToolPermissionStore = PermissionRuleStore` — the name this type
// carried while it lived in `SpeechChatCore` — was dropped with that target in PR
// 8.1, as PR 5.1 said it would be. `AppModel`, `SettingsSheet` and the CLI name the
// store directly now.
