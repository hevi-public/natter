import Testing

extension Tag {
    /// A test of `TraceInvariants` over a captured trace rather than over a
    /// replay — the same checker the plan runs in `natter-trace check` and over
    /// field traces attached to bug reports (verification design §1.8).
    @Tag static var traceInvariants: Self
}
