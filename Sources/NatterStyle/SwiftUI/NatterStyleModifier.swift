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
        }
    }
}

extension Intent {
    /// The colour a label or an icon takes to carry this intent; the primary label colour
    /// for `neutral`.
    public var color: Color { hue?.color ?? .primary }
}

extension Image {
    /// The glyph the registry assigns to a concept. A concept with an `overlay` (only
    /// `bargeInOff`) is drawn WITHOUT it for now: no view uses one yet, and the adapter learns
    /// to draw overlays in iteration 2 (ADR 0022, Decided 4).
    public init(concept: Concept) {
        self.init(systemName: concept.glyph)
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

struct NatterStyleModifier: ViewModifier {
    let spec: StyleSpec

    @ViewBuilder
    func body(content: Content) -> some View {
        if spec.role.isControl {
            control(content)
        } else {
            glassed(padded(foregrounded(content)))
        }
    }

    // MARK: - A control

    /// A button style and a tint. A neutral control gets `.tint(nil)`, which is what an
    /// untinted button already has, so one call site can switch intent at runtime (a mic
    /// that turns red when open) without changing the shape of the view tree.
    @ViewBuilder
    private func control(_ content: Content) -> some View {
        let tint = spec.tint?.hue.color
        switch spec.emphasis {
        case .plain: content.buttonStyle(.borderless).tint(tint)
        case .glass: content.buttonStyle(.glass).tint(tint)
        case .prominent: content.buttonStyle(.glassProminent).tint(tint)
        }
    }

    // MARK: - A surface

    private var foregroundColor: Color? {
        switch spec.foreground {
        case .inherited: nil
        case .primary: .primary
        case .secondary: .secondary
        case .intent: spec.intent.color
        }
    }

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
