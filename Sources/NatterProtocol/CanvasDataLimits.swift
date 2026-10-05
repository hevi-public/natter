import Foundation

/// The counts the d3 templates accept (ADR 0019 item 3, natter#215,
/// 2026-10-03). One list for the three places that state them: the `show`
/// tool's description (`CanvasTemplateName.dataDescription`), NatterDisplay's
/// shape check (`ShowDataShape`), and each template's own JavaScript
/// (`limits` in its `*-logic.js`). A test in NatterCompositionTests compares
/// the JavaScript's numbers with these, so the page never refuses what the
/// tool accepted, and the tool never accepts what the page would refuse.
///
/// Each bound is what the template draws legibly and lays out in well under a
/// second (measured 2026-10-03: 200 nodes and 800 random cyclic edges lay
/// out in about 0.15 s), not an arbitrary round number. They exist because
/// the agent can never learn that a page refused its data: a refusal there is
/// only "This panel couldn't be rendered." (ADR 0019 item 2(h)).
public enum CanvasDataLimits {
    public static let graphNodes = 200
    public static let graphEdges = 800
    /// The palette has eight categorical slots and never cycles a ninth.
    public static let chartSeries = 8
    public static let chartPointsPerSeries = 1_000
    public static let timelineEvents = 1_000
}
