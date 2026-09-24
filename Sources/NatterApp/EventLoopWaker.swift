import AppKit
import CoreGraphics
import Foundation
import NatterAppModel

/// THE STANDING FIX for the freeze family — active in every run mode.
///
/// While a conversation runs, posts a synthetic application-defined NSEvent
/// 4×/s from a dedicated thread: macOS suppresses this process's runloop
/// wakeups until input arrives (field: transcription advanced one word per
/// keypress; timers and queued MainActor jobs frozen 12–54s). Posting
/// NSEvents is how Firefox wakes the native loop for off-thread work
/// (Mozilla bug 1690687).
///
/// Field round 2: in-process NSEvents helped but did not fully cure it —
/// consumer lag still hit seconds, and the user found that SLOW Send-Now
/// presses did nothing while RAPID presses drained the backlog. Real input
/// is WindowServer-routed and carries scheduling importance that
/// in-process posts do not. So the waker now measures its own delivery
/// (ChatView's event monitor counts our events back in) and ESCALATES to
/// WindowServer-routed CGEvents posted to our own pid — the closest
/// synthetic equivalent of the user's rapid clicking — whenever posts go
/// undelivered for 2s. Delivery stats land in the flight recorder
/// ("app waker: posted=… received=… cgEscalations=…") via onStats.
///
/// SECOND ROLE (round 12): these events are also the CARRIER for the UI
/// rescue path. ChatView's monitor calls `ConversationViewModel.drainLatest()` on
/// every one of them (see ChatView.installKeyMonitor), so the transcript
/// mirror advances from runloop event dispatch while the VM's queued-job pump
/// is starved. The waker is therefore load-bearing for display, not just an
/// experiment — do not delete it.
@MainActor
final class EventLoopWaker: EventLoopWaking {
    /// Subtype marking OUR synthetic events, so the receive counter never
    /// counts anything else.
    static let wakerEventSubtype: Int16 = 0x5741  // "WA"

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func get() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
        func set(_ newValue: Bool) {
            lock.lock()
            defer { lock.unlock() }
            value = newValue
        }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func bump() {
            lock.lock()
            value += 1
            lock.unlock()
        }
        func read() -> Int {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
        func reset() {
            lock.lock()
            value = 0
            lock.unlock()
        }
    }

    private var flag: Flag?
    private let received = Counter()
    /// Main-runloop .beforeWaiting fires in common modes — the runloop
    /// activity CA commits ride on. Flat during a freeze = pixels impossible
    /// no matter what the rescue applies; growing = the block is upstream
    /// (SwiftUI/UpdateCycle scheduling), not the loop.
    /// PASSIVE MEASUREMENT ONLY. This does not try to wake anything —
    /// CFRunLoopWakeUp as a cure was falsified in rounds 7-8.
    private let loopObserverFires = Counter()
    private var loopObserver: CFRunLoopObserver?
    /// Called off-main with a stats line roughly every 10s while running.
    var onStats: (@Sendable (String) -> Void)?

    /// ChatView's local event monitor calls this for every delivered event
    /// carrying `wakerEventSubtype` — the proof our posts reach the loop.
    func noteReceived() {
        received.bump()
    }

    func start() {
        guard flag == nil else { return }
        let flag = Flag()
        flag.set(true)
        self.flag = flag
        // Per-session alignment with the thread-local `posted` counter — the
        // carryover from earlier sessions made posted-received hugely
        // negative and kept the CG escalation dormant through real freezes
        // (field stats: received=170 vs posted=40, cgEscalations=0).
        received.reset()
        loopObserverFires.reset()
        let fires = loopObserverFires
        if loopObserver == nil {
            let observer = CFRunLoopObserverCreateWithHandler(
                kCFAllocatorDefault,
                CFRunLoopActivity.beforeWaiting.rawValue,
                true, 0
            ) { _, _ in fires.bump() }
            loopObserver = observer
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
        let received = self.received
        let onStats = self.onStats
        let pid = pid_t(ProcessInfo.processInfo.processIdentifier)
        let thread = Thread {
            var posted = 0
            var escalations = 0
            var lastStats = Date()
            while flag.get() {
                Thread.sleep(forTimeInterval: 0.25)
                if let event = NSEvent.otherEvent(
                    with: .applicationDefined,
                    location: .zero,
                    modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: 0,
                    context: nil,
                    subtype: EventLoopWaker.wakerEventSubtype,
                    data1: posted,
                    data2: 0
                ) {
                    NSApp?.postEvent(event, atStart: false)
                    posted += 1
                }
                // The WindowServer-routed, input-shaped event is the PRIMARY
                // medicine, posted every beat: field stats proved the pump
                // dequeues in-process NSEvents even mid-freeze while
                // MainActor jobs starve — consistent with macOS 26 draining
                // MainActor work on input/display update cycles. Real input
                // (the user's rapid Send presses) always cured it; this is
                // that input, synthesized 4×/s at a fixed offscreen point.
                if let cg = CGEvent(
                    mouseEventSource: nil,
                    mouseType: .mouseMoved,
                    mouseCursorPosition: CGPoint(x: 0, y: 0),
                    mouseButton: .left
                ) {
                    cg.postToPid(pid)
                }
                // Pump-death metric only (rare mode: even NSEvents ignored).
                if posted - received.read() > 4 {
                    escalations += 1
                }
                if Date().timeIntervalSince(lastStats) > 10 {
                    lastStats = Date()
                    onStats?("waker: posted=\(posted) received=\(received.read()) pumpGaps=\(escalations) loopObs=\(fires.read())")
                }
            }
        }
        thread.name = "EventLoopWaker"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func stop() {
        flag?.set(false)
        if let loopObserver {
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), loopObserver, .commonModes)
        }
        loopObserver = nil
        flag = nil
    }
}
