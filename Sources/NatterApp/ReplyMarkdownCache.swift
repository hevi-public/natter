import Foundation

/// What `ReplyMarkdown` made of a reply, kept by the reply's text, so a reply is
/// read when its text changes and not on every pass the transcript is drawn
/// (natter#188). A row's view can be made again (a lazy stack makes rows as they
/// come into view), so the answer is kept outside the view.
///
/// A reply being streamed asks for a new text on every delta and never for the
/// old one again, so those entries are dead on arrival: the cache is bounded in
/// entries and in the bytes of text it holds, and drops the least recently
/// asked for first. Rows on screen are asked for on every pass and stay.
///
/// An entry is kept by the text and by whether the reply is complete: a finished
/// reply that ends in a begun tag (`<`, `<sa`) shows it, a growing one holds it back
/// (`ReplySay`, natter#269). So a reply is read once more when it completes, the one
/// pass its text does not change.
@MainActor
final class ReplyMarkdownCache {
    static let shared = ReplyMarkdownCache()

    private final class Entry {
        let rendering: ReplyRendering
        let cost: Int
        var lastUsed: Int

        init(rendering: ReplyRendering, cost: Int, lastUsed: Int) {
            self.rendering = rendering
            self.cost = cost
            self.lastUsed = lastUsed
        }
    }

    private struct Key: Hashable {
        let text: String
        let isComplete: Bool
    }

    private var entries: [Key: Entry] = [:]
    private var clock = 0
    private var cost = 0
    private let capacity: Int
    private let costLimit: Int
    private let parse: (String, Bool) -> ReplyRendering

    /// - Parameters:
    ///   - capacity: most entries kept.
    ///   - costLimit: most UTF-8 bytes of reply text kept, over all entries.
    ///   - parse: what is cached, given the text and whether the reply is
    ///     complete; tests count its calls.
    init(
        capacity: Int = 64,
        costLimit: Int = 4_000_000,
        parse: @escaping (String, Bool) -> ReplyRendering = ReplyMarkdown.rendering(for:isComplete:)
    ) {
        self.capacity = capacity
        self.costLimit = costLimit
        self.parse = parse
    }

    /// A cache whose `parse` is not told whether a reply is complete, for the
    /// tests that count reads by text (natter#188).
    convenience init(capacity: Int = 64, costLimit: Int = 4_000_000, parse: @escaping (String) -> ReplyRendering) {
        self.init(capacity: capacity, costLimit: costLimit) { text, _ in parse(text) }
    }

    func segments(for text: String, isComplete: Bool = false) -> [ReplySegment] {
        rendering(for: text, isComplete: isComplete).segments
    }

    /// The segments with the map the read-along highlight lights them by
    /// (natter#135). Kept with them, so moving the highlight reads nothing again.
    func rendering(for text: String, isComplete: Bool = false) -> ReplyRendering {
        clock += 1
        let key = Key(text: text, isComplete: isComplete)
        if let entry = entries[key] {
            entry.lastUsed = clock
            return entry.rendering
        }
        let entry = Entry(rendering: parse(text, isComplete), cost: text.utf8.count, lastUsed: clock)
        entries[key] = entry
        cost += entry.cost
        evictOldest()
        return entry.rendering
    }

    /// Never the entry just made: it has the latest `lastUsed`, so with two or
    /// more entries it is never the oldest.
    private func evictOldest() {
        while entries.count > 1, entries.count > capacity || cost > costLimit {
            guard let oldest = entries.min(by: { $0.value.lastUsed < $1.value.lastUsed }) else { return }
            entries[oldest.key] = nil
            cost -= oldest.value.cost
        }
    }
}
