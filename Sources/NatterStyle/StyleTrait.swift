// StyleTrait: the modifiers a call site combines on a role, CSS-class style (ADR 0022).

/// One modifier of a role. A call site lists any number of them in any order:
///
///     Button("Deny", action: deny).natterStyle(.action, .destructive, .glass)
///
/// Intent and emphasis are different axes, so they never conflict with each other. Two
/// values on the SAME axis do conflict, and the higher `rank` wins no matter where it
/// stands in the list (`StyleSpec`, rule 2). The result depends on the set of traits and
/// never on their order; `StyleOrderTests` permutes them to prove it.
public enum StyleTrait: Hashable, Sendable {
    case intent(Intent)
    case emphasis(Emphasis)
}

extension StyleTrait {
    // Intents.
    public static let neutral = StyleTrait.intent(.neutral)
    public static let primary = StyleTrait.intent(.primary)
    public static let caution = StyleTrait.intent(.caution)
    public static let destructive = StyleTrait.intent(.destructive)
    public static let positive = StyleTrait.intent(.positive)
    public static let info = StyleTrait.intent(.info)
    public static let thinking = StyleTrait.intent(.thinking)

    // Emphases.
    public static let plain = StyleTrait.emphasis(.plain)
    public static let glass = StyleTrait.emphasis(.glass)
    public static let prominent = StyleTrait.emphasis(.prominent)
}
