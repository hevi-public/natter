import Testing

extension Tag {
    /// Capability tag (CONVENTIONS.md §6): this test needs a real microphone
    /// and a real output device, so it cannot run headless. Every test carrying
    /// it also carries an `enabled(if:)` condition, so a machine without audio
    /// SKIPS it with a reason instead of failing.
    @Tag static var needsAudio: Self
}
