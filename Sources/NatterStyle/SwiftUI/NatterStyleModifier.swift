import SwiftUI

// The SwiftUI half of NatterStyle: the one place a resolved `StyleSpec` becomes modifiers.
//
// Two rules keep the migration from changing a single pixel, and keep it that way:
//
// 1. Each role emits exactly the modifier chain its call site wrote by hand before
//    (2026-10-10, at 72a1d02). A status capsule is foreground, then padding, then a glass
//    effect in a capsule; a card is padding, then a full-width frame, then a glass effect in
//    a continuous rounded rectangle; a control is a button style and a tint.
// 2. STRUCTURE depends on the role, never on a value that changes while the app runs. A
//    status's kind, intent and tint reach SwiftUI as arguments to a single modifier, so a
//    change of status stays a change of value and the glass tint animates as it did. Only the
//    emphasis and the role choose a branch, and a call site fixes those when it is written.
//    One more branch, for a CONTROL: whether it has a tint at all (see `control`), because an
//    untinted control must carry no `.tint` modifier, exactly as before the migration. A call
//    site that flips a control between a tinted and an untinted intent at runtime therefore
//    replaces its Button; nothing migrated so far does.
//    And one for a status ICON (`natterStatusIconStyle`): whether its look colours it apart
//    from the text. That is a function of the icon (`StatusStyleTests` pins it), and the view
//    keys the icon's identity on the icon, so the branch never flips inside one view.
//    And one for the SYMBOL of a label (`symbolled`, iteration 2b): whether the role's resolved
//    `symbolRendering` is `.inherited`. That is a function of the role (`SectionHeaderStyleTests`
//    pins it), so a status, a card or a badge never takes the other branch.

extension Hue {
    /// The colour, spelled as the call sites spelled it before (`.red`, `.orange`,
    /// `.accentColor`), so the pixels do not move.
    public var color: Color {
        switch self {
        case .accent: .accentColor
        case .orange: .orange
        case .red: .red
        case .green: .green
        case .blue: .blue
        case .purple: .purple
        }
    }
}

extension Intent {
    /// The colour a label or an icon takes to carry this intent; the primary label colour
    /// for `neutral`.
    public var color: Color { hue?.color ?? .primary }
}

extension Foreground {
    /// The colour this foreground draws in for a surface of `intent`; `nil` for `inherited`,
    /// which leaves the colour to the content.
    func color(for intent: Intent) -> Color? {
        switch self {
        case .inherited: nil
        case .primary: .primary
        case .secondary: .secondary
        case .intent: intent.color
        }
    }
}

extension Image {
    /// The glyph the registry assigns to a concept. An `Image` cannot carry an overlay, so a
    /// concept that has one (only `bargeInOff`) must be drawn with `ConceptIcon` or
    /// `Label(_:concept:)`: asking this initializer for it is a programming error, loud in a
    /// debug build instead of a silently wrong icon.
    public init(concept: Concept) {
        assert(concept.overlay == nil, "\(concept) has an overlay, which an Image cannot draw: use ConceptIcon or Label(_:concept:)")
        self.init(systemName: concept.glyph)
    }
}

extension Label where Title == Text, Icon == ConceptIcon {
    /// A label whose icon is the concept, overlay included:
    /// `Label("Stop", concept: .stop)`, never `Label("Stop", systemImage: "stop.fill")`. The
    /// same two spellings of the title as SwiftUI's own `Label(_:systemImage:)`.
    public init(_ titleKey: LocalizedStringKey, concept: Concept) {
        self.init {
            Text(titleKey)
        } icon: {
            ConceptIcon(concept)
        }
    }

    public init<S: StringProtocol>(_ title: S, concept: Concept) {
        self.init {
            Text(title)
        } icon: {
            ConceptIcon(concept)
        }
    }
}

extension View {
    /// Style this view as `role`, modified by `traits` in any order:
    ///
    ///     Button("Deny") { … }.natterStyle(.action, .destructive, .glass)
    ///
    /// The rules that combine them are `StyleSpec`'s.
    public func natterStyle(_ role: Role, _ traits: StyleTrait...) -> some View {
        modifier(NatterStyleModifier(spec: StyleSpec(role, traits: traits)))
    }

    /// A status icon's own colour, where its look gives it one: red on a failed capsule, whose
    /// text is primary. Nothing for every other look, so the icon inherits the capsule's. Apply
    /// it to the icon INSIDE the `.id` that keys the icon's identity, never to the capsule:
    /// the capsule must not be replaced when the look changes, or its tint stops animating.
    public func natterStatusIconStyle(_ kind: StatusKind) -> some View {
        modifier(NatterStatusIconModifier(spec: StyleSpec(.status(kind))))
    }

    /// A status icon's animation. Both effects repeat, as they did in StatusCapsule.
    @ViewBuilder
    public func natterSymbolEffect(_ effect: SymbolEffect?) -> some View {
        switch effect {
        case .pulse?:
            symbolEffect(.pulse, options: .repeating)
        case .variableColorIterative?:
            symbolEffect(.variableColor.iterative, options: .repeating)
        case nil:
            self
        }
    }
}

struct NatterStatusIconModifier: ViewModifier {
    let spec: StyleSpec

    @ViewBuilder
    func body(content: Content) -> some View {
        if let color = spec.iconForeground.color(for: spec.intent) {
            content.foregroundStyle(color)
        } else {
            content
        }
    }
}

struct NatterStyleModifier: ViewModifier {
    let spec: StyleSpec

    @ViewBuilder
    func body(content: Content) -> some View {
        if spec.role.isControl {
            control(content)
        } else {
            glassed(padded(foregrounded(symbolled(content))))
        }
    }

    // MARK: - A control

    /// A button style and, when the spec has one, a tint. A control WITHOUT a tint (neutral, or
    /// prominent primary, which the system already draws in the accent) gets no `.tint`
    /// modifier at all, as it had none before the migration: `.tint(nil)` would also RESET a
    /// tint inherited from an ancestor (nothing the migrated views sit under tints today).
    ///
    /// The cost is identity. A call site whose intent flips at runtime between an untinted and
    /// a tinted look swaps between two branches, so SwiftUI replaces the Button where it would
    /// otherwise animate the change. Nothing migrated so far flips: each button's intent is
    /// fixed where it is written. ControlsBar's mic button does (its original passed
    /// `.tint(micOpen ? .red : nil)`), so iteration 2 has to choose, when it migrates that
    /// file, between accepting the replacement and giving the call site a trait that always
    /// emits the modifier.
    ///
    /// Which overload: the original views wrote `.tint(.red)`, which selects
    /// `tint(_: Color?)`; a `Color` VALUE, as here, selects the generic
    /// `tint<S: ShapeStyle>(_: S?)`, which writes an `AnyShapeStyle` environment value instead
    /// of a `Color` one (checked in SIL, 2026-10-10). The render proof of 2026-10-10 found no
    /// difference for the one tinted control it drew through this adapter (Deny); the
    /// implicit-member spelling is the way back to the original overload if one ever shows.
    @ViewBuilder
    private func control(_ content: Content) -> some View {
        switch spec.emphasis {
        case .plain: tinted(content.buttonStyle(.borderless))
        case .glass: tinted(content.buttonStyle(.glass))
        case .prominent: tinted(content.buttonStyle(.glassProminent))
        }
    }

    @ViewBuilder
    private func tinted<V: View>(_ view: V) -> some View {
        if let hue = spec.tint?.hue {
            view.tint(hue.color)
        } else {
            view
        }
    }

    // MARK: - A surface

    private var foregroundColor: Color? { spec.foreground.color(for: spec.intent) }

    /// One `.foregroundStyle` whose colour is a value, or none at all. Which of the two a
    /// role gets never changes at runtime (a status always sets one, a card never does).
    @ViewBuilder
    private func foregrounded<V: View>(_ view: V) -> some View {
        if let color = foregroundColor {
            view.foregroundStyle(color)
        } else {
            view
        }
    }

    /// A role that styles the symbol of a label (the section header) puts a label style on it; a
    /// role that leaves symbols to the system adds NO modifier, so a status, a card and a badge get
    /// the modifiers they got before this branch existed (what the branch adds to them is a
    /// conditional wrapper that always takes its first case, like `tinted` and `foregrounded`). Which
    /// of the two a role gets never changes at runtime.
    @ViewBuilder
    private func symbolled<V: View>(_ view: V) -> some View {
        switch spec.symbolRendering {
        case .inherited:
            view
        case .hierarchical:
            view.labelStyle(NatterSymbolLabelStyle(
                color: spec.iconForeground.color(for: spec.intent), slot: spec.symbolSlot.map { CGFloat($0) }))
        }
    }

    @ViewBuilder
    private func padded<V: View>(_ view: V) -> some View {
        let insets = EdgeInsets(
            top: spec.padding.vertical, leading: spec.padding.horizontal,
            bottom: spec.padding.vertical, trailing: spec.padding.horizontal)
        if spec.fillsWidth {
            view.padding(insets).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            view.padding(insets)
        }
    }

    /// Plain `.regular` glass unless the spec carries a tint: never a clear tint.
    private var glass: Glass {
        guard let tint = spec.tint, let strength = tint.strength else { return .regular }
        return Glass.regular.tint(tint.hue.color.opacity(strength.opacity))
    }

    @ViewBuilder
    private func glassed<V: View>(_ view: V) -> some View {
        if spec.emphasis == .plain {
            view
        } else {
            switch spec.shape {
            case .system:
                view
            case .capsule:
                view.glassEffect(glass, in: Capsule())
            case .rounded(let radius):
                view.glassEffect(glass, in: RoundedRectangle(cornerRadius: radius.rawValue, style: .continuous))
            }
        }
    }
}
