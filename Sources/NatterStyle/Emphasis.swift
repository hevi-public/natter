// Emphasis: how much material an element has. The second axis of a style (ADR 0022).

/// How loud an element is, named by weight and not by the SwiftUI mechanism that draws
/// it. The role decides the mechanism: a control gets a button style, a surface gets a
/// glass effect, so one word covers both and the same look has one spelling.
public enum Emphasis: String, CaseIterable, Sendable {
    /// No material. The intent colours the label (a control) or nothing at all (a surface).
    case plain
    /// Liquid Glass. The intent tints it: `.buttonStyle(.glass)` + `.tint` on a control,
    /// `.glassEffect(.regular.tint(…))` on a surface. Untinted when the intent is neutral.
    case glass
    /// The one commit action of a screen: `.buttonStyle(.glassProminent)`. Controls only;
    /// on a surface it resolves to `.glass` (ADR 0022, rule 3).
    case prominent
}

extension Emphasis {
    /// Conflict precedence, higher wins (ADR 0022, rule 2). The louder request wins
    /// because a conflict is an authoring mistake, and a loud mistake is seen in review
    /// where a request that silently vanished is not.
    public var rank: Int {
        switch self {
        case .plain: 0
        case .glass: 1
        case .prominent: 2
        }
    }
}
