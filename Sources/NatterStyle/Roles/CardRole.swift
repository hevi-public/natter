// The card role: a pinned banner that fills the width, the approval card (ADR 0022). Its
// defaults and how hard its tint is mixed.

extension RoleBase {
    /// 16 pt continuous corners, padding 14, spanning the width, the content at the leading
    /// edge. Neutral glass until a trait gives it an intent.
    static let card = RoleBase(
        intent: .neutral, emphasis: .glass, shape: .rounded(.surface),
        padding: Padding(horizontal: 14, vertical: 14), fillsWidth: true,
        foreground: .inherited, icon: nil)
}

extension TintScale {
    /// A card is a calm surface, whatever its intent: `soft`. Caution therefore reads
    /// `soft` on a card and `strong` on a status chip (which wants the person), and is a
    /// full-colour button tint on Interrupt.
    static func card(intent: Intent) -> TintStrength? { .soft }
}
