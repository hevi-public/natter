import Testing

extension Tag {
    /// Gate-blocking: a test about a security property (CONVENTIONS.md §6,
    /// verification design §7). Declared per test target — a `@Tag` is not
    /// visible across modules. Here since natter#205 (2026-10-03), when
    /// `ReadScope`'s read predicate gave this module its first `.security`
    /// suite.
    @Tag static var security: Self
}
