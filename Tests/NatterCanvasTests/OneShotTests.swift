import Foundation
@testable import NatterCanvas
import Testing

/// `OneShot.wait` ends when its task is cancelled, not only when the value
/// or the timeout arrives. Without that, swift-testing's `.timeLimit` (which
/// cancels the test's task and nothing more) cannot end a wait whose timer is
/// long: a one-hour heartbeat timeout kept `CanvasRunawayTests` running past
/// ten minutes under a one-minute limit (natter#220, 2026-10-09).
///
/// The waits here time out in 30 s, not an hour, so code that ignores
/// cancellation fails these tests inside the time limit instead of hanging
/// them. "Promptly" is under 10 s, not under 1 s: in a full `swift test`
/// the sibling canvas suites hold the main actor, and the cancellation's hop
/// back to it took 1.1 s in one such run (2026-10-09).
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct OneShotCancellationTests {
    static let timeout: Duration = .seconds(30)
    static let prompt: Duration = .seconds(10)

    @Test("cancelling a waiting task ends the wait with the fallback, promptly")
    func cancelWhileWaiting() async {
        let shot = OneShot<Int>()
        let waiter = Task { await shot.wait(timeout: Self.timeout, fallback: -1) }
        #expect(await CanvasTest.until(seconds: 2) { shot.isWaiting })
        let start = ContinuousClock.now
        waiter.cancel()
        let value = await waiter.value
        #expect(value == -1)
        #expect(ContinuousClock.now - start < Self.prompt)
    }

    @Test("a task cancelled before it waits does not wait")
    func cancelledBeforeWaiting() async {
        let shot = OneShot<Int>()
        // Timed from inside the task, so the wait for the main actor before
        // the task first runs is not counted.
        let waiter = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            let start = ContinuousClock.now
            let value = await shot.wait(timeout: Self.timeout, fallback: -1)
            return (value, ContinuousClock.now - start)
        }
        let (value, elapsed) = await waiter.value
        #expect(value == -1)
        #expect(elapsed < Self.prompt)
    }

    @Test("a value fired after cancellation does not resume the wait a second time")
    func fireAfterCancel() async {
        let shot = OneShot<Int>()
        let waiter = Task { await shot.wait(timeout: Self.timeout, fallback: -1) }
        #expect(await CanvasTest.until(seconds: 2) { shot.isWaiting })
        waiter.cancel()
        #expect(await waiter.value == -1)
        shot.fire(7)
        #expect(!shot.isWaiting)
    }

    @Test("without cancellation the fired value and the timeout still decide the wait")
    func uncancelledBehaviourUnchanged() async {
        let fired = OneShot<Int>()
        let waiter = Task { await fired.wait(timeout: Self.timeout, fallback: -1) }
        #expect(await CanvasTest.until(seconds: 2) { fired.isWaiting })
        fired.fire(7)
        #expect(await waiter.value == 7)

        let early = OneShot<Int>()
        early.fire(3)
        #expect(await early.wait(timeout: Self.timeout, fallback: -1) == 3)

        let timedOut = OneShot<Int>()
        #expect(await timedOut.wait(timeout: .milliseconds(50), fallback: -1) == -1)
    }
}
