import Foundation
import Synchronization
import Testing
@testable import NatterAgent

/// The process lifecycle, against a stand-in subprocess rather than a live
/// `claude` (this Mac has no working CLI auth, and a test must not need one):
/// `ClaudeCLIHarness.init(standIn:arguments:)` runs the same pipe plumbing,
/// line splitting, parsing and termination handling over `/bin/cat` or
/// `/bin/echo`.
///
/// What it pins is the PR 2.2 fix: before it, `shutdown()` terminated the
/// process but the `events` stream was never finished, so every consumer's
/// `for await` outlived the session it was reading (plan §Context, "known
/// latent bugs").
struct HarnessLifecycleTests {
    /// Drains `events` on a detached task and reports what arrived once the
    /// stream finishes, or nil if it never does within `seconds`.
    private func drain(
        _ harness: ClaudeCLIHarness, within seconds: Double
    ) async -> [HarnessEvent]? {
        let collected = Mutex<[HarnessEvent]>([])
        let finished = Mutex(false)
        Task.detached {
            for await event in harness.events {
                collected.withLock { $0.append(event) }
            }
            finished.withLock { $0 = true }
        }
        let deadline = Date().addingTimeInterval(seconds)
        while !finished.withLock({ $0 }), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        guard finished.withLock({ $0 }) else { return nil }
        return collected.withLock { $0 }
    }

    /// The reason string of the one `.died` in `events`, or nil.
    private func diedReason(_ events: [HarnessEvent]) -> String? {
        for event in events {
            if case .died(let reason) = event { return reason }
        }
        return nil
    }

    @Test("shutdown() finishes the event stream, with a .died describing the exit")
    func shutdownFinishesTheStream() async throws {
        // `cat` with no arguments sits on stdin, so the process is alive until
        // we end it — the shape a parked `claude` has.
        let harness = try ClaudeCLIHarness(standIn: URL(fileURLWithPath: "/bin/cat"))
        harness.shutdown()
        let events = try #require(
            await drain(harness, within: 5), "events never finished after shutdown()")
        #expect(events.count == 1)
        #expect(diedReason(events)?.hasPrefix("exit status ") == true)
    }

    @Test("a subprocess that exits on its own finishes the stream too")
    func exitOnItsOwnFinishesTheStream() async throws {
        let harness = try ClaudeCLIHarness(
            standIn: URL(fileURLWithPath: "/bin/echo"), arguments: ["ignored"])
        let events = try #require(
            await drain(harness, within: 5), "events never finished after the process exited")
        #expect(diedReason(events) == "exit status 0")
    }

    /// Order against `.died` is deliberately not asserted: the stdout handler
    /// and the termination handler are different Dispatch queues, which is why
    /// the harness defers finishing the stream. What must hold is that the line
    /// is not LOST, whichever way the race falls.
    @Test("a stream-json line written just before exit still arrives as its event")
    func stdoutLineBecomesAnEvent() async throws {
        let line = #"{"type":"result","is_error":false,"result":"Hello there."}"#
        let harness = try ClaudeCLIHarness(
            standIn: URL(fileURLWithPath: "/bin/echo"), arguments: [line])
        let events = try #require(await drain(harness, within: 5), "events never finished")
        #expect(events.count == 2)          // the parsed line and .died
        let turnDone = events.compactMap { event -> (Bool, String?)? in
            if case .turnDone(let isError, let message) = event { return (isError, message) }
            return nil
        }
        #expect(turnDone.count == 1)
        #expect(turnDone.first?.0 == false)
        #expect(turnDone.first?.1 == "Hello there.")
    }
}
