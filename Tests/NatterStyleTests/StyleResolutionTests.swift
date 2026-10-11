@testable import NatterStyle
import Testing

// The resolver's rules, one suite per rule family (StyleSpec's doc comment and ADR 0022
// number them). Every expectation here is a decision somebody can disagree with, so each
// states the value it pins, not just "is not nil".

/// All orderings of `items`. Small inputs only.
func permutations<T>(_ items: [T]) -> [[T]] {
    guard items.count > 1 else { return [items] }
    return items.indices.flatMap { index -> [[T]] in
        var rest = items
        let head = rest.remove(at: index)
        return permutations(rest).map { [head] + $0 }
    }
}

struct IntentHueTests {
    @Test("each intent draws from its own colour family and neutral has none", arguments: [
        (Intent.neutral, Hue?.none), (.primary, .accent), (.caution, .orange),
        (.destructive, .red), (.positive, .green), (.info, .blue), (.thinking, .purple),
    ])
    func hue(intent: Intent, expected: Hue?) {
        #expect(intent.hue == expected)
    }
}

struct ConflictPrecedenceTests {
    @Test("intent precedence is strict, ascending from neutral to destructive, so a conflict has one winner")
    func intentRank() {
        let ascending: [Intent] = [.neutral, .thinking, .positive, .info, .primary, .caution, .destructive]
        #expect(ascending.map(\.rank) == ascending.map(\.rank).sorted())
        #expect(Set(ascending.map(\.rank)).count == Intent.allCases.count)
        #expect(Set(ascending) == Set(Intent.allCases))
    }

    @Test("emphasis precedence is strict, ascending from plain to prominent")
    func emphasisRank() {
        let ascending: [Emphasis] = [.plain, .glass, .prominent]
        #expect(ascending.map(\.rank) == ascending.map(\.rank).sorted())
        #expect(Set(ascending.map(\.rank)).count == Emphasis.allCases.count)
        #expect(Set(ascending) == Set(Emphasis.allCases))
    }
}

struct RoleDefaultsTests {
    @Test("an action with no traits is neutral glass with no tint and nothing of its own to draw")
    func actionDefault() {
        let spec = StyleSpec(.action)
        #expect(spec.intent == .neutral)
        #expect(spec.emphasis == .glass)
        #expect(spec.tint == nil)
        #expect(spec.shape == .system)
        #expect(spec.padding == .zero)
        #expect(spec.fillsWidth == false)
        #expect(spec.foreground == .inherited)
        #expect(spec.icon == nil)
    }

    @Test("a card with no traits is neutral glass, untinted, 16 pt continuous, filling the width")
    func cardDefault() {
        let spec = StyleSpec(.card)
        #expect(spec.intent == .neutral)
        #expect(spec.emphasis == .glass)
        #expect(spec.tint == nil)
        #expect(spec.shape == .rounded(.surface))
        #expect(spec.fillsWidth == true)
        #expect(spec.foreground == .inherited)
    }

    @Test("each status kind brings its own intent", arguments: [
        (StatusKind.idle, Intent.neutral), (.busy, .neutral), (.thinking, .thinking),
        (.listening, .positive), (.speaking, .info), (.failed, .destructive),
        (.awaitingApproval, .caution),
    ])
    func statusIntent(kind: StatusKind, expected: Intent) {
        #expect(StyleSpec(.status(kind)).intent == expected)
    }

    @Test("a trait of one axis replaces that axis's default and leaves everything else of the role alone")
    func traitReplacesOnlyItsAxis() {
        let plain = StyleSpec(.status(.listening))
        let overridden = StyleSpec(.status(.listening), .caution)
        #expect(overridden.intent == .caution)
        #expect(overridden.tint?.hue == .orange)
        #expect(overridden.emphasis == plain.emphasis)
        #expect(overridden.foreground == plain.foreground)
        #expect(overridden.icon == plain.icon)
        #expect(overridden.shape == plain.shape)
        #expect(overridden.padding == plain.padding)
    }
}

/// What a control call site in ControlsBar or ApprovalCardView spells, and what it must resolve to.
struct ControlSite: Sendable, CustomTestStringConvertible {
    let name: String
    let traits: [StyleTrait]
    let intent: Intent
    let emphasis: Emphasis
    let tint: Tint?
    var testDescription: String { name }
}

let controlSiteTable: [ControlSite] = [
    ControlSite(name: "Start: primary glass is tinted with the accent", traits: [.primary, .glass],
                intent: .primary, emphasis: .glass, tint: Tint(hue: .accent, strength: nil)),
    ControlSite(name: "Stop: destructive glass is tinted red", traits: [.destructive, .glass],
                intent: .destructive, emphasis: .glass, tint: Tint(hue: .red, strength: nil)),
    ControlSite(name: "Interrupt: caution glass is tinted orange", traits: [.caution, .glass],
                intent: .caution, emphasis: .glass, tint: Tint(hue: .orange, strength: nil)),
    ControlSite(name: "Always allow: neutral glass has no tint", traits: [.glass],
                intent: .neutral, emphasis: .glass, tint: nil),
    ControlSite(name: "Deny: destructive glass is tinted red", traits: [.destructive, .glass],
                intent: .destructive, emphasis: .glass, tint: Tint(hue: .red, strength: nil)),
    ControlSite(name: "Allow once: primary prominent carries no tint of its own", traits: [.primary, .prominent],
                intent: .primary, emphasis: .prominent, tint: nil),
    ControlSite(name: "a plain destructive control is red text: a tint and no material", traits: [.destructive, .plain],
                intent: .destructive, emphasis: .plain, tint: Tint(hue: .red, strength: nil)),
]

struct StyleCombinationTests {
    @Test("each control call site resolves to the look it is drawn with today", arguments: controlSiteTable)
    func controlSites(site: ControlSite) {
        let spec = StyleSpec(.action, traits: site.traits)
        #expect(spec.intent == site.intent)
        #expect(spec.emphasis == site.emphasis)
        #expect(spec.tint == site.tint)
    }

    @Test("every intent tints a glass control with its own hue, and neutral with none", arguments: Intent.allCases)
    func intentTintsControl(intent: Intent) {
        let spec = StyleSpec(.action, .intent(intent), .glass)
        #expect(spec.intent == intent)
        #expect(spec.tint?.hue == intent.hue)
    }

    @Test("every emphasis reaches a control unchanged when its intent allows it", arguments: Emphasis.allCases)
    func emphasisReachesControl(emphasis: Emphasis) {
        let spec = StyleSpec(.action, .destructive, .emphasis(emphasis))
        #expect(spec.emphasis == emphasis)
        #expect(spec.intent == .destructive)
    }

    @Test("an intent and an emphasis never conflict: both are applied")
    func differentAxesCombine() {
        let spec = StyleSpec(.action, .caution, .plain)
        #expect(spec.intent == .caution)
        #expect(spec.emphasis == .plain)
    }
}

struct StyleOrderTests {
    @Test("the same traits in any order resolve to the same style", arguments: [
        [StyleTrait.destructive, .glass],
        [.caution, .destructive, .primary],
        [.plain, .glass, .prominent],
        [.info, .prominent, .plain, .positive, .glass],
    ])
    func anyOrder(traits: [StyleTrait]) {
        let roles: [Role] = [.action, .card, .badge, .sectionHeader, .status(.listening), .status(.failed)]
        for role in roles {
            let expected = StyleSpec(role, traits: traits)
            for ordering in permutations(traits) {
                #expect(StyleSpec(role, traits: ordering) == expected, "\(role) with \(ordering)")
            }
        }
    }
}

struct StyleConflictTests {
    @Test("when two intents are named the higher-ranked one wins, wherever it stands",
          arguments: Intent.allCases.flatMap { first in Intent.allCases.map { (first, $0) } })
    func intentConflict(first: Intent, second: Intent) {
        let winner = first.rank >= second.rank ? first : second
        // A plain control: rules 3 and 4 (prominent) are not in play.
        #expect(StyleSpec(.action, .intent(first), .intent(second), .plain).intent == winner)
        #expect(StyleSpec(.action, .intent(second), .intent(first), .plain).intent == winner)
    }

    @Test("when two emphases are named the louder one wins, wherever it stands",
          arguments: Emphasis.allCases.flatMap { first in Emphasis.allCases.map { (first, $0) } })
    func emphasisConflict(first: Emphasis, second: Emphasis) {
        let winner = first.rank >= second.rank ? first : second
        #expect(StyleSpec(.action, .primary, .emphasis(first), .emphasis(second)).emphasis == winner)
        #expect(StyleSpec(.action, .primary, .emphasis(second), .emphasis(first)).emphasis == winner)
    }

    @Test("naming a trait twice changes nothing")
    func repeatIsIdempotent() {
        #expect(StyleSpec(.action, .destructive, .destructive, .glass, .glass) == StyleSpec(.action, .destructive, .glass))
    }

    @Test("a destructive request is never downgraded by a quieter intent named alongside it")
    func destructiveNeverDowngraded() {
        for quieter in Intent.allCases where quieter != .destructive {
            #expect(StyleSpec(.action, .destructive, .intent(quieter)).intent == .destructive)
            #expect(StyleSpec(.action, .intent(quieter), .destructive).intent == .destructive)
        }
    }
}

struct StyleDowngradeTests {
    @Test("prominent on a surface resolves to glass: only a control has a prominent form", arguments: [
        Role.card, .badge, .sectionHeader, .status(.idle), .status(.awaitingApproval),
    ])
    func prominentSurface(role: Role) {
        #expect(StyleSpec(role, .prominent).emphasis == .glass)
    }

    @Test("a prominent control is never neutral: it resolves to primary, and carries no tint of its own")
    func prominentControlIsPrimary() {
        let spec = StyleSpec(.action, .prominent)
        #expect(spec.intent == .primary)
        #expect(spec.emphasis == .prominent)
        #expect(spec.tint == nil)
    }

    @Test("a prominent control keeps another intent and is tinted with it")
    func prominentControlKeepsIntent() {
        let spec = StyleSpec(.action, .destructive, .prominent)
        #expect(spec.intent == .destructive)
        #expect(spec.tint == Tint(hue: .red, strength: nil))
    }

    @Test("a neutral surface is never tinted: it stays plain regular glass", arguments: [
        Role.card, .badge, .status(.idle), .status(.busy),
    ])
    func neutralSurfaceUntinted(role: Role) {
        #expect(StyleSpec(role).tint == nil)
        #expect(StyleSpec(role, .neutral).tint == nil)
    }

    @Test("a surface with no material has no tint to draw", arguments: [Role.card, .badge, .sectionHeader, .status(.failed)])
    func plainSurfaceUntinted(role: Role) {
        let spec = StyleSpec(role, .caution, .plain)
        #expect(spec.emphasis == .plain)
        #expect(spec.intent == .caution)
        #expect(spec.tint == nil)
    }
}
