import Foundation
import Testing
@testable import NatterApp

/// The texts a cache was asked to read, in order.
private final class ParseLog {
    var texts: [String] = []
}

@MainActor
private func makeCache(capacity: Int = 64, costLimit: Int = 4_000_000) -> (cache: ReplyMarkdownCache, log: ParseLog) {
    let log = ParseLog()
    let cache = ReplyMarkdownCache(capacity: capacity, costLimit: costLimit) { text in
        log.texts.append(text)
        return ReplyMarkdown.rendering(for: text)
    }
    return (cache, log)
}

/// A reply is read when its text changes, not on every pass the transcript is
/// drawn (natter#188).
@MainActor
struct ReplyMarkdownCacheTests {
    @Test("a reply is read once, however often the transcript asks for it")
    func readOnce() {
        let (cache, log) = makeCache()
        for _ in 0..<5 { _ = cache.segments(for: "some **reply**") }
        #expect(log.texts == ["some **reply**"])
    }

    @Test("a reply whose text has changed is read again, and the old text is still remembered")
    func readAgainWhenChanged() {
        let (cache, log) = makeCache()
        _ = cache.segments(for: "a")
        _ = cache.segments(for: "a b")
        _ = cache.segments(for: "a")
        #expect(log.texts == ["a", "a b"])
    }

    @Test("what the cache returns is what ReplyMarkdown makes")
    func sameAnswer() {
        let reply = "# Hi\n\n[the issue](https://github.com/hevi-public/natter/issues/188) and\n\n```\ncode\n```"
        #expect(makeCache().cache.segments(for: reply) == ReplyMarkdown.segments(for: reply))
        #expect(ReplyMarkdownCache.shared.segments(for: reply) == ReplyMarkdown.segments(for: reply))
    }

    @Test("when it is full, the entry asked for least recently goes first")
    func leastRecentlyUsedGoesFirst() {
        let (cache, log) = makeCache(capacity: 2)
        _ = cache.segments(for: "a")
        _ = cache.segments(for: "b")
        _ = cache.segments(for: "a")  // a is now the more recent
        _ = cache.segments(for: "c")  // b goes
        #expect(log.texts == ["a", "b", "c"])
        _ = cache.segments(for: "a")
        #expect(log.texts.count == 3, "a was kept")
        _ = cache.segments(for: "b")
        #expect(log.texts.count == 4, "b was dropped")
    }

    @Test("a reply streamed in token by token does not push out a row that is still drawn")
    func streamingKeepsDrawnRows() {
        let (cache, log) = makeCache(capacity: 4)
        var streamed = ""
        for token in 0..<40 {
            streamed += "word\(token) "
            _ = cache.segments(for: "a finished reply")  // asked for on every pass
            _ = cache.segments(for: streamed)
        }
        #expect(log.texts.filter { $0 == "a finished reply" }.count == 1)
    }

    @Test("the cache holds no more text than its budget, but always the newest reply")
    func byteBudget() {
        let (cache, log) = makeCache(capacity: 100, costLimit: 25)
        let ten = String(repeating: "x", count: 10)
        _ = cache.segments(for: ten + "1")
        _ = cache.segments(for: ten + "2")
        _ = cache.segments(for: ten + "3")  // 33 bytes: the oldest goes
        _ = cache.segments(for: ten + "3")
        #expect(log.texts.count == 3)
        _ = cache.segments(for: ten + "1")
        #expect(log.texts.count == 4, "the oldest was dropped to stay in budget")
        let huge = String(repeating: "y", count: 100)
        _ = cache.segments(for: huge)
        _ = cache.segments(for: huge)
        #expect(log.texts.count == 5, "a reply over the budget by itself is still kept")
    }
}

/// The view that draws a reply is skipped when its text has not changed.
@MainActor
struct AssistantReplyViewTests {
    @Test("two views of the same text are equal, so SwiftUI can leave the first alone")
    func equalByText() {
        #expect(AssistantReplyView(text: "a **b**") == AssistantReplyView(text: "a **b**"))
        #expect(AssistantReplyView(text: "a **b**") != AssistantReplyView(text: "a **b"))
    }
}
