// Role: what an element IS. Everything else about a style is a modifier on a role (ADR 0022).

/// What an element is. A role supplies defaults for the other two axes, a shape, a
/// padding and (for a status) an icon; traits then override the defaults.
///
/// Reserved, not implemented yet: `field` (the message field), `chrome` (captions and
/// footers), `notice` and `bubble` (the transcript). Each joins with the change that
/// migrates the file that draws it, together with its own pixel baseline (ADR 0022).
public enum Role: Hashable, Sendable {
    /// A `Button`: Start, Stop, Allow once. Gets a button style; the system draws the shape.
    case action
    /// The status capsule, one of its kinds.
    case status(StatusKind)
    /// A pinned banner that fills the width: the approval card.
    case card
    /// A small tag or count beside content: the approval card's "+N more". A capsule of glass
    /// that hugs its text, tinted only when a trait gives it an intent.
    case badge
    /// A label that titles a group of settings, the settings sheet's section headers. It has no
    /// material and leaves the title to the system (a grouped form draws its own headers); what it
    /// styles is the SYMBOL, drawn light: hierarchical and secondary. Meant for a
    /// `Label(_:concept:)` (iteration 2b, 2026-10-11).
    case sectionHeader
}

/// The states the status capsule can show. NatterStyle has its own vocabulary on purpose:
/// it does not import `ChatStatus` (a wire type). The app maps `ChatStatus` and the pending
/// approvals onto this, and owns the precedence rule (failed beats awaiting approval,
/// which beats everything else): `StatusCapsule.swift`.
public enum StatusKind: String, CaseIterable, Sendable {
    case idle
    /// Starting or installing: the app is getting ready, and a spinner says so on plain glass.
    case busy
    /// Claude is working on a reply: a spinner too, but on tinted (purple) glass, where
    /// starting and installing are plain (iteration 2, the audit's F8).
    case thinking
    case listening
    case speaking
    case failed
    /// The turn is parked on a person's answer.
    case awaitingApproval
}

extension Role {
    /// Whether the role draws a `Button` (a control) rather than a container (a surface).
    var isControl: Bool {
        if case .action = self { return true }
        return false
    }
}
