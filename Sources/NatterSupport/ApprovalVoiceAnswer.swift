import Foundation

// Spoken answers to a parked approval: what counts as one, and our own voice
// coming back through the microphone.
//
// Moved here from `NatterApprovals/ApprovalVoiceAnswer.swift` in PR 6.3 (plan §3
// Phase 6.3), where it had been since PR 5.1 and in `SpeechChatCore` before that.
// Every table entry, the normaliser and the 4-word limit are byte-identical to the
// version that moved; `NatterApprovals` keeps the name as a `public typealias` and
// owns the mapping onto a decision nobody can construct without naming who gave it.
//
// It lives in the shared leaf for the same architectural reason `SpokenText` does,
// and the reason is a seam rather than tidiness: the CLIENT owns the utterance and
// has to classify it where it is heard — a spoken "yes" must be consumed before it
// becomes a barge-in or an ordinary utterance, and a remote client cannot ask the
// server what a word means and still decide in the same event. The SERVER decides
// whether that answer is ALLOWED (`via: .voice` only from the audio-lease holder,
// never while the assistant is speaking — ADR 0010 §3), which is where the
// authority stays. Plan §1.2 lets a client module and a server module share only
// NatterSupport, NatterProtocol and NatterTrace, so the alternative to this file
// was two copies of the word lists, one per side — the last thing that should
// exist twice (ADR 0010's amendment of 2026-09-13 records the decision).

/// Spoken (or typed) answers to a pending approval.
///
/// Deliberately narrow: only short, unambiguous utterances count as an
/// answer. Anything else returns nil and travels to claude as ordinary
/// speech, so a pending prompt never swallows a real sentence.
///
/// A pure function over strings with no policy attached: it cannot settle
/// anything, and the mapping onto `PermissionDecision` is
/// `NatterProtocol`'s (`ApprovalVoiceAnswer.decision`) because a decision is a
/// wire fact, not a property of the words.
public enum ApprovalVoiceAnswer: Sendable, Equatable {
    case yes
    case always
    case no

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

/// Our own announcement, for as long as it may still be coming back through the
/// microphone.
///
/// The announcement ends in "allow it?", and with AEC residue the recognizer can
/// hand that phrase straight back (the known self-barge-in path) — approving on it
/// would let the app approve itself (natter#81). A fragment of what we just spoke
/// is refused inside the window; a user's "yes" is unaffected, being absent from
/// it.
///
/// One implementation for both sides of the seam, like `SpokenText` and for the
/// same reason: since PR 6.3 the CLIENT holds a window over the line it actually
/// spoke (defence in front, ADR 0010 §3) and `NatterApprovals.ApprovalQueue` holds
/// one over the line it composed. A window the echo rule depends on is not a thing
/// to implement twice.
/// (Not `Equatable`: the stored window is a tuple, and nothing compares two
/// windows — what is asserted is what a window CONTAINS.)
public struct AnnouncementEcho: Sendable {
    /// How long after an announcement its echo may still be arriving. Was a bare
    /// `6` at ChatEngine.swift:2011 before PR 5.2. Sized by the observed lag of a
    /// FINAL for the announcement's own audio ("a few seconds after it plays",
    /// headless probe), with room for the recognizer to be slow; a user's answer
    /// never matches the announcement text, so a generous window costs nothing.
    public static let window: TimeInterval = 6

    private var spoken: (normalized: String, until: Date)?

    public init() {}

    /// Opens the window for a line we are about to speak.
    public mutating func spoke(_ line: String, at now: Date) {
        spoken = (
            SpokenText.normalizedForComparison(line),
            now.addingTimeInterval(Self.window)
        )
    }

    /// Is this transcript a fragment of what we just said?
    public func contains(_ text: String, now: Date) -> Bool {
        guard let spoken, now < spoken.until else { return false }
        let candidate = SpokenText.normalizedForComparison(text)
        return !candidate.isEmpty && spoken.normalized.contains(candidate)
    }

    public mutating func clear() { spoken = nil }

    /// Whether a window is open at all, for tests and for the few callers that
    /// reset it on teardown.
    public var isArmed: Bool { spoken != nil }
}
