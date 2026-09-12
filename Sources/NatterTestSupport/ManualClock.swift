import Foundation

/// A clock a test turns by hand. `now` only moves when `advance(by:)` or
/// `set(_:)` is called, so a 45 s escalation costs no wall clock and a
/// timing assertion is exact to the tick.
///
/// Lock-guarded rather than an actor so it can be read synchronously from
/// whatever context the code under test reads its clock in.
public final class ManualClock: @unchecked Sendable {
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
