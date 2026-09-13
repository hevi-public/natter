import Testing

extension Tag {
    /// Gate-blocking: a test about the approval path's safety properties.
    /// Weakening, disabling or deleting one is a review question in itself
    /// (verification design §7).
    @Tag static var security: Self
}
