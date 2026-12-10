// Intent: what a thing means to the person looking at it, spelled as a colour family.
// One of the three independent axes of a style (ADR 0022). No SwiftUI in this file:
// everything under Sources/NatterStyle outside SwiftUI/ is plain data, so the rules
// that combine the axes can be tested without drawing anything.

/// A colour family a tint is drawn from. `Color` itself is mapped in `SwiftUI/`.
public enum Hue: String, CaseIterable, Sendable {
    /// The app's accent colour (`Color.accentColor`).
    case accent
    case orange
    case red
    case green
    case blue
    /// The thinking status's colour (iteration 2, the audit's F8).
    case purple
}

/// What an element means. The intent decides the colour and never the shape or the
/// weight: those are `Emphasis` and the role's own business.
public enum Intent: String, CaseIterable, Sendable {
    /// No colour of its own: untinted glass, the default text colour.
    case neutral
    /// The thing to do next. Accent colour: Start, Allow once, New Chat.
    case primary
    /// Needs attention, can be recovered: Interrupt, an approval waiting for an answer.
    case caution
    /// Stops or destroys something, or is a failure: Stop, Deny, a failed turn, an open
    /// mic (the audit's own reading of "red = stop / deny / mic-live").
    case destructive
    /// Working as intended: the listening status (green).
    case positive
    /// Informational activity: the speaking status (blue).
    case info
    /// Claude is working on a reply: the thinking status (purple). It asks nothing of the
    /// person, which is why it ranks lowest of the intents that have a colour.
    case thinking
}

extension Intent {
    /// The colour family this intent tints with; `nil` when it has none (`neutral`).
    public var hue: Hue? {
        switch self {
        case .neutral: nil
        case .primary: .accent
        case .caution: .orange
        case .destructive: .red
        case .positive: .green
        case .info: .blue
        case .thinking: .purple
        }
    }

    /// Conflict precedence, higher wins (ADR 0022, rule 2). An intent that asks for more
    /// attention outranks one that asks for less, so an explicit warning is never quietly
    /// downgraded by a default another layer passed along. `primary` sits above `info` and
    /// `positive` because it marks THE action, and below `caution` and `destructive`
    /// because a destructive primary action is still destructive. `thinking` is the quietest
    /// of the coloured intents: it asks nothing of the person.
    public var rank: Int {
        switch self {
        case .neutral: 0
        case .thinking: 1
        case .positive: 2
        case .info: 3
        case .primary: 4
        case .caution: 5
        case .destructive: 6
        }
    }
}
