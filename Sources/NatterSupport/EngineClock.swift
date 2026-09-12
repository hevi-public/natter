import Foundation

/// The engine's notion of "now". Named `EngineClock` rather than `Clock` to
/// stay clear of `Swift.Clock`. Synchronous on purpose: `ChatEngine.handle`
/// and `stopInternal` contain zero awaits, and a clock read must not change
/// that. Every time-dependent decision reads this, never `Date()`, so a test
/// can drive a 45 s escalation in no wall time and assert stamps exactly.
public protocol EngineClock: Sendable {
    var now: Date { get }
}

/// The wall clock — what production uses.
public struct SystemClock: EngineClock {
    public init() {}
    public var now: Date { Date() }
}

/// A clock a test turns by hand. `now` only moves when `advance(by:)` or
/// `set(_:)` is called, so a 45 s escalation costs no wall clock and a
/// timing assertion is exact to the tick.
///
/// Lock-guarded rather than an actor so it can be read synchronously from
/// whatever context the code under test reads its clock in. (Moved from
/// NatterTestSupport in PR 0.4 so the engine's `clock:` parameter and the
/// test double share one protocol.)
public final class ManualClock: EngineClock, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    /// Starts at the reference date unless told otherwise: a fixed,
    /// recognisable origin makes logged timestamps comparable across runs.
    public init(now: Date = Date(timeIntervalSinceReferenceDate: 0)) {
        current = now
    }

    public var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    /// Moves the clock forward. Negative values are allowed but rarely
    /// what a test means; they are not trapped so a test can say so.
    public func advance(by seconds: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        current = current.addingTimeInterval(seconds)
    }

    public func set(_ date: Date) {
        lock.lock()
        defer { lock.unlock() }
        current = date
    }
}
