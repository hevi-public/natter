import Foundation

/// `natter trace stats` — counts per kind, including the `.raw` count that
/// the plan tracks as migration debt (RecordedEvent.swift's `EventKind` doc;
/// CONVENTIONS.md §5).
public enum TraceStats {
    public struct Summary: Equatable, Sendable {
        public var total: Int
        /// Sorted by name so the printed table is stable across runs.
        public var perKind: [(name: String, count: Int)]
        public var rawCount: Int

        public static func == (lhs: Summary, rhs: Summary) -> Bool {
            lhs.total == rhs.total && lhs.rawCount == rhs.rawCount
                && lhs.perKind.map(\.name) == rhs.perKind.map(\.name)
                && lhs.perKind.map(\.count) == rhs.perKind.map(\.count)
        }
    }

    public static func compute(_ events: [RecordedEvent]) -> Summary {
        var counts: [String: Int] = [:]
        for event in events {
            counts[event.kind.name, default: 0] += 1
        }
        let perKind = counts.sorted { $0.key < $1.key }.map { (name: $0.key, count: $0.value) }
        return Summary(total: events.count, perKind: perKind, rawCount: counts["raw"] ?? 0)
    }
}
