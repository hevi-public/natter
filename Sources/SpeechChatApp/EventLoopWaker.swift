import AppKit
import Foundation

/// THE STANDING FIX for the freeze family — active in every run mode.
///
/// While a conversation runs, posts a synthetic application-defined NSEvent
/// 4×/s from a dedicated thread. Field evidence: macOS suppresses this
/// process's runloop wakeups until a REAL input event arrives —
/// transcription advanced exactly one word per keypress, timers and queued
/// MainActor jobs sat frozen 12–54s, and CFRunLoopWakeUp did not help
/// because the app parks in nextEventMatchingMask waiting on the event
/// port specifically. A posted NSEvent is the documented wake for that
/// wait — it is how Firefox wakes the native loop for off-thread work
/// (Mozilla bug 1690687).
///
/// The "bundled apps get normal event-loop treatment" theory was FALSIFIED
/// in the field: a proper .app showed the identical signature (`tick
/// consumer lag 6.8s (produced but not handled)` burst-drained on a
/// keypress), so the guard that disabled this inside bundles is gone.
/// Why macOS suppresses even the bundled app remains unowned (suspects:
/// occluded-window App Nap overriding the latency-critical assertion; the
/// macOS 26 AppKit UpdateCycle) — with the waker active, suppression
/// windows are capped at 250ms and the question is academic.
@MainActor
final class EventLoopWaker {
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

    private var flag: Flag?

    func start() {
        guard flag == nil else { return }
        let flag = Flag()
        flag.set(true)
        self.flag = flag
        let thread = Thread {
            while flag.get() {
                Thread.sleep(forTimeInterval: 0.25)
                guard let event = NSEvent.otherEvent(
                    with: .applicationDefined,
                    location: .zero,
                    modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: 0,
                    context: nil,
                    subtype: 0,
                    data1: 0,
                    data2: 0
                ) else { continue }
                NSApp?.postEvent(event, atStart: false)
            }
        }
        thread.name = "EventLoopWaker"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func stop() {
        flag?.set(false)
        flag = nil
    }
}
