import Foundation

/// One tool-permission request from the claude subprocess, awaiting the
/// user's answer. The subprocess parks its turn until we respond, so an
/// unanswered ask is a *pending* conversation, never a failed one.
///
/// Produced by ClaudeStream from a `can_use_tool` control request; carried
/// through the engine into `UISnapshot.pendingApprovals` for display.
public struct PermissionAsk: Identifiable, Sendable, Equatable {
    /// The control-request id the response must echo back.
    public let requestID: String
    /// Raw tool name as claude knows it, e.g. "Bash" or
    /// "mcp__github__get_me". This is the key "always allow" remembers.
    public let toolName: String
    /// The CLI's own display label when it supplies one.
    public let displayName: String
    /// One line describing what the tool wants to do.
    public let inputSummary: String
    public let askedAt: Date

    public var id: String { requestID }

    public init(
        requestID: String,
        toolName: String,
        displayName: String,
        inputSummary: String,
        askedAt: Date = Date()
    ) {
        self.requestID = requestID
        self.toolName = toolName
        self.displayName = displayName
        self.inputSummary = inputSummary
        self.askedAt = askedAt
    }

    /// Human label for the tool, MCP plumbing stripped:
    /// "mcp__github__get_me" -> "GitHub get me", "Bash" -> "Bash".
    public var friendlyName: String { Self.friendlyName(toolName: toolName, displayName: displayName) }

    /// Short spoken form for the announcement — the server or tool alone,
    /// so the sentence stays one breath long.
    public var spokenAnnouncement: String {
        "The agent wants to use \(spokenTarget). Allow it?"
    }

    private var spokenTarget: String {
        let parts = toolName.components(separatedBy: "__")
        // mcp__<server>__<tool>: the server is what the user recognizes.
        if parts.count >= 3, parts[0] == "mcp" {
            return Self.humanize(parts[1])
        }
        return Self.humanize(displayName.isEmpty ? toolName : displayName)
    }

    static func friendlyName(toolName: String, displayName: String) -> String {
        let parts = toolName.components(separatedBy: "__")
        if parts.count >= 3, parts[0] == "mcp" {
            return Self.humanize(parts[1]) + " " + Self.humanize(parts[2...].joined(separator: " "))
        }
        return displayName.isEmpty ? toolName : displayName
    }

    /// Snake/kebab case to words, with the handful of names that look wrong
    /// title-cased spelled properly.
    private static let knownNames: [String: String] = [
        "github": "GitHub", "gitlab": "GitLab", "npm": "npm",
        "aws": "AWS", "gcp": "GCP", "api": "API", "url": "URL",
        "ai": "AI", "mcp": "MCP", "id": "ID", "db": "DB", "sql": "SQL",
    ]

    static func humanize(_ raw: String) -> String {
        let words = raw
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .split(separator: " ")
            .map(String.init)
        guard !words.isEmpty else { return raw }
        return words.map { word in
            if let known = knownNames[word.lowercased()] { return known }
            // Keep an already-capitalized name (Bash, WebFetch) as it is;
            // title-case the rest, so a server id like
            // "claude_ai_My_Github_MCP" reads as "Claude AI My GitHub MCP"
            // instead of "Claude ai My Github MCP".
            guard word.first?.isLowercase == true else { return word }
            return word.prefix(1).uppercased() + word.dropFirst()
        }.joined(separator: " ")
    }

    /// One readable line describing the request, preferring the CLI's own
    /// description over guessing from the raw input. Falls back through the
    /// input keys that actually say something, then to compact JSON.
    static func summarize(description: String?, input: [String: Any]) -> String {
        if let description, !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return truncate(description)
        }
        for key in ["command", "file_path", "path", "url", "query", "pattern", "prompt"] {
            if let value = input[key] as? String, !value.isEmpty {
                return truncate(value)
            }
        }
        guard !input.isEmpty else { return "(no arguments)" }
        let pairs = input.keys.sorted().compactMap { key -> String? in
            guard let value = input[key] else { return nil }
            return "\(key): \(String(describing: value))"
        }
        return truncate(pairs.joined(separator: ", "))
    }

    private static func truncate(_ text: String, limit: Int = 140) -> String {
        let flat = text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard flat.count > limit else { return flat }
        return String(flat.prefix(limit - 1)) + "…"
    }
}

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

/// Spoken (or typed) answers to a pending approval.
///
/// Deliberately narrow: only short, unambiguous utterances count as an
/// answer. Anything else returns nil and travels to claude as ordinary
/// speech, so a pending prompt never swallows a real sentence.
public enum PermissionVoiceAnswer: Sendable, Equatable {
    case yes
    case always
    case no

    public var decision: PermissionDecision {
        switch self {
        case .yes: return .allowOnce
        case .always: return .allowAlways
        case .no: return .deny
        }
    }

    private static let affirmatives: Set<String> = [
        "yes", "yeah", "yep", "yup", "ok", "okay", "sure", "allow", "allow it",
        "approve", "approved", "go ahead", "do it", "please do", "fine",
        "yes please", "allow once", "go for it", "permit it",
    ]
    private static let alwaysAnswers: Set<String> = [
        "always", "always allow", "allow always", "yes always", "always yes",
        "don't ask again", "dont ask again", "stop asking",
    ]
    private static let negatives: Set<String> = [
        "no", "nope", "nah", "deny", "denied", "don't", "dont", "do not",
        "no thanks", "no thank you", "cancel", "stop", "reject", "block it",
        "don't allow", "dont allow", "no way",
    ]

    /// nil = not an answer; the utterance belongs to the conversation.
    public static func parse(_ text: String) -> PermissionVoiceAnswer? {
        let normalized = text
            .lowercased()
            .unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) || $0 == " " ? Character($0) : " " }
            .reduce(into: "") { $0.append($1) }
            .split(separator: " ")
            .joined(separator: " ")
        guard !normalized.isEmpty else { return nil }
        // A long sentence that merely contains "yes" is conversation, not an
        // answer — only a short utterance can be one.
        guard normalized.split(separator: " ").count <= 4 else { return nil }
        if alwaysAnswers.contains(normalized) { return .always }
        if affirmatives.contains(normalized) { return .yes }
        if negatives.contains(normalized) { return .no }
        return nil
    }
}
