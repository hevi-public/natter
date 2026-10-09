import Darwin
import Foundation
import NatterCanvas
import NatterProtocol
import Testing

/// natter#220: agent script cannot wedge a panel for good through a
/// clipboard read (ADR 0019 items 2(g), 2(j)).
///
/// The issue's 2026-10-03 comment saw `readText()` and
/// `execCommand('paste')` never settle and the heartbeat then miss. That was
/// WebKit's native "Paste" menu waiting for the user. natter#222 turned it
/// off the same day (`DOMPasteAccessRequestsEnabled`, `PrivateWebKit`), and
/// since then both reads are refused at once. So under the shipped panel
/// there is no hang for the heartbeat to notice (measured 2026-10-09, macOS
/// 27.0.1). What this suite holds instead: repeated reads settle, yield no
/// text and never wedge the panel while the heartbeat watches; and the
/// recovery path, forced, brings the same panel back every time, with the
/// read still refused afterwards. The menu is never switched back on here:
/// it pops up on the owner's screen and ends the test process with exit
/// status 0 (Sources/NatterCanvas/README.md, "Open hazards"). Nothing here
/// writes the pasteboard.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct CanvasClipboardHangTests {
    static let rounds = 5

    /// `readText()`'s outcome. It never returns the pasteboard's text, only
    /// whether there was any, since these tests run on the owner's machine.
    static let readText: StaticString = """
        return await navigator.clipboard.readText().then(
          (text) => 'resolved:' + (text.length > 0 ? 'text' : 'empty'),
          (error) => 'denied:' + error.name);
        """

    /// `execCommand('paste')` into a focused text area: its result and
    /// whether anything arrived in the area.
    static let pasteCommand: StaticString = """
        const area = document.createElement('textarea');
        document.body.appendChild(area);
        area.focus();
        const result = document.execCommand('paste');
        const pasted = area.value.length;
        area.remove();
        return result + ',' + pasted;
        """

    static func outcome(_ panel: CanvasPanel, _ body: StaticString) async -> String {
        do {
            switch try await panel.evaluate(body, timeout: .seconds(3)) {
            case .string(let text): return text
            case let other: return "\(other)"
            }
        } catch let error as CanvasEvaluationError where error == .timedOut {
            return "timedOut"
        } catch {
            return "\(error)"
        }
    }

    /// A panel on the self-test template with a fast heartbeat, as `CanvasRunawayTests` uses.
    static func panel() async throws -> CanvasPanel {
        let panel = try await CanvasPanel.make(heartbeat: .init(interval: .milliseconds(300), timeout: .milliseconds(500)))
        try #require(await panel.load(template: .selftest) == .finished)
        return panel
    }

    @Test(
        "five clipboard reads in a row yield no text and never wedge a watched panel, and recovery holds five times",
        .tags(.security))
    func clipboardReadsNeverWedgeAPanel() async throws {
        let panel = try await Self.panel()
        defer { panel.close() }
        let log = EventLog(panel)

        panel.startMonitoring()
        for round in 1...Self.rounds {
            #expect(await Self.outcome(panel, Self.readText) == "denied:NotAllowedError", "round \(round): readText()")
            #expect(await Self.outcome(panel, Self.pasteCommand) == "false,0", "round \(round): execCommand('paste')")
            #expect(await panel.isResponsive(), "round \(round): the page answers after both reads")
        }
        // Long enough for several heartbeats (300 ms apart, 500 ms to answer).
        try? await Task.sleep(for: .seconds(1.5))
        panel.stopMonitoring()
        #expect(log.count { $0 == .heartbeatMissed } == 0, "the heartbeat never missed while the reads ran")
        #expect(!log.events.contains(.recoveryFailed))

        // The monitor is stopped first: a heartbeat landing mid-kill would start a second recovery.
        for round in 1...Self.rounds {
            let before = log.events.count
            let oldPID = try #require(panel.webProcessIdentifier, "round \(round): a WebContent process")
            #expect(await Self.outcome(panel, Self.readText) == "denied:NotAllowedError", "round \(round): read before recovery")
            #expect(await panel.recover(), "round \(round): recover()")
            let events = log.events[before...]
            #expect(events.contains(.processKilled(.resetState)), "round \(round)")
            #expect(events.contains(.processTerminated), "round \(round)")
            #expect(events.contains(.recovered), "round \(round)")
            #expect(panel.webProcessIdentifier != oldPID, "round \(round): a new process")
            #expect(await CanvasTest.until(seconds: 3) { kill(oldPID, 0) != 0 }, "round \(round): the old process is gone")
            #expect(try await panel.evaluate("return n + 1;", arguments: ["n": .number(Double(round))]) == .number(Double(round + 1)),
                    "round \(round): a fresh evaluate")
            #expect(await Self.outcome(panel, Self.readText) == "denied:NotAllowedError", "round \(round): read after recovery")
        }
    }
}
