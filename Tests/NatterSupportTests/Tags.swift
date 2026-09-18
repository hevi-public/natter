import Testing

extension Tag {
    /// Gate-blocking: a test about the approval path's safety properties.
    /// Weakening, disabling or deleting one is a review question in itself
    /// (CONVENTIONS.md §6, verification design §7). Declared per test target —
    /// a `@Tag` is not visible across modules. Here since PR 6.3, when
    /// `ApprovalVoiceAnswer` moved into this module with its `.security` suite.
    @Tag static var security: Self
}
