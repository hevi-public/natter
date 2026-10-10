// The values a resolved style is made of. Plain data: no SwiftUI, no colours, no fonts.
// `SwiftUI/NatterStyleModifier.swift` is the only place they become pixels.

/// How strongly a surface's tint is mixed into its glass. Looked up per USE (role and
/// intent), never typed at a call site: `TintScale.strength(role:intent:)`.
///
/// The canonical scale has two steps. The third case is the one off-scale value the code
/// draws today and is pinned so the migration changes nothing visible.
public enum TintStrength: Double, CaseIterable, Sendable {
    /// A calm surface or a chip that only informs: listening, speaking.
    case soft = 0.25
    /// A chip that wants the person: awaiting approval, failed.
    case strong = 0.35
    /// The approval card's tint as drawn at 72a1d02. TODO(style-roles): 0.03 below `soft`,
    /// by accident rather than design (the audit lists caution orange at three strengths).
    /// Iteration 2 deletes this case and the card takes `.soft`; that is a visible change
    /// and gets its own before/after render.
    case legacySoft = 0.22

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
public enum SymbolEffect: Equatable, Sendable {
    case pulse
    case variableColorIterative
}

/// What a status shows in front of its text.
public enum Icon: Equatable, Sendable {
    case symbol(Concept, effect: SymbolEffect?)
    /// A spinner. A `ProgressView` is not a glyph, so it is not a `Concept`.
    case progress
}
