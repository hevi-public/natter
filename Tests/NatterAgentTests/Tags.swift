import Testing

extension Tag {
    /// Gate-blocking: a test about the approval path's safety properties.
    /// Weakening, disabling or deleting one is a review question in itself
    /// (verification design §7). Declared per test target — a `@Tag` is not
    /// shared across modules; the twin lives in NatterCharacterizationTests.
    @Tag static var security: Self
}
