import Testing

/// `.security` marks a test encoding a security property (CONVENTIONS.md
/// §6): here, the display socket's token check. Same declaration shape as
/// every other test target's `Tags.swift`.
extension Tag {
    @Tag static var security: Self
}
