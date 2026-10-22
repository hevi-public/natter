// The section-header role: the label that titles a group of settings, the settings sheet's section
// headers (ADR 0022, added 2026-10-11 with iteration 2b). Its defaults and how hard its tint is mixed.

extension RoleBase {
    /// No material, no padding, no tint, hugging its content. The TITLE is left to the system: a
    /// grouped form draws its headers bold in primary text, and a header that painted its whole
    /// label secondary came out grey and hard to read (scratch render, 2026-10-11). What the role
    /// styles is the symbol beside it: hierarchical and secondary, so it reads as a light mark
    /// and not a second heading. Neutral until a trait names an intent, and even then plain, so
    /// it never has anything to tint.
    ///
    /// The symbols share a slot, so the titles line up. The eight headers' glyphs run from about 10
    /// to 17.5 pt wide at the header's size (measured by pixel scan in a scratch render,
    /// 2026-10-11), and without a slot the titles started up to 6.5 pt apart. 18 is the widest
    /// with a hair to spare: the folder with a gear.
    static let sectionHeader = RoleBase(
        intent: .neutral, emphasis: .plain, shape: .system, padding: .zero,
        fillsWidth: false, foreground: .inherited, icon: nil,
        iconForeground: .secondary, symbolRendering: .hierarchical, symbolSlot: 18)
}

extension TintScale {
    /// A header has no material by default, so nothing asks for this. Should a call site give it
    /// glass anyway it is a calm surface, `soft`, like a card.
    static func sectionHeader(intent: Intent) -> TintStrength? { .soft }
}
