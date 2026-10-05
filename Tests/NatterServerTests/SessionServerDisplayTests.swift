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

    // MARK: show_file and present's panel steps (natter#205)

    @Test("a showFile draws into the requested or a minted canvas panel; a step goes to the panel it names")
    func showFileAndStepPanels() {
        let fixture = ServerFixture()
        let (_, collector) = fixture.subscribeDirect(cursor: nil)
        let src = PanelID(rawValue: "src")
        let named = fixture.server.showDisplay(.showFile(path: "a.swift"), on: src, now: ServerFixture.t0)
        let minted = fixture.server.showDisplay(.showFile(path: "b.swift"), now: ServerFixture.t0)
        let step = fixture.server.showDisplay(
            .step(panel: src, focus: .object(["lines": .string("2")])), on: PanelID(rawValue: "other"), now: ServerFixture.t0)

        #expect(named == src)
        #expect(minted.isCanvasPanel && minted != src)
        #expect(step == src, "a step's panel is its own, whatever else is passed")
        let panels = collector.collected.compactMap { envelope -> PanelID? in
            guard case .display(let panel, _) = envelope.body else { return nil }
            return panel
        }
        #expect(panels == [src, minted, src])
    }

    // MARK: canvas show (natter#206 phase B)

    @Test("a show draws into the panel the socket resolved, and showDiff ignores one")
    func showUsesTheRequestedPanel() {
        let fixture = ServerFixture()
        let (_, collector) = fixture.subscribeDirect(cursor: nil)
        let command = DisplayCommand.show(template: .markdown, data: .object(["markdown": .string("x")]))

        let notes = fixture.server.showDisplay(command, on: PanelID(rawValue: "notes"), now: ServerFixture.t0)
        let diff = fixture.server.showDisplay(.showDiff(path: nil), on: PanelID(rawValue: "notes"), now: ServerFixture.t0)

        #expect(notes == PanelID(rawValue: "notes"))
        #expect(diff == .changes)
        let panels = collector.collected.compactMap { envelope -> PanelID? in
            guard case .display(let panel, _) = envelope.body else { return nil }
            return panel
        }
        #expect(panels == [PanelID(rawValue: "notes"), .changes])
    }

    @Test("a show with no panel gets a fresh canvas panel each time")
    func showWithoutPanelIsMinted() {
        let fixture = ServerFixture()
        let command = DisplayCommand.show(template: .markdown, data: .object(["markdown": .string("x")]))
        let first = fixture.server.showDisplay(command, now: ServerFixture.t0)
        let second = fixture.server.showDisplay(command, now: ServerFixture.t0)
        #expect(first.isCanvasPanel && second.isCanvasPanel)
        #expect(first != second)
    }
}
