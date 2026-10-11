// The values a resolved style is made of. Plain data: no SwiftUI, no colours, no fonts.
// `SwiftUI/NatterStyleModifier.swift` is the only place they become pixels.

/// How strongly a surface's tint is mixed into its glass. Looked up per USE (role and
/// intent), never typed at a call site: `TintScale.strength(role:intent:)`.
///
/// The scale has two steps and no others (ADR 0022). The approval card's 0.22, the one
/// off-scale value the code once drew, was retired on 2026-10-10 (iteration 2, Decided 2): the
/// card takes `soft`.
public enum TintStrength: Double, CaseIterable, Sendable {
    /// A calm surface or a chip that only informs: listening, speaking, the approval card.
    case soft = 0.25
    /// A chip that wants the person: awaiting approval, failed.
    case strong = 0.35

    public var opacity: Double { rawValue }
}

/// A tint: which colour family, and (for a surface) how strongly.
public struct Tint: Equatable, Sendable {
    public let hue: Hue
    /// `nil` for a control. A button style decides for itself how its `.tint` is mixed in.
    public let strength: TintStrength?
}

/// The outline of a surface. One radius scale, continuous corners.
public enum SurfaceShape: Equatable, Sendable {
    /// A control: the button style draws its own shape.
    case system
    case capsule
    case rounded(Radius)
}

/// Corner radii, in points. The scale has the steps the code uses today; a field is 20 in
/// ControlsBar (a reserved role, so not a case yet) and TODO(style-roles) may fold into 16.
public enum Radius: Double, CaseIterable, Sendable {
    /// Cards, and (reserved) bubbles.
    case surface = 16
}

/// The inset between a surface's edge and its content, in points.
public struct Padding: Equatable, Sendable {
    public let horizontal: Double
    public let vertical: Double

    public static let zero = Padding(horizontal: 0, vertical: 0)
}

/// The colour a surface gives its content. Drawn as `Color`, not as a hierarchical style:
/// that is how StatusCapsule draws it today.
public enum Foreground: Equatable, Sendable {
    /// Leave it alone: the content (and the system's button styles) choose.
    case inherited
    case primary
    case secondary
    /// The colour of the resolved intent.
    case intent
}

/// A symbol animation. Both repeat; both are how StatusCapsule animates today.
public enum SymbolEffect: Hashable, Sendable {
    case pulse
    case variableColorIterative
}

/// How a role draws the symbols inside it. The system draws a symbol in one colour, and every
/// role but a section header leaves it so (ADR 0022 kept symbol rendering "monochrome
/// throughout"; the section header, iteration 2b, is the first role to ask for more).
public enum SymbolRendering: Equatable, Sendable {
    /// Leave it to the system: one colour.
    case inherited
    /// Hierarchical: a symbol's layers in descending opacity of one colour, so a symbol that has a
    /// badge or a second layer (a folder with a gear, a shield with a lock) reads with depth in a
    /// muted colour.
    case hierarchical
}

/// What a status shows in front of its text. Hashable so a view can key its identity on the
/// icon: two looks with the same icon (starting, installing and thinking share a spinner)
/// share one view, as they did before there was a kind per look.
public enum Icon: Hashable, Sendable {
    case symbol(Concept, effect: SymbolEffect?)
    /// A spinner. A `ProgressView` is not a glyph, so it is not a `Concept`.
    case progress
}
