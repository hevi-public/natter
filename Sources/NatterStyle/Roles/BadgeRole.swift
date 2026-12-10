// The badge role: a small tag or count beside content, the approval card's "+N more" (ADR 0022,
// added 2026-10-10 with the audit's F9). Its defaults and how hard its tint is mixed.

extension RoleBase {
    /// A capsule of plain glass, padding 8 x 2 (a status is 12 x 6), secondary text, hugging
    /// its content. Neutral until a trait gives it an intent. The 2 is what keeps the card's
    /// header row the height it has without a badge: a taller capsule moved the card by 2 pt
    /// every time a second approval queued (scratch render, 2026-10-10).
    static let badge = RoleBase(
        intent: .neutral, emphasis: .glass, shape: .capsule,
        padding: Padding(horizontal: 8, vertical: 2), fillsWidth: false,
        foreground: .secondary, icon: nil)
}

extension TintScale {
    /// A badge informs and never wants the person: `soft`, whatever its intent.
    static func badge(intent: Intent) -> TintStrength? { .soft }
}
