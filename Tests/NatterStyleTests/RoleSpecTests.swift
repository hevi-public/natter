@testable import NatterStyle
import Testing

// The exact style of each role the two migrated views use. Written as the literals those views
// drew at 72a1d02 (`StatusCapsule.swift`, `ApprovalCardView.swift`, 2026-10-10: the data half of
// the migration's "zero visible change" claim), and changed since only where iteration 2 says
// so (2026-10-10, ADR 0022 Decided): the card's canonical soft tint, a failed capsule's primary
// text with a red icon, and thinking's own purple soft tint.

/// What `StatusCapsule` draws for one kind: glass tint (hue, opacity) or none, text colour, icon,
/// and the icon's own colour when it is not the text's.
struct StatusExpectation: Sendable, CustomTestStringConvertible {
    let kind: StatusKind
    let intent: Intent
    let tint: Hue?
    let opacity: Double?
    let foreground: Foreground
    var iconForeground: Foreground = .inherited
    let icon: Icon
    var testDescription: String { "\(kind)" }
}

let statusExpectations: [StatusExpectation] = [
    StatusExpectation(kind: .idle, intent: .neutral, tint: nil, opacity: nil,
                      foreground: .secondary, icon: .symbol(.statusIdle, effect: nil)),
    StatusExpectation(kind: .busy, intent: .neutral, tint: nil, opacity: nil,
                      foreground: .secondary, icon: .progress),
    StatusExpectation(kind: .thinking, intent: .thinking, tint: .purple, opacity: 0.25,
                      foreground: .secondary, icon: .progress),
    StatusExpectation(kind: .listening, intent: .positive, tint: .green, opacity: 0.25,
                      foreground: .secondary, icon: .symbol(.statusListening, effect: .variableColorIterative)),
    StatusExpectation(kind: .speaking, intent: .info, tint: .blue, opacity: 0.25,
                      foreground: .secondary, icon: .symbol(.statusSpeaking, effect: .pulse)),
    StatusExpectation(kind: .failed, intent: .destructive, tint: .red, opacity: 0.35,
                      foreground: .primary, iconForeground: .intent, icon: .symbol(.statusFailed, effect: nil)),
    StatusExpectation(kind: .awaitingApproval, intent: .caution, tint: .orange, opacity: 0.35,
                      foreground: .primary, icon: .symbol(.approvalPending, effect: .pulse)),
]

struct StatusStyleTests {
    @Test("the table below has exactly one row per status kind, so a new kind cannot go unchecked")
    func tableCoversKinds() {
        let kinds = statusExpectations.map(\.kind)
        #expect(Set(kinds) == Set(StatusKind.allCases))
        #expect(kinds.count == StatusKind.allCases.count)
    }

    @Test("each status resolves to its glass tint, text colour, icon and icon colour", arguments: statusExpectations)
    func status(expected: StatusExpectation) {
        let spec = StyleSpec(.status(expected.kind))
        #expect(spec.intent == expected.intent)
        #expect(spec.tint?.hue == expected.tint)
        #expect(spec.tint?.strength?.opacity == expected.opacity)
        #expect(spec.foreground == expected.foreground)
        #expect(spec.iconForeground == expected.iconForeground)
        #expect(spec.icon == expected.icon)
    }

    @Test("a failed capsule reads in primary text and keeps only its icon red: red text on red glass was about 3.5:1")
    func failedIsReadableAndStillRed() {
        let spec = StyleSpec(.status(.failed))
        #expect(spec.foreground == .primary)
        #expect(spec.iconForeground == .intent)
        #expect(spec.intent.hue == .red)
    }

    @Test("looks that share an icon share its colour, so a view can key the icon's identity on the icon alone")
    func iconColourIsAFunctionOfTheIcon() {
        for first in StatusKind.allCases {
            for second in StatusKind.allCases where first.icon == second.icon {
                #expect(StyleSpec(.status(first)).iconForeground == StyleSpec(.status(second)).iconForeground,
                        "\(first) and \(second) share \(first.icon)")
            }
        }
    }

    @Test("thinking is tinted and starting is not: Claude working on a reply no longer looks like the app starting up")
    func thinkingIsTintedBusyIsNot() {
        #expect(StyleSpec(.status(.thinking)).tint == Tint(hue: .purple, strength: .soft))
        #expect(StyleSpec(.status(.busy)).tint == nil)
        #expect(StyleSpec(.status(.thinking)).icon == StyleSpec(.status(.busy)).icon)
    }

    @Test("every status is glass in a capsule with 12 x 6 pt padding, hugging its content", arguments: StatusKind.allCases)
    func statusFrame(kind: StatusKind) {
        let spec = StyleSpec(.status(kind))
        #expect(spec.emphasis == .glass)
        #expect(spec.shape == .capsule)
        #expect(spec.padding == Padding(horizontal: 12, vertical: 6))
        #expect(spec.fillsWidth == false)
    }

    @Test("only a status has an icon, and a spinner is not a symbol")
    func iconBelongsToStatus() {
        #expect(StyleSpec(.action).icon == nil)
        #expect(StyleSpec(.card).icon == nil)
        #expect(StyleSpec(.badge).icon == nil)
        #expect(StyleSpec(.sectionHeader).icon == nil)
        #expect(StyleSpec(.status(.busy)).icon == .progress)
    }

    @Test("no role but a status or a section header colours an icon apart from its text")
    func iconColourBelongsToStatusAndHeader() {
        #expect(StyleSpec(.action, .destructive).iconForeground == .inherited)
        #expect(StyleSpec(.card, .caution).iconForeground == .inherited)
        #expect(StyleSpec(.badge, .info).iconForeground == .inherited)
        #expect(StyleSpec(.sectionHeader).iconForeground == .secondary)
        #expect(StyleSpec(.status(.failed)).iconForeground == .intent)
    }
}

struct SectionHeaderStyleTests {
    @Test("a section header has no material, no tint and no padding, and leaves its title to the system")
    func sectionHeader() {
        let spec = StyleSpec(.sectionHeader)
        #expect(spec.intent == .neutral)
        #expect(spec.emphasis == .plain)
        #expect(spec.tint == nil)
        #expect(spec.shape == .system)
        #expect(spec.padding == .zero)
        #expect(spec.fillsWidth == false)
        // The title is the system's: a header painted secondary all through came out grey and hard to
        // read beside the bold primary headers a grouped form draws (scratch render, 2026-10-11).
        #expect(spec.foreground == .inherited)
        #expect(spec.icon == nil)
    }

    @Test("a section header's symbol is drawn hierarchical and secondary: a light mark beside the title, not a second heading")
    func symbolIsLight() {
        let spec = StyleSpec(.sectionHeader)
        #expect(spec.symbolRendering == .hierarchical)
        #expect(spec.iconForeground == .secondary)
    }

    @Test("a section header's symbols share one 18 pt slot, the width of the widest of them, so every title starts at the same x")
    func symbolsShareASlot() {
        #expect(StyleSpec(.sectionHeader).symbolSlot == 18)
    }

    @Test("an intent named on a header changes neither its symbol nor its lack of a tint: it has no material to tint",
          arguments: Intent.allCases)
    func intentLeavesItAlone(intent: Intent) {
        let spec = StyleSpec(.sectionHeader, .intent(intent))
        #expect(spec.symbolRendering == .hierarchical)
        #expect(spec.iconForeground == .secondary)
        #expect(spec.emphasis == .plain)
        #expect(spec.tint == nil)
    }

    @Test("a header given glass anyway is a calm surface, tinted soft like a card: the strength comes from the scale and never from the call site",
          arguments: Intent.allCases.filter { $0.hue != nil })
    func glassedHeaderIsSoft(intent: Intent) throws {
        let hue = try #require(intent.hue)
        #expect(StyleSpec(.sectionHeader, .intent(intent), .glass).tint == Tint(hue: hue, strength: .soft))
    }

    @Test("no other role asks for hierarchical symbols or gives them a slot: every one leaves them to the system", arguments: [
        Role.action, .card, .badge,
    ] + StatusKind.allCases.map { Role.status($0) })
    func onlyAHeaderStylesSymbols(role: Role) {
        #expect(StyleSpec(role).symbolRendering == .inherited)
        #expect(StyleSpec(role).symbolSlot == nil)
    }
}

struct CardStyleTests {
    @Test("the approval card is orange glass at the canonical soft 0.25, 16 pt continuous corners, 14 pt padding, full width")
    func approvalCard() {
        let spec = StyleSpec(.card, .caution)
        #expect(spec.emphasis == .glass)
        #expect(spec.tint?.hue == .orange)
        #expect(spec.tint?.strength == .soft)
        #expect(spec.tint?.strength?.opacity == 0.25)
        #expect(spec.shape == .rounded(.surface))
        #expect(Radius.surface.rawValue == 16)
        #expect(spec.padding == Padding(horizontal: 14, vertical: 14))
        #expect(spec.fillsWidth == true)
        #expect(spec.foreground == .inherited)
    }

    @Test("the approval card's three buttons resolve to what ApprovalCardView drew")
    func approvalButtons() {
        let allowOnce = StyleSpec(.action, .primary, .prominent)
        let alwaysAllow = StyleSpec(.action, .glass)
        let deny = StyleSpec(.action, .destructive, .glass)
        #expect(allowOnce.emphasis == .prominent && allowOnce.tint == nil)
        #expect(alwaysAllow.emphasis == .glass && alwaysAllow.tint == nil)
        #expect(deny.emphasis == .glass && deny.tint?.hue == .red)
    }
}

struct BadgeStyleTests {
    @Test("a badge is neutral glass in a capsule with 8 x 2 pt padding and secondary text, hugging its content")
    func badge() {
        let spec = StyleSpec(.badge)
        #expect(spec.intent == .neutral)
        #expect(spec.emphasis == .glass)
        #expect(spec.tint == nil)
        #expect(spec.shape == .capsule)
        #expect(spec.padding == Padding(horizontal: 8, vertical: 2))
        #expect(spec.fillsWidth == false)
        #expect(spec.foreground == .secondary)
        #expect(spec.icon == nil)
    }

    @Test("a badge given an intent is tinted soft with that intent's hue: it informs and never wants the person",
          arguments: Intent.allCases.filter { $0.hue != nil })
    func tinted(intent: Intent) {
        let spec = StyleSpec(.badge, .intent(intent))
        #expect(spec.tint?.hue == intent.hue)
        #expect(spec.tint?.strength == .soft)
    }
}

struct TintScaleTests {
    /// Every (role, intent) pair the scale is asked about.
    static let uses: [(Role, Intent)] = {
        let roles: [Role] = [.action, .card, .badge, .sectionHeader] + StatusKind.allCases.map { Role.status($0) }
        return roles.flatMap { role in Intent.allCases.map { (role, $0) } }
    }()

    @Test("the canonical strengths are 0.25 and 0.35, and the scale has no others")
    func canonicalSteps() {
        #expect(TintStrength.soft.opacity == 0.25)
        #expect(TintStrength.strong.opacity == 0.35)
        #expect(TintStrength.allCases == [.soft, .strong])
    }

    @Test("a chip that only informs is soft and a chip that wants the person is strong", arguments: [
        (StatusKind.listening, TintStrength.soft), (.speaking, .soft), (.thinking, .soft),
        (.failed, .strong), (.awaitingApproval, .strong),
    ])
    func statusStrength(kind: StatusKind, expected: TintStrength) {
        #expect(StyleSpec(.status(kind)).tint?.strength == expected)
    }

    @Test("caution is strong on a chip, soft on a card, and a full-colour tint with no strength on a button: written down")
    func cautionStrengths() {
        #expect(StyleSpec(.status(.idle), .caution).tint?.strength == .strong)
        #expect(StyleSpec(.card, .caution).tint?.strength == .soft)
        #expect(StyleSpec(.action, .caution, .glass).tint == Tint(hue: .orange, strength: nil))
    }

    @Test("a card is soft whatever its intent: a calm surface, not a chip that wants the person",
          arguments: Intent.allCases.filter { $0.hue != nil })
    func cardIsSoft(intent: Intent) {
        #expect(StyleSpec(.card, .intent(intent)).tint?.strength == .soft)
    }

    @Test("a surface tint always has a strength and a control tint never does")
    func strengthBelongsToSurfaces() {
        for (role, intent) in Self.uses {
            let spec = StyleSpec(role, .intent(intent))
            guard let tint = spec.tint else { continue }
            #expect((tint.strength != nil) == !role.isControl, "\(role) \(intent)")
        }
    }
}
