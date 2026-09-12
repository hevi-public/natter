import Foundation

/// Error type shared by the core pipeline and the CLI.
public struct CLIError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Thread-safe interruption counter shared between the event loop and workers.
public final class Epoch: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    public init() {}
    public func current() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
    public func bump() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}

/// Thread-safe boolean shared between the event loop and the mic tap: the
/// push-to-talk gate. The tap callback (audio thread) reads it per buffer;
/// the MainActor event loop flips it on press/release.
public final class GateFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var open: Bool
    public init(open: Bool) { self.open = open }
    public func isOpen() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return open
    }
    public func set(_ value: Bool) {
        lock.lock()
        defer { lock.unlock() }
        open = value
    }
}

/// Thread-safe box for a value shared between the engine actor and its
/// nonisolated control surface — the Event-stream continuation lives here so
/// sendNow()/micPress()/… can stay synchronous and callable from anywhere.
/// Same pattern as Epoch/GateFlag. (G1)
public final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    public init(_ value: Value) { self.value = value }
    public func get() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
    public func set(_ newValue: Value) {
        lock.lock()
        defer { lock.unlock() }
        value = newValue
    }

    /// Read-modify-write under the same lock. `get()` then `set()` is not the
    /// same thing: the engine's drain seam (PR 3.1) hands out ids and takes
    /// continuations back out of a dictionary, and a lost update there is a
    /// test that hangs instead of failing.
    public func mutate<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}
