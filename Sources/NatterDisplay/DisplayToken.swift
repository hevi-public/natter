import Foundation

/// A random one-time token that authorizes one display-MCP session (ADR 0018
/// decision 2: "the app hands the subcommand a one-time session token …
/// every request carries it"). 128 bits of `SystemRandomNumberGenerator`
/// entropy, hex-encoded so it round-trips through a JSON string and an
/// environment variable without escaping.
public struct DisplayToken: Sendable, Equatable, Hashable {
    public let rawValue: String

    public init() {
        var generator = SystemRandomNumberGenerator()
        var bytes = [UInt8](repeating: 0, count: 16)
        for index in bytes.indices {
            bytes[index] = UInt8.random(in: 0...255, using: &generator)
        }
        self.rawValue = bytes.map { String(format: "%02x", $0) }.joined()
    }

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// Whether `candidate` names this token, in constant time. Plain
    /// `String == String` short-circuits at the first differing byte, which
    /// leaks — to anyone who can time the response — how much of a guess was
    /// right. This XOR-accumulates over every byte of the LONGER of the two
    /// operands, so a wrong length is not distinguishable by timing either.
    public func matches(_ candidate: String) -> Bool {
        let expected = Array(rawValue.utf8)
        let given = Array(candidate.utf8)
        var diff: UInt8 = expected.count == given.count ? 0 : 1
        for index in 0..<max(expected.count, given.count) {
            let a = index < expected.count ? expected[index] : 0
            let b = index < given.count ? given[index] : 0
            diff |= a ^ b
        }
        return diff == 0
    }
}
