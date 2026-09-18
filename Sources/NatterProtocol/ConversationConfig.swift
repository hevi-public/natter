import Foundation

/// Overrides for the system prompt a conversation runs with (#52/#53 — today's
/// compiled constants become overridable resources). A placeholder: nothing
/// constructs one yet, so it is always `nil` on the wire and absent on disk.
///
/// Declared now rather than when it lands, because `ConversationConfig` is both
/// the wire shape AND the persisted shape: the field existing from the start is
/// what keeps the one addition from being a second format change for the owner's
/// `conversations.json`. `nil` optionals are omitted by `JSONEncoder`, so an
/// unused field costs nothing on disk.
public struct PromptOverrides: Codable, Sendable, Equatable {
    /// Replaces the composed voice system prompt outright.
    public var systemPrompt: String?
    /// Appended after the composed prompt, leaving the conventions in place.
    public var appendix: String?

    public init(systemPrompt: String? = nil, appendix: String? = nil) {
        self.systemPrompt = systemPrompt
        self.appendix = appendix
    }
}

/// The per-conversation, server-side half of what `ChatConfig` held in one
/// struct until PR 7.4b (ADR 0011, plan §1.4 and §5): "which model, in which
/// workspace, allowed to reach how far" — facts about the conversation every
/// client looking at it shares, as opposed to facts about the device holding the
/// microphone (`NatterClient.ClientAudioConfig`).
///
/// In NatterProtocol because it crosses the wire: a `configureConversation`
/// message carries one, and a `ConversationSnapshot` reports one. That it is
/// `Codable` here is what deletes `ConversationConfigSnapshot`, the hand-copied
/// mirror in `ChatStore.swift` that silently drifted from `ChatConfig` — the
/// persisted record is built from this type now, so there is nothing left to
/// drift.
///
/// Two fields ADR 0011 names are deliberately absent:
///
///  - `alwaysAllowedTools` — server policy, in `PermissionRuleStore`. It was
///    never persisted with the conversation, and `AppModel.engineReadyConfig`
///    already refuses to let a stale per-chat snapshot resurrect a rule the user
///    has since revoked.
///  - `harnessKind` — `HarnessKind` is NatterAgent's, and NatterProtocol may not
///    import NatterAgent. It joins when there is a second harness to choose
///    between (plan §1.5), as a wire-safe spelling of its own.
public struct ConversationConfig: Codable, Sendable, Equatable {
    /// A tier alias (`opus`, `sonnet`) or an exact id, exactly as handed to
    /// `claude --model`. `nil` = follow the caller's default, which is resolved
    /// at launch and NOT stored, so a conversation follows a later change of the
    /// default instead of freezing today's.
    public var model: String?
    /// How far the agent may reach: read-only, edit the workspace, or shell too.
    public var capability: CapabilityLevel
    /// Pins the agent subprocess's working directory. `nil` = the launcher
    /// decides (`AppModel.withDefaultWorkspace`).
    public var workspaceDirectory: String?
    /// Folders the session may never read, at any capability level. Enforced via
    /// permission deny rules and, at the full-agent level, the OS sandbox.
    public var privateFolders: [String]
    /// #52/#53. Always nil today — see `PromptOverrides`.
    public var promptOverrides: PromptOverrides?

    public init(
        model: String? = nil,
        capability: CapabilityLevel = .readOnly,
        workspaceDirectory: String? = nil,
        privateFolders: [String] = ConversationConfig.defaultPrivateFolders,
        promptOverrides: PromptOverrides? = nil
    ) {
        self.model = model
        self.capability = capability
        self.workspaceDirectory = workspaceDirectory
        self.privateFolders = privateFolders
        self.promptOverrides = promptOverrides
    }

    /// The folders a fresh conversation keeps out of reach. Moved here from
    /// `ChatConfig` in PR 7.4b, unchanged; `ChatConfig.defaultPrivateFolders`
    /// still names it for the call sites that spell it that way.
    public static let defaultPrivateFolders: [String] = [
        "~/Documents",
        "~/Desktop",
        "~/Downloads",
        "~/Pictures",
        "~/Library",
        "~/.ssh",
        "~/.aws",
        "~/.gnupg",
        "~/.kube",
        "~/.zsh_history",
        "~/.bash_history",
    ]

    /// Tolerant decode, for the same reason the pre-7.4b snapshot kept
    /// `ttsEngine` a bare `String`: this is a PERSISTED shape as well as a wire
    /// one, and a record written before a field existed — or by a later build
    /// than this one — must cost that field, never the whole conversation. Every
    /// key is therefore optional here and falls back to its default.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        model = try container.decodeIfPresent(String.self, forKey: .model)
        // Raw string, not `CapabilityLevel.self`: an unrecognised level read as a
        // typed enum THROWS, and a throw here fails the whole conversation list.
        // Falling back to the narrowest level is the same shape as the
        // micMode/bargeIn fallbacks the audio half has always had, and it fails
        // safe — an unreadable level must never read as `.fullAgent`.
        capability = (try container.decodeIfPresent(String.self, forKey: .capability))
            .flatMap(CapabilityLevel.init(rawValue:)) ?? .readOnly
        workspaceDirectory = try container.decodeIfPresent(
            String.self, forKey: .workspaceDirectory)
        privateFolders = try container.decodeIfPresent([String].self, forKey: .privateFolders)
            ?? Self.defaultPrivateFolders
        promptOverrides = try container.decodeIfPresent(
            PromptOverrides.self, forKey: .promptOverrides)
    }
}
