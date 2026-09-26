import Testing

extension Tag {
    /// A test of `TraceInvariants` over a captured trace rather than over a
    /// replay — the same checker the plan runs in `natter-trace check` and over
    /// field traces attached to bug reports (verification design §1.8).
    @Tag static var traceInvariants: Self

    /// Gate-blocking: a test about a safety property. Here that is
    /// `TraceInvariants.everyAskResolvedOnce`, the evidence security checklist
    /// question 5 cites: no ask left dangling, none answered twice or without being
    /// asked (natter#182). Weakening, disabling or deleting one is a review question
    /// in itself (CONVENTIONS.md §6). Declared per test target, since a `@Tag` is
    /// not visible across modules.
    @Tag static var security: Self
}
