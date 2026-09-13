import Testing

extension Tag {
    /// Gate-blocking: a test about a safety property. Here that is the audio
    /// lease and the rule that a spoken decision comes only from its holder
    /// (ADR 0010 §3). Weakening, disabling or deleting one is a review question
    /// in itself (CONVENTIONS.md §6). Declared per test target — a `@Tag` is not
    /// visible across modules.
    @Tag static var security: Self
}
