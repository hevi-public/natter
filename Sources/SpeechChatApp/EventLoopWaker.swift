import AppKit
import Foundation

/// EXPERIMENT (freeze diagnosis) — DELETE once the app ships as a proper
/// .app bundle.
///
/// While a conversation runs, posts a synthetic application-defined NSEvent
/// 4×/s from a dedicated thread. Field evidence: macOS suppresses this
/// unbundled GUI process's runloop wakeups until a REAL input event arrives
/// (transcription advanced exactly one word per keypress; timers and queued
/// MainActor jobs sat frozen 12–54s; CFRunLoopWakeUp did not help because
/// the app parks in nextEventMatchingMask waiting on the event port
/// specifically). A posted NSEvent is the documented wake for that wait —
/// it is how Firefox wakes the native loop for off-thread work (Mozilla
/// bug 1690687). If this cures the freeze, the diagnosis is confirmed and
/// the permanent fix is bundling.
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
