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
    static func card(intent: Intent) -> TintStrength? {
        // TODO(style-roles): the card's caution is `.legacySoft` (0.22), the status chip's
        // caution is `.strong` (0.35), and the controls row's Interrupt is a full-colour
        // button tint: three strengths for one intent. The card takes `.soft` in iteration 2.
        intent == .caution ? .legacySoft : .soft
    }
}
