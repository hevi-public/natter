import Foundation
import NatterTestSupport
import Testing
@testable import SpeechChatCore

/// `ChatEngine.drain()` — the one seam PR 3.1 added to the engine. Pinned
/// directly, because every golden in this target rests on it: if it returned
/// early, a scenario would still "pass" while pinning a trace with whatever
/// ordering the scheduler happened to produce.
struct DrainSeamTests {
    @Test("drain returns only once an event queued before it has been handled")
    func drainWaitsForTheQueuedEvent() async throws {
        let replayer = TraceReplayer()
        await replayer.engine.start()
        await replayer.engine.drain()
        // No sleep, no polling: the send is yielded from a nonisolated control
        // func and the drain sentinel behind it, so one await is enough for the
        // trace to hold the whole send.
        replayer.engine.sendText("drain me")
        await replayer.engine.drain()
        #expect(replayer.recordedLines.contains("SEND drain me"))
        #expect(replayer.harness.sent == ["drain me"])
        _ = await replayer.engine.stop()
    }

    @Test("draining writes nothing to the trace")
    func drainIsInvisible() async throws {
        let replayer = TraceReplayer()
        await replayer.engine.start()
        await replayer.engine.drain()
        let before = replayer.sink.events.count
        for _ in 0..<5 { await replayer.engine.drain() }
        #expect(replayer.sink.events.count == before)
        _ = await replayer.engine.stop()
    }

    @Test("draining an engine that is not running returns instead of hanging")
    func drainBeforeStartAndAfterStop() async throws {
        let replayer = TraceReplayer()
        await replayer.engine.drain()          // never started
        await replayer.engine.start()
        _ = await replayer.engine.stop()
        await replayer.engine.drain()          // stopped
    }
}
