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

    @Test("shutdown() finishes the event stream, after a .died describing the exit")
    func shutdownFinishesTheStream() async throws {
        // `cat` with no arguments sits on stdin, so the process is alive until
        // we end it — the shape a parked `claude` has.
        let harness = try ClaudeCLIHarness(standIn: URL(fileURLWithPath: "/bin/cat"))
        harness.shutdown()
        let events = try #require(
            await drain(harness, within: 5), "events never finished after shutdown()")
        guard case .died(let reason)? = events.last else {
            Issue.record("expected a trailing .died, got \(events)")
            return
        }
        #expect(reason.hasPrefix("exit status "))
    }

    @Test("a subprocess that exits on its own finishes the stream too")
    func exitOnItsOwnFinishesTheStream() async throws {
        let harness = try ClaudeCLIHarness(
            standIn: URL(fileURLWithPath: "/bin/echo"), arguments: ["ignored"])
        let events = try #require(
            await drain(harness, within: 5), "events never finished after the process exited")
        guard case .died? = events.last else {
            Issue.record("expected a trailing .died, got \(events)")
            return
        }
    }

    @Test("a stream-json line on stdout arrives as its event before the stream ends")
    func stdoutLineBecomesAnEvent() async throws {
        let line = #"{"type":"result","is_error":false,"result":"Hello there."}"#
        let harness = try ClaudeCLIHarness(
            standIn: URL(fileURLWithPath: "/bin/echo"), arguments: [line])
        let events = try #require(await drain(harness, within: 5), "events never finished")
        guard case .turnDone(let isError, let message)? = events.first else {
            Issue.record("expected .turnDone first, got \(events)")
            return
        }
        #expect(!isError)
        #expect(message == "Hello there.")
        #expect(events.count == 2)          // the event, then .died
    }
}
