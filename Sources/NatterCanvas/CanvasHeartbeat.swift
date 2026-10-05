import Foundation

/// How often a panel is asked whether it still answers, and how long it has
/// to answer (ADR 0019 item 2(j)). Injectable so a test or `natter
/// canvas-check` need not wait production seconds.
///
/// A runaway page (`while(true){}`) never answers `callAsyncJavaScript`, and
/// WebKit's own unresponsiveness callback is private and fires only once the
/// UI process waits on the page (spike check 5, 2026-09-29), hence a
/// heartbeat of natter's own.
public struct CanvasHeartbeatPolicy: Sendable, Equatable {
    public let interval: Duration
    public let timeout: Duration

    public init(interval: Duration, timeout: Duration) {
        self.interval = interval
        self.timeout = timeout
    }

    /// Not tuned against a real panel yet (2026-10-03): a guess that a
    /// healthy page answers `return 1` within 2 s, checked every 5 s.
    public static let standard = CanvasHeartbeatPolicy(interval: .seconds(5), timeout: .seconds(2))
}

/// How a load ended.
public enum CanvasLoadResult: Sendable, Equatable {
    case finished, failed, timedOut, refused
}

/// Why `CanvasPanel.evaluate` produced no value.
public enum CanvasEvaluationError: Error, Sendable, Equatable {
    case timedOut
    case javaScript(String)
    case notJSON
}
