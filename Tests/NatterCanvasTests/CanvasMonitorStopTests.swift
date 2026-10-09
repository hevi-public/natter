import Foundation
import NatterCanvas
import Testing

/// Stopping the monitor while a heartbeat is unanswered ends that heartbeat
/// (`OneShot` ends on cancellation since 2026-10-09). The loop must read
/// that as a stop, not as a miss that kills and reloads the page.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct CanvasMonitorStopTests {
    @Test("stopping the monitor mid-heartbeat is not a miss and starts no recovery")
    func stopMidHeartbeat() async throws {
        let panel = try await CanvasPanel.make(heartbeat: .init(interval: .milliseconds(100), timeout: .seconds(20)))
        defer { panel.close() }
        #expect(await panel.load(template: .selftest) == .finished)
        let log = EventLog(panel)
        try await CanvasRunawayTests.spin(panel)
        panel.startMonitoring()
        // The first heartbeat goes out after 100 ms and a spinning page never
        // answers it, so after a second one is pending well inside its 20 s.
        try await Task.sleep(for: .seconds(1))
        panel.stopMonitoring()
        try await Task.sleep(for: .milliseconds(500))
        #expect(!log.events.contains(.heartbeatMissed))
        #expect(log.count { if case .processKilled = $0 { true } else { false } } == 0)
    }
}
