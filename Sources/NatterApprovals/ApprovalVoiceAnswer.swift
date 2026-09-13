import Foundation
import NatterProtocol

// Moved verbatim out of `SpeechChatCore/ToolPermission.swift` in PR 5.1 (plan
// §3 Phase 5), renamed `PermissionVoiceAnswer` -> `ApprovalVoiceAnswer`: the
// word lists and the 4-word limit are approval-layer security rules (#81), not
// part of the wire DTO. Every table entry, the normaliser and the limit are
// byte-identical to the version that moved; the old name survives as a
// typealias below. `PermissionDecision` itself is in NatterProtocol (PR 2.1).

/// Spoken (or typed) answers to a pending approval.
///
/// Deliberately narrow: only short, unambiguous utterances count as an
/// answer. Anything else returns nil and travels to claude as ordinary
/// speech, so a pending prompt never swallows a real sentence.
public enum ApprovalVoiceAnswer: Sendable, Equatable {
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
    public static func parse(_ text: String) -> ApprovalVoiceAnswer? {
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

/// The name this type carried while it lived in `SpeechChatCore`, kept so the
/// engine, the CLI and the app compile unchanged through the move. Dropped
/// when `SpeechChatCore` goes (plan §3, 8.1).
public typealias PermissionVoiceAnswer = ApprovalVoiceAnswer
