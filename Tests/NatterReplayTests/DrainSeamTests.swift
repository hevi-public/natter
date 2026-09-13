import Foundation
import NatterTestSupport
import Testing
import NatterApprovals
@testable import NatterComposition

/// `VoiceSession.drain()` — the one seam PR 3.1 added to the engine. Pinned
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
        // `startPipeline` prewarms the approval narrator on a
        // `Task.detached` (ChatEngine.swift, "Warm the approval narrator
        // alongside the rest of startup") that `drain()` does NOT order:
        // prewarm calls the narrator's `log` closure directly, which itself
        // is `{ line in Task { await self?.log(line) } }` — a second,
        // separate unstructured Task that reaches the engine's actor without
        // ever passing through the event stream `drain()`'s sentinel walks.
        // With the narrator disabled for every replay (`SPEECHCHAT_NO_NARRATOR`,
        // set once in `TraceReplayer.narratorDisabled`), that chain always
        // writes exactly one line — `narrateDisabledLine` below — but WHEN it
        // lands relative to this test's `drain()` calls is a genuine race,
        // which is what made this test ~50% flaky (root-caused for PR 4.0).
        // A production fix would route the narrator's startup log through
        // the event stream (e.g. `.appNote`, already used for exactly this
        // shape of problem elsewhere) so `drain()` covers it; that is a
        // behavioural change to a detached-task boundary and out of scope
        // for a flaky-test fix, so left as a follow-up. Waiting for the one
        // line prewarm is guaranteed to emit, before taking the baseline,
        // makes the test itself deterministic without touching production.
        try await waitForLine(replayer, Self.narrateDisabledLine)
        let before = replayer.sink.events.count
        for _ in 0..<5 { await replayer.engine.drain() }
        #expect(replayer.sink.events.count == before)
        _ = await replayer.engine.stop()
    }

    /// What `ApprovalNarrator.available()` logs when
    /// `SPEECHCHAT_NO_NARRATOR` disables it (`noteUnavailable`,
    /// ApprovalNarrator.swift) — emitted once per engine, from `prewarm()`.
    private static let narrateDisabledLine = "narrate unavailable: off (SPEECHCHAT_NO_NARRATOR)"

    /// Spins (yield first, then 1ms sleeps) until `line` appears in the
    /// recorder, or fails loudly naming what never arrived — same idiom as
    /// `TraceReplayer.waitUntil`, duplicated here because that one is
    /// private and this wait is about a detached startup task, not an input
    /// the replayer itself delivered.
    private func waitForLine(_ replayer: TraceReplayer, _ line: String, timeout: TimeInterval = 10) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        var spins = 0
        while !replayer.recordedLines.contains(line) {
            if Date() > deadline {
                throw TraceReplayer.Failure(description: """
                    timed out after \(timeout)s waiting for "\(line)"; the recorder holds:
                    \(replayer.recordedLines.joined(separator: "\n"))
                    """)
            }
            if spins < 200 {
                await Task.yield()
            } else {
                try await Task.sleep(for: .milliseconds(1))
            }
            spins += 1
        }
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
