import Testing

/// `.security` marks a test encoding a security property (CONVENTIONS.md
/// §6): here, ADR 0019 item 2's containment of the display canvas. Same
/// declaration shape as every other test target's `Tags.swift`.
extension Tag {
    @Tag static var security: Self
}
