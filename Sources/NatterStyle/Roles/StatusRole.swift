// The status role: the capsule that says what the app is doing (ADR 0022). Its defaults, its tint
// strength, and the three tables that make each `StatusKind` look the way it does.

extension RoleBase {
    /// A capsule, padding 12 x 6, glass: the kind brings its intent, text colour and icon.
    static func status(_ kind: StatusKind) -> RoleBase {
        RoleBase(
            intent: kind.intent, emphasis: .glass, shape: .capsule,
            padding: Padding(horizontal: 12, vertical: 6), fillsWidth: false,
            foreground: kind.foreground, icon: kind.icon)
    }
}

extension TintScale {
    static func status(intent: Intent) -> TintStrength? {
        // A chip that wants the person is strong; one that only informs is soft.
        intent == .caution || intent == .destructive ? .strong : .soft
    }
}

extension StatusKind {
    /// The colour family of the capsule. Idle and busy have none: plain glass.
    var intent: Intent {
        switch self {
        case .idle, .busy: .neutral
        case .listening: .positive
        case .speaking: .info
        case .failed: .destructive
        case .awaitingApproval: .caution
        }
    }

    /// TODO(style-roles): a failed capsule draws red text on red glass (about 3.5:1 in light,
    /// audit F8). It stays so the migration changes nothing; iteration 2 takes `.primary`
    /// text with a red icon.
    var foreground: Foreground {
        switch self {
        case .failed: .intent
        case .awaitingApproval: .primary
        case .idle, .busy, .listening, .speaking: .secondary
        }
    }

    /// What the capsule shows in front of its text. Public because the view builds the icon
    /// itself: a spinner and a symbol are different views.
    public var icon: Icon {
        switch self {
        case .idle: .symbol(.statusIdle, effect: nil)
        case .busy: .progress
        case .listening: .symbol(.statusListening, effect: .variableColorIterative)
        case .speaking: .symbol(.statusSpeaking, effect: .pulse)
        case .failed: .symbol(.statusFailed, effect: nil)
        case .awaitingApproval: .symbol(.approvalPending, effect: .pulse)
        }
    }
}
