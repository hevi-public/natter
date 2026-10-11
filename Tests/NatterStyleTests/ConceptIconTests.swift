import SwiftUI
@testable import NatterStyle
import Testing

// The slash laid over `ear` for barge-in off (ADR 0022, Decided 4), as geometry: the paths the two
// shapes make for a given frame. No window and no rendering. What it looks like beside the system's
// own `mic.slash` was compared in a scratch render, 2026-10-10; these pin the properties that
// comparison found it needs: which way it runs, how thick it is, and that a gap is cut around it.

struct SlashGeometryTests {
    /// Taller than wide, like `ear` and `mic` at a label's size.
    static let tall = CGRect(x: 0, y: 0, width: 100, height: 140)
    /// Square, so a point's distance from the diagonal is easy to work out: |x - y| / sqrt(2).
    static let square = CGRect(x: 0, y: 0, width: 100, height: 100)

    @Test("the slash runs from the top leading corner to the bottom trailing corner, the way mic.slash does, and not the other way")
    func direction() {
        let slash = SlashLine().path(in: Self.tall)
        #expect(slash.contains(CGPoint(x: 4, y: 5)))
        #expect(slash.contains(CGPoint(x: 96, y: 135)))
        #expect(slash.contains(CGPoint(x: 50, y: 70)))
        #expect(!slash.contains(CGPoint(x: 96, y: 5)))
        #expect(!slash.contains(CGPoint(x: 4, y: 135)))
    }

    @Test("the slash is about 7% of the frame's height thick, the weight of the glyph's own stroke")
    func thickness() {
        let slash = SlashLine().path(in: Self.square)
        // Half the width is 3.5 on a frame 100 tall.
        #expect(slash.contains(CGPoint(x: 52, y: 48)))
        #expect(!slash.contains(CGPoint(x: 53, y: 47)))
    }

    @Test("a gap is cut out of the glyph around the slash, wider than the slash itself, and the rest is kept")
    func gap() {
        let mask = SlashGapMask().path(in: Self.square)
        // Even-odd fill: what the frame and the gap share is left out of the mask.
        #expect(!mask.contains(CGPoint(x: 50, y: 50), eoFill: true))
        #expect(!mask.contains(CGPoint(x: 54, y: 46), eoFill: true))
        #expect(mask.contains(CGPoint(x: 60, y: 40), eoFill: true))
        #expect(mask.contains(CGPoint(x: 90, y: 10), eoFill: true))
    }
}
