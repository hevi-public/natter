import Foundation
import NatterSupport
import Synchronization
import Testing

struct ManualTickSourceTests {
    @Test("fire(at:) delivers the given instant to the callback")
    func fireDelivers() {
        let source = ManualTickSource()
        let received = Mutex<[Date]>([])
        let handle = source.start(interval: 0.25) { at in received.withLock { $0.append(at) } }
        let clock = ManualClock()
        clock.advance(by: 0.25)
        source.fire(at: clock.now)
        clock.advance(by: 0.25)
        source.fire(at: clock.now)
        #expect(received.withLock { $0 } == [
            Date(timeIntervalSinceReferenceDate: 0.25),
            Date(timeIntervalSinceReferenceDate: 0.5),
        ])
        handle.cancel()
        source.fire(at: clock.now)
        #expect(received.withLock { $0.count } == 2)
        #expect(source.listenerCount == 0)
    }

    @Test("cancelling one listener leaves another running")
    func cancelIsPerListener() {
        let source = ManualTickSource()
        let a = Mutex(0)
        let b = Mutex(0)
        let ha = source.start(interval: 1) { _ in a.withLock { $0 += 1 } }
        _ = source.start(interval: 1) { _ in b.withLock { $0 += 1 } }
        source.fire(at: Date())
        ha.cancel()
        source.fire(at: Date())
        #expect(a.withLock { $0 } == 1)
        #expect(b.withLock { $0 } == 2)
    }
}

struct ThreadTickSourceTests {
    @Test("it ticks at least N times within N intervals plus slack, stamping wall time")
    func ticksAtRate() async throws {
        let ticks = Mutex<[Date]>([])
        let interval = 0.02
        let n = 5
        let started = Date()
        let handle = ThreadTickSource().start(interval: interval) { at in ticks.withLock { $0.append(at) } }
        defer { handle.cancel() }
        // N × interval plus generous slack for a loaded test host.
        try await Task.sleep(for: .milliseconds(Int((Double(n) * interval + 0.5) * 1_000)))
        let seen = ticks.withLock { $0 }
        #expect(seen.count >= n, "got \(seen.count) ticks")
        #expect(seen.allSatisfy { $0 >= started })
        #expect(seen == seen.sorted())
    }

    @Test("after cancel, at most one more tick arrives and then none")
    func stopsAfterCancel() async throws {
        let count = Mutex(0)
        let interval = 0.02
        let handle = ThreadTickSource().start(interval: interval) { _ in count.withLock { $0 += 1 } }
        try await Task.sleep(for: .milliseconds(100))
        handle.cancel()
        // The loop checks the flag after its sleep, so one in-flight tick may
        // still land (the engine's generation guard drops it). Wait past it.
        try await Task.sleep(for: .milliseconds(Int(interval * 2 * 1_000)))
        let atRest = count.withLock { $0 }
        try await Task.sleep(for: .milliseconds(150))
        #expect(count.withLock { $0 } == atRest, "ticker kept running after cancel")
        #expect(atRest >= 1)
    }
}
