import Foundation
import NatterCanvas
import Testing

/// ADR 0019 item 2(h): the page → natter bridge carries typed status only,
/// through a handler that exists only in the `natter` world.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct CanvasBridgeTests {
    @Test("page script cannot see window.webkit at all", .tags(.security))
    func pageWorldHasNoWebKit() async throws {
        let panel = try await CanvasTest.selftestPanel()
        defer { panel.close() }
        let seen = try await panel.evaluate(
            "return [typeof window.webkit, typeof webkit, typeof window.natterStatus].join(',');")
        #expect(seen == .string("undefined,undefined,undefined"))
    }

    @Test("a well-formed ready from the template arrives as a typed status", .tags(.security))
    func readyArrivesTyped() async throws {
        let panel = try await CanvasTest.selftestPanel()
        defer { panel.close() }
        #expect(panel.statuses == [CanvasStatus(kind: .ready)])
        #expect(panel.droppedStatusCount == 0)
    }

    @Test("an unknown type, an over-length detail, a non-JSON or non-string detail never arrive", .tags(.security))
    func malformedStatusIsDropped() async throws {
        let panel = try await CanvasTest.selftestPanel()
        defer { panel.close() }
        _ = try await panel.evaluate("""
            const send = (detail) => document.dispatchEvent(new CustomEvent('natter-canvas-status', {detail}));
            send(JSON.stringify({type: 'approve'}));
            send(JSON.stringify({type: 'ready', message: 'x'.repeat(4096)}));
            send('{not json');
            send({type: 'ready'});
            send(JSON.stringify(['ready']));
            send(JSON.stringify({type: 'rendered'}));
            return true;
            """)
        #expect(await CanvasTest.until { panel.statuses.count == 2 })
        try? await Task.sleep(for: .milliseconds(200))
        #expect(panel.statuses == [CanvasStatus(kind: .ready), CanvasStatus(kind: .rendered)])
    }
}
