import Testing

extension Tag {
    /// Gate-blocking: a test that encodes a security property. Weakening,
    /// disabling or deleting one is a review question in itself
    /// (CONVENTIONS.md §6). Declared per test target; a `@Tag` is not visible
    /// across modules. Here since natter#233, whose archive must not write
    /// back what a conversation may no longer read.
    @Tag static var security: Self
}
