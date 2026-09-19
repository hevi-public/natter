import Foundation
import NatterSupport

// MARK: - wire-level permission types (plan §3 PR 2.1)
//
// Moved from SpeechChatCore/ToolPermission.swift at commit 20a26be, doc
// comments included. `SpeechChatCore` re-exported both as `public typealias`es
// until PR 8.1 deleted that target; every call site names this module now.

/// What the user decided about a pending ask.
public enum PermissionDecision: String, Sendable, Codable, Equatable {
    /// Run it this once; ask again next time.
    case allowOnce
    /// Run it, and stop asking for this tool (persisted globally by the app).
    case allowAlways
    /// Refuse. The agent is told and continues the conversation.
    case deny

    public var isAllow: Bool { self != .deny }

    public var displayName: String {
        switch self {
        case .allowOnce: return "Allowed once"
        case .allowAlways: return "Always allowed"
        case .deny: return "Denied"
        }
    }
}

/// What a classified spoken answer decides. PR 6.3.
///
/// Here rather than on the classifier itself, which is in NatterSupport: a
/// decision is a wire fact and `NatterSupport` is the Foundation-only leaf that
/// knows nothing about the wire. Both sides of the seam import both modules, so
/// neither has to carry its own copy of this switch — the mapping the client uses
/// to fill `ApprovalDecision.decision` is the one the server's `ApprovalQueue`
/// uses to fill a `DecisionInput`.
extension ApprovalVoiceAnswer {
    public var decision: PermissionDecision {
        switch self {
        case .yes: return .allowOnce
        case .always: return .allowAlways
        case .no: return .deny
        }
    }
}

/// One tool-permission request from the claude subprocess, awaiting the
/// user's answer. The subprocess parks its turn until we respond, so an
/// unanswered ask is a *pending* conversation, never a failed one.
///
/// Produced by ClaudeStream from a `can_use_tool` control request; carried
/// through the engine into `UISnapshot.pendingApprovals` for display.
///
/// The stored-property half only: the phrasing/risk/parse methods
/// (`friendlyName`, `spokenAnnouncement`, `restrictionArguments`, and their
/// private helpers) are an `extension PermissionAsk` in NatterApprovals since PR
/// 5.1 — see `ApprovalPhrasing.swift` there for why they kept this spelling rather
/// than moving onto a namespace. `Codable` added here to match NatterProtocol's
/// module-wide invariant (it was not Codable in SpeechChatCore).
public struct PermissionAsk: Identifiable, Sendable, Equatable, Codable {
    /// The control-request id the response must echo back.
    public let requestID: String
    /// Raw tool name as claude knows it, e.g. "Bash" or
    /// "mcp__github__get_me". This is the key "always allow" remembers.
    public let toolName: String
    /// The CLI's own display label when it supplies one.
    public let displayName: String
    /// One line describing what the tool wants to do.
    public let inputSummary: String
    /// What the tool is actually pointed at, straight out of the input and
    /// deliberately NOT prettified: the shell command, the file path, the URL.
    /// `inputSummary` is for the eye and prefers the CLI's own `description`;
    /// speech needs the raw thing so it can take a basename or a host, and so
    /// the narrator paraphrases the call rather than a paraphrase of it.
    public let rawArgument: String
    /// True when no key we recognize matched and `rawArgument` is the whole
    /// argument object as JSON — a thing to paraphrase, never to read out.
    ///
    /// Carried from where that decision is made rather than sniffed back out
    /// of the text: `hasPrefix("{")` is also true of a shell brace group, so
    /// `{ echo start; make build; }` was being treated as an unnameable
    /// argument object and losing its announcement entirely.
    public let rawArgumentIsStructured: Bool
    public let askedAt: Date

    public var id: String { requestID }

    public init(
        requestID: String,
        toolName: String,
        displayName: String,
        inputSummary: String,
        rawArgument: String = "",
        rawArgumentIsStructured: Bool = false,
        askedAt: Date = Date()
    ) {
        self.requestID = requestID
        self.toolName = toolName
        self.displayName = displayName
        self.inputSummary = inputSummary
        self.rawArgument = rawArgument
        self.rawArgumentIsStructured = rawArgumentIsStructured
        self.askedAt = askedAt
    }

    /// ("github", "get me") for "mcp__github__get_me", nil otherwise.
    ///
    /// The single place the MCP name shape is asserted — it was spelled out
    /// in four, which is three chances for them to drift apart. It sits here
    /// rather than beside the phrasing (NatterApprovals, until 2026-09-19)
    /// because NatterAgent's reading of the `can_use_tool` payload now has to
    /// ask the same question — an MCP tool's arguments are named by its
    /// server, so the adapter must not scan them for keys it recognises
    /// (natter#136) — and a server module may not import a sibling.
    public static func mcpParts(of toolName: String) -> (server: String, tool: String)? {
        let parts = toolName.components(separatedBy: "__")
        guard parts.count >= 3, parts[0] == "mcp" else { return nil }
        return (parts[1], parts[2...].joined(separator: " "))
    }
}
