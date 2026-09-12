/// Client side. Pure textual `struct UtteranceAssembler`: finals/volatile,
/// `appendFinalDeduped` + filler stripping, the backchannel set, the own-
/// announcement echo window, the 4-char/12-char gates, continuation bookkeeping
/// (`lastSentFinals`), gated close-flush, `takeUtterance`; preserves the
/// interception order approval → backchannel → barge-in.
///
/// Empty on purpose: the target exists so the dependency graph is enforced
/// before any code moves in (plan Phase 0.2).
public enum NatterUtteranceModule {
    public static let version = 1
}
