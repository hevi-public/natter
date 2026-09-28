import Foundation
import NatterProtocol
import NatterServer
import Testing

/// `SessionServer.showDisplay` (ADR 0018, natter#202 phase B): the one entry
/// point the agent-driven display channel reaches this class through.
struct SessionServerDisplayTests {
    @Test("showDisplay broadcasts .display to a subscriber and returns the panel id")
    func broadcastsAndReturnsPanel() {
        let fixture = ServerFixture()
        let (_, collector) = fixture.subscribeDirect(cursor: nil)

        let panel = fixture.server.showDisplay(.showDiff(path: "a.swift"), now: ServerFixture.t0)

        #expect(panel == .changes)
        let display = collector.collected.compactMap { envelope -> (PanelID, DisplayCommand)? in
            guard case .display(let panel, let command) = envelope.body else { return nil }
            return (panel, command)
        }
        #expect(display.count == 1)
        #expect(display.first?.0 == .changes)
        #expect(display.first?.1 == .showDiff(path: "a.swift"))
    }

    @Test("two showDiff calls both resolve to the same panel — one Changes surface, not two")
    func repeatedCallsResolveToOnePanel() {
        let fixture = ServerFixture()
        let first = fixture.server.showDisplay(.showDiff(path: "a.swift"), now: ServerFixture.t0)
        let second = fixture.server.showDisplay(.showDiff(path: "b.swift"), now: ServerFixture.t0)
        #expect(first == second)
        #expect(first == .changes)
    }
}
