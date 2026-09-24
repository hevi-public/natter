/// The AirPods stem / media-key route for gated mic modes (`StemControl` in the
/// SwiftUI app, over MediaPlayer). `AppModel` activates it while an engine runs
/// with a non-open mic mode and deactivates it at every teardown.
@MainActor
public protocol StemControlling: AnyObject {
    func activate(onToggle: @escaping @MainActor () -> Void)
    func deactivate()
}

/// Keeps a suppressed main event loop turning while a conversation runs
/// (`EventLoopWaker` in the SwiftUI app, over AppKit): the carrier of the
/// freeze family's rescue path. A process with no AppKit event loop, such as
/// `NatterHost`, has nothing to wake and passes none.
@MainActor
public protocol EventLoopWaking: AnyObject {
    var onStats: (@Sendable (String) -> Void)? { get set }
    func start()
    func stop()
    func noteReceived()
}

/// What `AppModel` gets when it is handed no stem control.
@MainActor
final class NoStemControl: StemControlling {
    func activate(onToggle: @escaping @MainActor () -> Void) {}
    func deactivate() {}
}

/// What `AppModel` gets when it is handed no waker.
@MainActor
final class NoEventLoopWaker: EventLoopWaking {
    var onStats: (@Sendable (String) -> Void)?
    func start() {}
    func stop() {}
    func noteReceived() {}
}
