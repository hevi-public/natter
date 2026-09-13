import Foundation

/// What `natter trace validate` checks (verification design §2.5): "schema,
/// `t` monotonic, header present". Schema validity is already enforced by
/// the time `[RecordedEvent]` exists — decoding is what raises the "wrong
/// shape" failure (`TraceFile.LineError`) — so this covers the two
/// structural properties decoding alone cannot: ordering and the header.
public enum TraceValidation {
    public struct Violation: CustomStringConvertible, Equatable, Sendable {
        public let description: String
    }

    /// The "header" rule: a session trace's first event is the engine's own
    /// `.engineStart` (the only lifecycle-start kind today — `RecordedEvent`
    /// doc), so a file that does not open with one is not a session trace —
    /// a `query`/`convert-legacy` slice, or a corrupt capture.
    public static func validate(_ events: [RecordedEvent]) -> [Violation] {
        var problems: [Violation] = []
        guard let first = events.first else {
            return [Violation(description: "empty trace: no events")]
        }
        if case .engineStart = first.kind {
            // header present
        } else {
            problems.append(Violation(
                description: "first event is \(first.kind.name), not engine.start — no header"))
        }
        var previous = -Double.infinity
        for (index, event) in events.enumerated() {
            if event.t < previous {
                problems.append(Violation(
                    description: "t not monotonic at line \(index + 1): \(event.t) < \(previous)"))
            }
            previous = event.t
        }
        return problems
    }
}
