import Foundation
import Synchronization
import Testing
@testable import NatterSpeech

/// The single-waiter fix (plan §3 Phase 4, PR 4.3): before it, a bare
/// `var waiter` meant a second concurrent `generate` call overwrote the
/// first caller's continuation before its response arrived, leaking it
/// forever — the first call hung, and whichever response line actually
/// arrived resolved the (mismatched) second call instead.
///
/// Fixing that surfaced a second, independent bug in the same PR: two
/// `write()` calls per request (the JSON payload, then a lone newline) are
/// not atomic against each other, so two truly concurrent `generate` calls
/// can interleave their writes and corrupt the line the worker reads —
/// `handle(line:)`'s `try?` JSON parse then silently drops it, and its
/// waiter hangs forever. Invisible before the single-waiter fix (concurrent
/// calls were already broken a different way); `concurrentGenerateCallsBothResolve`
/// caught it directly once the FIFO queue made two calls actually overlap on
/// the wire for the first time. Fixed by writing the payload and its newline
/// in one `write()` (atomic up to `PIPE_BUF`, POSIX).
///
/// Driven against a stand-in subprocess (`/bin/cat`, which echoes each
/// request line straight back) rather than the real Python worker, mirroring
/// `HarnessLifecycleTests`' `ClaudeCLIHarness.init(standIn:)` pattern — this
/// Mac has no MLX/Kokoro model to load, and the fix is about the
/// continuation bookkeeping and the wire protocol, not synthesis.
struct TTSWorkerConcurrencyTests {
    /// Runs `work` on its own task and reports whether it finished within
    /// `seconds` — the pre-fix bug's signature was exactly one of two
    /// overlapping calls never finishing at all, so "did it return" (not
    /// what it returned) is the property under test.
    private func resolves(within seconds: Double, _ work: @escaping @Sendable () async -> Void) async -> Bool {
        let done = Mutex(false)
        Task.detached {
            await work()
            done.withLock { $0 = true }
        }
        let deadline = Date().addingTimeInterval(seconds)
        while !done.withLock({ $0 }), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return done.withLock { $0 }
    }

    @Test("two overlapping generate calls both resolve instead of one leaking its continuation")
    func concurrentGenerateCallsBothResolve() async throws {
        let worker = try TTSWorker(standIn: URL(fileURLWithPath: "/bin/cat"), defaultVoice: "narrator")
        defer { worker.shutdown() }

        // Both started before either can have completed — genuinely
        // overlapping, not sequential — same as the two synthesis stage
        // calls the pipeline can issue back to back.
        async let firstDone = resolves(within: 5) {
            _ = try? await worker.generate(text: "first request", voice: nil)
        }
        async let secondDone = resolves(within: 5) {
            _ = try? await worker.generate(text: "second request", voice: nil)
        }

        // Neither resolves to a real URL — `/bin/cat` echoes the request
        // verbatim, which has neither "path" nor "error", so `handle`
        // reports it as an unknown-error response (`try?` above absorbs
        // that). What the fix guarantees is that BOTH calls come back at
        // all, rather than one hanging forever.
        #expect(await firstDone, "the first generate() call never resolved")
        #expect(await secondDone, "the second generate() call never resolved")
    }

    @Test("many truly concurrent generate calls all resolve, none corrupted by an interleaved write")
    func manyConcurrentGenerateCallsAllResolve() async throws {
        let worker = try TTSWorker(standIn: URL(fileURLWithPath: "/bin/cat"), defaultVoice: "narrator")
        defer { worker.shutdown() }

        // 20 concurrent writers gives the scheduler many chances to
        // interleave two `write()` calls if `generate` ever goes back to
        // issuing one for the payload and one for the newline — the bug
        // `concurrentGenerateCallsBothResolve` above catches with just two,
        // but not reliably every run.
        let resolvedCount = await withTaskGroup(of: Bool.self) { group in
            for index in 0..<20 {
                group.addTask {
                    await self.resolves(within: 5) {
                        _ = try? await worker.generate(text: "request \(index)", voice: nil)
                    }
                }
            }
            var count = 0
            for await didResolve in group where didResolve { count += 1 }
            return count
        }
        #expect(resolvedCount == 20, "\(20 - resolvedCount) of 20 concurrent generate() calls never resolved")
    }

    @Test("a dead worker fails every pending waiter, not just the newest")
    func processDeathFailsEveryPendingWaiter() async throws {
        // `wc -l` (unlike `cat`) writes nothing until it sees EOF on stdin —
        // it has to see every line before it can print a count — so neither
        // `generate` call below can resolve via the normal echo path no
        // matter how the scheduler interleaves them. The only way either
        // resolves is `fail(_:)`, draining the whole queue once shutdown()
        // closes stdin and terminates the process.
        let worker = try TTSWorker(standIn: URL(fileURLWithPath: "/usr/bin/wc"), arguments: ["-l"], defaultVoice: "narrator")

        async let firstDone = resolves(within: 5) {
            _ = try? await worker.generate(text: "first request", voice: nil)
        }
        async let secondDone = resolves(within: 5) {
            _ = try? await worker.generate(text: "second request", voice: nil)
        }
        // Give both `generate` calls a moment to register their waiters
        // before the process dies, so `fail(_:)` has something queued to
        // drain rather than an empty array.
        try await Task.sleep(for: .milliseconds(50))
        worker.shutdown()

        #expect(await firstDone, "the first generate() call never resolved after the worker died")
        #expect(await secondDone, "the second generate() call never resolved after the worker died")
    }
}
