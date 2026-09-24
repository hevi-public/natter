/// App layer. The app's own state machine, with no UI framework in it:
/// `AppModel` (the conversation list and the one live `VoiceSession` for the
/// selected conversation), the conversation store's app-side mapping
/// (`ChatStore.swift`), the per-device preferences (`AppPreferences`,
/// `PreferencesStore`) and the model catalog.
///
/// It was part of the `NatterApp` executable until ADR 0016 moved it here, so
/// that a second frontend's host (`NatterHost`, ADR 0015) can drive the same
/// model the SwiftUI app does instead of growing a second copy of it. The two
/// pieces of AppKit/MediaPlayer machinery `AppModel` drives, the event-loop
/// waker and the AirPods stem, stay in the app and are handed in through
/// `AppModelHooks.swift`.
///
/// Like `NatterComposition`, only executables and their test targets may
/// depend on this module (ADR 0016).
public enum NatterAppModelModule {
    public static let version = 1
}
