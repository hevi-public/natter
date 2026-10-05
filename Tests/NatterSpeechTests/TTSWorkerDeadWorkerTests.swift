import Foundation
import Synchronization
import Testing
@testable import NatterSpeech

/// A request the worker can no longer read must fail, promptly. Before ADR
/// 0020 it killed the whole process with SIGPIPE (Foundation's `Pipe` leaves
/// it armed, measured 2026-09-28), or raised from `write(_:)` after
/// `shutdown()`. Dropping it silently would be worse than either in one
/// order: if the worker died before the call, the termination handler has
/// already drained the queue, nothing resumes the new waiter, and the
/// pipeline's serial synthesis stage waits on it for good. These are exit
/// tests, so a crash fails the named test instead of the run.
struct TTSWorkerDeadWorkerTests {
    /// How `work` ended, or nil if it had not ended within `seconds`. Static,
    /// so an exit test's body, which cannot capture `self`, can call it.
    private static func outcome(
        within seconds: Double, _ work: @escaping @Sendable () async throws -> Void
    ) async -> Result<Void, any Error>? {
        let result = Mutex<Result<Void, any Error>?>(nil)
        Task.detached {
            do {
                try await work()
                result.withLock { $0 = .success(()) }
            } catch {
                result.withLock { $0 = .failure(error) }
            }
        }
        let deadline = Date().addingTimeInterval(seconds)
        while result.withLock({ $0 }) == nil, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return result.withLock { $0 }
    }

    @Test("a request to a worker that has exited fails promptly instead of taking the app down or waiting forever")
    func requestToExitedWorkerFails() async {
        await #expect(processExitsWith: .success) {
            // `true` exits at once without reading its stdin. The pause lets the
            // termination handler drain the empty queue first: the order in
            // which a dropped request would never be answered.
            let worker = try TTSWorker(standIn: URL(fileURLWithPath: "/usr/bin/true"), defaultVoice: "narrator")
            try await Task.sleep(for: .milliseconds(500))
            let result = await Self.outcome(within: 5) {
                _ = try await worker.generate(text: "hello", voice: nil)
            }
            let ended = try #require(result, "generate() never resolved after the worker exited")
            #expect(throws: (any Error).self) { try ended.get() }
        }
    }

    @Test("a request after shutdown() fails instead of taking the app down")
    func requestAfterShutdownFails() async {
        await #expect(processExitsWith: .success) {
            let worker = try TTSWorker(standIn: URL(fileURLWithPath: "/bin/cat"), defaultVoice: "narrator")
            worker.shutdown()
            let result = await Self.outcome(within: 5) {
                _ = try await worker.generate(text: "hello", voice: nil)
            }
            let ended = try #require(result, "generate() never resolved after shutdown()")
            #expect(throws: (any Error).self) { try ended.get() }
        }
    }
}
