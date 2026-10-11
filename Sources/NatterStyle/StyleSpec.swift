// StyleSpec: a role plus its traits, resolved to plain data (ADR 0022). Pure: no SwiftUI.
// The rules below are the whole contract; StyleCombinationTests, StyleOrderTests,
// StyleConflictTests and StyleDowngradeTests pin each of them.

/// What a style resolves to. `SwiftUI/NatterStyleModifier.swift` turns this into modifiers
/// and nothing else decides how an element looks.
///
/// **Resolution rules** (the same list is in ADR 0022):
///
/// 1. *Defaults.* A role supplies a default intent and a default emphasis. A trait of an
///    axis replaces that axis's default.
/// 2. *Same-axis conflicts.* If several traits name the same axis, the one with the higher
///    `rank` wins, wherever it stands in the list. The result is a function of the SET of
///    traits, never of their order.
/// 3. *`prominent` is for controls.* On a surface it resolves to `glass`.
/// 4. *A prominent control is never neutral.* Prominent glass is accent-coloured by
///    construction, so a neutral intent resolves to `primary`.
/// 5. *No hue, no tint.* A neutral intent never tints: the glass stays plain `.regular`.
/// 6. *No material, no tint.* A surface whose emphasis is `plain` has nothing to tint.
/// 7. *The accent is the default.* A prominent primary control carries no tint of its own
///    (the system already draws it in the accent), so no `.tint` is emitted for it.
public struct StyleSpec: Equatable, Sendable {
    public let role: Role
    /// After rules 1, 2 and 4.
    public let intent: Intent
    /// After rules 1, 2 and 3.
    public let emphasis: Emphasis
    /// After rules 5, 6 and 7. A control's tint has no strength.
    public let tint: Tint?
    public let shape: SurfaceShape
    public let padding: Padding
    /// A surface that spans the available width with its content at the leading edge.
    public let fillsWidth: Bool
    public let foreground: Foreground
    /// A status's leading icon; `nil` for every other role.
    public let icon: Icon?

    /// Resolve `role` with `traits` (any order, any repeats).
    public init(_ role: Role, _ traits: StyleTrait...) {
        self.init(role, traits: traits)
    }

    public init(_ role: Role, traits: [StyleTrait]) {
        let base = RoleBase(role)
        var intent = traits.compactMap(\.intentValue).max { $0.rank < $1.rank } ?? base.intent
        var emphasis = traits.compactMap(\.emphasisValue).max { $0.rank < $1.rank } ?? base.emphasis
        if !role.isControl, emphasis == .prominent { emphasis = .glass }
        if role.isControl, emphasis == .prominent, intent == .neutral { intent = .primary }

        self.role = role
        self.intent = intent
        self.emphasis = emphasis
        self.tint = Self.tint(role: role, intent: intent, emphasis: emphasis)
        self.shape = base.shape
        self.padding = base.padding
        self.fillsWidth = base.fillsWidth
        self.foreground = base.foreground
        self.icon = base.icon
    }

    private static func tint(role: Role, intent: Intent, emphasis: Emphasis) -> Tint? {
        guard let hue = intent.hue else { return nil }
        if role.isControl, emphasis == .prominent, intent == .primary { return nil }
        if !role.isControl, emphasis == .plain { return nil }
        return Tint(hue: hue, strength: TintScale.strength(role: role, intent: intent))
    }
}

extension StyleTrait {
    var intentValue: Intent? {
        if case .intent(let intent) = self { return intent }
        return nil
    }

    var emphasisValue: Emphasis? {
        if case .emphasis(let emphasis) = self { return emphasis }
        return nil
    }
}

/// How hard a surface is tinted, per use. The only place the numbers live (ADR 0022):
/// two canonical steps, and one off-scale entry kept so today's look does not move.
enum TintScale {
    /// `nil` for a control: its button style decides how its `.tint` is mixed in.
    static func strength(role: Role, intent: Intent) -> TintStrength? {
        switch role {
        case .action:
            return nil
        case .status:
            // A chip that wants the person is strong; one that only informs is soft.
            return intent == .caution || intent == .destructive ? .strong : .soft
        case .card:
            // TODO(style-roles): the card's caution is `.legacySoft` (0.22), the status chip's
            // caution is `.strong` (0.35), and the controls row's Interrupt is a full-colour
            // button tint: three strengths for one intent. The card takes `.soft` in iteration 2.
            return intent == .caution ? .legacySoft : .soft
        }
    }
}

/// A role's defaults and fixed attributes, read off the code at 72a1d02 (`StatusCapsule`,
/// `ApprovalCardView`, 2026-10-10).
private struct RoleBase {
    let intent: Intent
    let emphasis: Emphasis
    let shape: SurfaceShape
    let padding: Padding
    let fillsWidth: Bool
    let foreground: Foreground
    let icon: Icon?

    init(_ role: Role) {
        switch role {
        case .action:
            intent = .neutral
            emphasis = .glass
            shape = .system
            padding = .zero
            fillsWidth = false
            foreground = .inherited
            icon = nil
        case .status(let kind):
            intent = kind.intent
            emphasis = .glass
            shape = .capsule
            padding = Padding(horizontal: 12, vertical: 6)
            fillsWidth = false
            foreground = kind.foreground
            icon = kind.icon
        case .card:
            intent = .neutral
            emphasis = .glass
            shape = .rounded(.surface)
            padding = Padding(horizontal: 14, vertical: 14)
            fillsWidth = true
            foreground = .inherited
            icon = nil
        }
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
