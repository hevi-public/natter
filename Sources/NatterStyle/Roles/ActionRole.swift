// The action role: a `Button` (ADR 0022). Everything a role contributes to a style lives in its
// own file: its defaults (`RoleBase`) and how hard its tint is mixed (`TintScale`). Adding a role
// is a file like this one, a case in `Role`, and a line in each of the two switches in
// `StyleSpec.swift`.

extension RoleBase {
    /// A control: neutral glass, the button style draws the shape, and there is nothing of its
    /// own to draw around it.
    static let action = RoleBase(
        intent: .neutral, emphasis: .glass, shape: .system, padding: .zero,
        fillsWidth: false, foreground: .inherited, icon: nil)
}

extension TintScale {
    /// `nil` for every intent: a control's tint has no strength, its button style decides how
    /// its `.tint` is mixed in.
    static func action(intent: Intent) -> TintStrength? { nil }
}
