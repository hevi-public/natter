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

    private var entries: [String: Entry] = [:]
    private var clock = 0
    private var cost = 0
    private let capacity: Int
    private let costLimit: Int
    private let parse: (String) -> ReplyRendering

    /// - Parameters:
    ///   - capacity: most entries kept.
    ///   - costLimit: most UTF-8 bytes of reply text kept, over all entries.
    ///   - parse: what is cached; tests count its calls.
    init(
        capacity: Int = 64,
        costLimit: Int = 4_000_000,
        parse: @escaping (String) -> ReplyRendering = ReplyMarkdown.rendering(for:)
    ) {
        self.capacity = capacity
        self.costLimit = costLimit
        self.parse = parse
    }

    func segments(for text: String) -> [ReplySegment] {
        rendering(for: text).segments
    }

    /// The segments with the map the read-along highlight lights them by
    /// (natter#135). Kept with them, so moving the highlight reads nothing again.
    func rendering(for text: String) -> ReplyRendering {
        clock += 1
        if let entry = entries[text] {
            entry.lastUsed = clock
            return entry.rendering
        }
        let entry = Entry(rendering: parse(text), cost: text.utf8.count, lastUsed: clock)
        entries[text] = entry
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
