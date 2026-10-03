import Darwin
import Foundation
import NatterCanvas
import Testing

/// ADR 0019 item 2(j): a runaway page is detected by natter's heartbeat and
/// recovered by killing its WebContent process; closing a panel kills its
/// process first. `natter canvas-check` (scripts/verify-canvas.sh) runs the
/// same case as a verify script, with timings.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct CanvasRunawayTests {
    static func alive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 }

    /// Starts `while(true){}` in the page. A hidden page's timers may be
    /// throttled, so callers poll for the hang rather than sleep a fixed time.
    static func spin(_ panel: CanvasPanel) async throws {
        _ = try await panel.evaluate("setTimeout(() => { while (true) {} }, 50); return true;")
    }

    @Test("the heartbeat detects a spinning page, the kill recovers it, and the old process is gone", .tags(.security))
    func heartbeatRecoversRunaway() async throws {
        let panel = try await CanvasPanel.make(heartbeat: .init(interval: .milliseconds(300), timeout: .milliseconds(500)))
        defer { panel.close() }
        #expect(await panel.load(template: .selftest) == .finished)
        let log = EventLog(panel)
        let spinningPID = try #require(panel.webProcessIdentifier)
        try await Self.spin(panel)
        panel.startMonitoring()
        #expect(await CanvasTest.until(seconds: 15) { log.events.contains(.recovered) })
        panel.stopMonitoring()
        #expect(log.events.contains(.heartbeatMissed))
        #expect(log.events.contains(.processKilled(.resetState)))
        #expect(log.events.contains(.processTerminated))
        #expect(await panel.isResponsive())
        #expect(panel.webProcessIdentifier != spinningPID)
        #expect(await CanvasTest.until(seconds: 3) { !Self.alive(spinningPID) })
    }

    @Test("closing a spinning panel kills its process", .tags(.security))
    func closeKillsSpinningProcess() async throws {
        let panel = try await CanvasPanel.make(heartbeat: .init(interval: .seconds(60), timeout: .milliseconds(300)))
        #expect(await panel.load(template: .selftest) == .finished)
        let pid = try #require(panel.webProcessIdentifier)
        try await Self.spin(panel)
        #expect(await CanvasTest.eventually(seconds: 10) { await !panel.isResponsive() })
        panel.close()
        #expect(await CanvasTest.until(seconds: 3) { !Self.alive(pid) })
    }
}
