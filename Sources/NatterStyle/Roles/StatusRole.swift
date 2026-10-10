// The status role: the capsule that says what the app is doing (ADR 0022). Its defaults, its tint
// strength, and the three tables that make each `StatusKind` look the way it does.

extension RoleBase {
    /// A capsule, padding 12 x 6, glass: the kind brings its intent, text colour, icon and
    /// the icon's own colour.
    static func status(_ kind: StatusKind) -> RoleBase {
        RoleBase(
            intent: kind.intent, emphasis: .glass, shape: .capsule,
            padding: Padding(horizontal: 12, vertical: 6), fillsWidth: false,
            foreground: kind.foreground, icon: kind.icon, iconForeground: kind.iconForeground)
    }
}

extension TintScale {
    static func status(intent: Intent) -> TintStrength? {
        // A chip that wants the person is strong; one that only informs, thinking included, is soft.
        intent == .caution || intent == .destructive ? .strong : .soft
    }
}

extension StatusKind {
    /// The colour family of the capsule. Idle and busy have none: plain glass. Thinking is
    /// purple, so Claude working on a reply no longer looks like the app starting up.
    var intent: Intent {
        switch self {
        case .idle, .busy: .neutral
        case .thinking: .thinking
        case .listening: .positive
        case .speaking: .info
        case .failed: .destructive
        case .awaitingApproval: .caution
        }
    }

    /// The text's colour. A failed capsule is primary, not its own red: red text on red glass
    /// was about 3.5:1 in light (audit F8); its icon is still red, `iconForeground`.
    var foreground: Foreground {
        switch self {
        case .failed, .awaitingApproval: .primary
        case .idle, .busy, .thinking, .listening, .speaking: .secondary
        }
    }

    /// The icon's colour where it is not the text's: only a failed capsule, whose text is
    /// primary and whose icon stays in the intent's colour (red).
    var iconForeground: Foreground {
        switch self {
        case .failed: .intent
        case .idle, .busy, .thinking, .listening, .speaking, .awaitingApproval: .inherited
        }
    }

    /// What the capsule shows in front of its text. Public because the view builds the icon
    /// itself: a spinner and a symbol are different views.
    public var icon: Icon {
        switch self {
        case .idle: .symbol(.statusIdle, effect: nil)
        case .busy, .thinking: .progress
        case .listening: .symbol(.statusListening, effect: .variableColorIterative)
        case .speaking: .symbol(.statusSpeaking, effect: .pulse)
        case .failed: .symbol(.statusFailed, effect: nil)
        case .awaitingApproval: .symbol(.approvalPending, effect: .pulse)
        }
    }
}
