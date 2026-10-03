import Foundation
import NatterProtocol
import NatterServer
import Testing

/// The replay ring's byte budget for canvas `show` data (ADR 0019 item 8,
/// natter#206 phase B, 2026-10-03): over budget, the oldest retained `show`s
/// are elided in place, so the `Seq`s stay contiguous and a replayed panel
/// says its content is gone instead of vanishing.
struct ReplayBudgetTests {
    /// A `show` whose data encodes to exactly `bytes` bytes.
    private func show(_ seq: UInt64, panel: String, bytes: Int, title: String? = nil) -> ServerEnvelope {
        let filler = bytes - #"{"markdown":""}"#.utf8.count
        let data = JSONValue.object(["markdown": .string(String(repeating: "x", count: filler))])
        return ServerEnvelope(
            seq: Seq(rawValue: seq), at: ServerFixture.t0,
            body: .display(PanelID(rawValue: panel), .show(template: .markdown, data: data, title: title)))
    }

    private func other(_ seq: UInt64) -> ServerEnvelope {
        ServerEnvelope(seq: Seq(rawValue: seq), at: ServerFixture.t0, body: .replyBlockDone(ExchangeID(), blockIndex: 0))
    }

    private func isElided(_ envelope: ServerEnvelope) -> Bool {
        if case .display(_, .showElided) = envelope.body { return true }
        return false
    }

    @Test("the defaults are ADR 0019 item 8's: 4,000 envelopes and 8 MiB of show data")
    func defaults() {
        let ring = ReplayBuffer()
        #expect(ring.capacity == 4_000)
        #expect(ring.displayDataBudget == 8 * 1024 * 1024)
    }

    @Test("over budget, the oldest shows are elided first, in place, and the newest keep their data")
    func oldestElidedFirst() {
        var ring = ReplayBuffer(capacity: 100, displayDataBudget: 1_000)
        ring.append(show(1, panel: "a", bytes: 400))
        ring.append(other(2))
        ring.append(show(3, panel: "b", bytes: 400))
        #expect(ring.retainedDisplayDataBytes == 800)
        #expect(!ring.entries.contains(where: isElided))

        ring.append(show(4, panel: "c", bytes: 400))   // 1,200 > 1,000: elide panel a only
        #expect(ring.entries.map(isElided) == [true, false, false, false])
        #expect(ring.retainedDisplayDataBytes == 800)

        ring.append(show(5, panel: "d", bytes: 400))   // elide panel b
        #expect(ring.entries.map(isElided) == [true, false, true, false, false])
        #expect(ring.retainedDisplayDataBytes == 800)
    }

    @Test("an elided show keeps its Seq, panel, template and title, so a replay has no hole")
    func elisionKeepsSeqContinuity() throws {
        var ring = ReplayBuffer(capacity: 100, displayDataBudget: 500)
        ring.append(show(1, panel: "notes", bytes: 400, title: "Notes"))
        ring.append(show(2, panel: "plan", bytes: 400))
        let replay = try #require(ring.events(after: Seq(rawValue: 0)))
        #expect(replay.map { $0.seq?.rawValue } == [1, 2])
        #expect(replay.first?.body == .display(PanelID(rawValue: "notes"), .showElided(template: .markdown, title: "Notes")))
        #expect(replay.first?.at == ServerFixture.t0)
    }

    @Test("an elided show crosses the wire and decodes as the marker")
    func elidedMarkerDecodes() throws {
        var ring = ReplayBuffer(capacity: 100, displayDataBudget: 500)
        ring.append(show(1, panel: "notes", bytes: 400, title: "Notes"))
        ring.append(show(2, panel: "plan", bytes: 400))
        let elided = try #require(ring.entries.first)
        let decoded = try WireCodec.json.decodeServer(WireCodec.json.encode(elided))
        #expect(decoded == elided)
        #expect(decoded.body == .display(PanelID(rawValue: "notes"), .showElided(template: .markdown, title: "Notes")))
    }

    @Test("data that falls out of the ring by count no longer counts against the budget")
    func countEvictionReleasesBytes() {
        var ring = ReplayBuffer(capacity: 2, displayDataBudget: 1_000)
        ring.append(show(1, panel: "a", bytes: 400))
        ring.append(show(2, panel: "b", bytes: 400))
        ring.append(other(3))   // panel a falls out by count
        #expect(ring.retainedDisplayDataBytes == 400)
        ring.append(show(4, panel: "c", bytes: 400))   // b falls out; c alone
        #expect(ring.retainedDisplayDataBytes == 400)
        #expect(!ring.entries.contains(where: isElided), "nothing had to be elided")
    }

    @Test("at the default budget, thirty-five 240 KiB shows keep the newest 34 whole")
    func defaultBudgetWithLargestShows() {
        var ring = ReplayBuffer()
        for seq in UInt64(1)...35 { ring.append(show(seq, panel: "p\(seq)", bytes: DisplayLimits.maxShowDataBytes)) }
        #expect(ring.retainedDisplayDataBytes <= ring.displayDataBudget)
        #expect(ring.entries.map(isElided) == [true] + Array(repeating: false, count: 34))
    }
}
