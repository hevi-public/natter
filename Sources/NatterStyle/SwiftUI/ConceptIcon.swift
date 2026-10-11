import SwiftUI

// The SwiftUI half of the symbol registry that an `Image` cannot do: a glyph with an overlay laid
// over it (ADR 0022, Decided 4). `Image(concept:)` and `Label(_:concept:)` are in
// `NatterStyleModifier.swift`.

/// A concept drawn as the registry says: its glyph and, where it has one, the overlay laid over it.
/// Barge-in off is `ear` with a slash, because `ear.slash` is not a symbol and nothing else in the
/// OS's ear family means "off". It is a View and not an `Image` because an `Image` cannot carry an
/// overlay; a concept with none draws exactly the `Image` that `Image(concept:)` does.
public struct ConceptIcon: View {
    private let concept: Concept

    /// `nonisolated` like SwiftUI's own `Text` and `Image` initializers: a `View` is main-actor
    /// isolated, and `Label`'s `icon:` closure is not, so without it building a label warns.
    /// It stores one `Sendable` value, so it is safe to call from anywhere.
    public nonisolated init(_ concept: Concept) {
        self.concept = concept
    }

    @ViewBuilder
    public var body: some View {
        switch concept.overlay {
        case nil:
            Image(systemName: concept.glyph)
        case .slash?:
            // The gap is cut out of the glyph first, then the line is drawn over it: the way the
            // system's own slash variants (`mic.slash`) look.
            Image(systemName: concept.glyph)
                .mask { SlashGapMask().fill(style: FillStyle(eoFill: true)) }
                .overlay { SlashLine().fill() }
        }
    }
}

/// A diagonal from the top leading corner to the bottom trailing corner of the frame it is given,
/// the way `mic.slash` runs, grown a little past the corners. Its width is a fixed share of the
/// frame's height, which is about the stroke SF Symbols draw at regular weight (compared against
/// `mic.slash` at 13 and 17 pt in a scratch render, 2026-10-10). Geometry, not a second symbol,
/// so there is no name to misspell and the stroke follows the glyph's size.
struct SlashLine: Shape {
    /// The line's width as a share of the frame's height.
    static let strokeRatio: CGFloat = 0.07
    /// How far the line runs past each corner, as a share of the frame's width and height.
    static let overshoot: CGFloat = 0.02

    /// 1 for the line itself; the gap knocked out of the glyph around it is wider.
    var widthFactor: CGFloat = 1

    func path(in rect: CGRect) -> Path {
        var line = Path()
        line.move(to: CGPoint(x: rect.minX - rect.width * Self.overshoot, y: rect.minY - rect.height * Self.overshoot))
        line.addLine(to: CGPoint(x: rect.maxX + rect.width * Self.overshoot, y: rect.maxY + rect.height * Self.overshoot))
        return line.strokedPath(StrokeStyle(lineWidth: rect.height * Self.strokeRatio * widthFactor, lineCap: .round))
    }
}

/// The frame with the slash's gap cut out of it, for masking the glyph: fill it with the even-odd
/// rule, so what the frame and the gap share is left out.
struct SlashGapMask: Shape {
    /// The gap is this many line widths wide.
    static let gapFactor: CGFloat = 2.5

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        path.addPath(SlashLine(widthFactor: Self.gapFactor).path(in: rect))
        return path
    }
}
