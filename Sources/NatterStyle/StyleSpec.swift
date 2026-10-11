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
    /// The colour of that icon when it is not the text's own: a failed capsule has primary
    /// text and a red icon, and a section header a secondary symbol beside the title the system
    /// draws. `.inherited` for every other look and role.
    public let iconForeground: Foreground
    /// How the symbols inside the element are drawn: `.inherited` (the system's one colour) for
    /// every role but a section header, whose symbol is hierarchical.
    public let symbolRendering: SymbolRendering
    /// The width, in points, of the slot a label's symbol is centred in, so that the titles of a
    /// column of labels start at one x whatever glyph precedes them. `nil` leaves a symbol its own
    /// width, as for every role but a section header.
    public let symbolSlot: Double?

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
        self.iconForeground = base.iconForeground
        self.symbolRendering = base.symbolRendering
        self.symbolSlot = base.symbolSlot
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
/// two canonical steps. One entry per role, each in that role's own file under `Roles/`.
enum TintScale {
    /// `nil` for a control: its button style decides how its `.tint` is mixed in.
    static func strength(role: Role, intent: Intent) -> TintStrength? {
        switch role {
        case .action: action(intent: intent)
        case .status: status(intent: intent)
        case .card: card(intent: intent)
        case .badge: badge(intent: intent)
        case .sectionHeader: sectionHeader(intent: intent)
        }
    }
}

/// A role's defaults and fixed attributes, read off the code at 72a1d02 (`StatusCapsule`,
/// `ApprovalCardView`, 2026-10-10). Each role's values are in its own file under `Roles/`.
struct RoleBase {
    let intent: Intent
    let emphasis: Emphasis
    let shape: SurfaceShape
    let padding: Padding
    let fillsWidth: Bool
    let foreground: Foreground
    let icon: Icon?
    /// Only a status and a section header set it, so every other role's values leave it out.
    var iconForeground: Foreground = .inherited
    /// Only a section header sets it, so every other role's values leave it out.
    var symbolRendering: SymbolRendering = .inherited
    /// Only a section header sets it, so every other role's values leave it out.
    var symbolSlot: Double? = nil
}

extension RoleBase {
    init(_ role: Role) {
        switch role {
        case .action: self = .action
        case .status(let kind): self = .status(kind)
        case .card: self = .card
        case .badge: self = .badge
        case .sectionHeader: self = .sectionHeader
        }
    }
}
