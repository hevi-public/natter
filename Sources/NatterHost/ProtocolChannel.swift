import Foundation
import NatterHostProtocol
import NatterProtocol
import Synchronization

/// The two protocol descriptors, moved off fds 0 and 1.
///
/// Library code prints to stdout (`STT.swift`'s model download,
/// `JSONFileStore`'s save failures, `ClientAudioConfig`'s unknown-engine
/// note), and `LocalTTS`/`VenvSetup` spawn processes that inherit stdin, so
/// the protocol cannot stay on the standard descriptors. After `claim()`,
/// fd 0 reads `/dev/null`, fd 1 is stderr, and only this type knows where the
/// frontend is. Both copies are close-on-exec, so no child can read commands
/// or write frames.
struct ProtocolChannel {
    let input: Int32
    let output: Int32

    static func claim() -> ProtocolChannel? {
        let input = fcntl(STDIN_FILENO, F_DUPFD_CLOEXEC, 3)
        let output = fcntl(STDOUT_FILENO, F_DUPFD_CLOEXEC, 3)
        guard input >= 0, output >= 0 else { return nil }
        let null = open("/dev/null", O_RDONLY)
        if null >= 0 {
            dup2(null, STDIN_FILENO)
            close(null)
        }
        fflush(stdout)
        dup2(STDERR_FILENO, STDOUT_FILENO)
        return ProtocolChannel(input: input, output: output)
    }
}

/// Reads commands one line at a time on a thread of its own and hands each
/// line over undecoded. EOF, or a read error, is reported once and ends it.
enum CommandReader {
    static func start(
        fd: Int32,
        onLine: @escaping @Sendable ([UInt8]) -> Void,
        onEnd: @escaping @Sendable () -> Void
    ) {
        let thread = Thread {
            var pending: [UInt8] = []
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
                if count < 0, errno == EINTR { continue }
                guard count > 0 else {
                    onEnd()
                    return
                }
                pending.append(contentsOf: buffer[0..<count])
                while let newline = pending.firstIndex(of: 0x0A) {
                    let line = Array(pending[..<newline])
                    pending.removeSubrange(...newline)
                    if !line.isEmpty { onLine(line) }
                }
            }
        }
        thread.name = "NatterHost.commands"
        thread.start()
    }
}

/// Writes host messages to the frontend on a thread of its own, so a frontend
/// that stops reading blocks this thread and never the engine or the
/// MainActor.
///
/// Views are newest-wins: a view posted while an older one is still waiting
/// replaces it, and at most one view is written per `minimumViewInterval`.
/// A sidebar posted with `post(sidebar:)` is newest-wins too, at most one per
/// `minimumSidebarInterval` (only titles and times moved; a selection change
/// goes through `post(_:)` and is written at once). Every other message is
/// written, in order, before the pending view; `exited` is written last of all
/// and ends the thread. The transcript patch is filled
/// in HERE, at write time, against the last frame actually written
/// (`ViewFrameComposer`).
final class FrameWriter: Sendable {
    struct PendingView: Sendable {
        var frame: ViewFrame
        var transcript: [ChatTurn]
    }

    private struct Outbox: Sendable {
        var messages: [HostMessage] = []
        var view: PendingView?
        var sidebar: Sidebar?
        /// What `requestResync` re-sends when nothing newer is waiting.
        var lastView: PendingView?
        var resync = false
        var exit: HostExit?
        var closed = false
    }

    static let minimumViewInterval: TimeInterval = 1.0 / 60
    static let minimumSidebarInterval: TimeInterval = 0.5

    private let fd: Int32
    private let outbox = Mutex(Outbox())
    private let wake = DispatchSemaphore(value: 0)
    private let drained = DispatchSemaphore(value: 0)
    private let onClosed: @Sendable () -> Void

    /// `onClosed` runs once, on the writer thread, when a write fails because
    /// nobody is reading any more.
    init(fd: Int32, onClosed: @escaping @Sendable () -> Void) {
        self.fd = fd
        self.onClosed = onClosed
    }

    func start() {
        let thread = Thread { [self] in run() }
        thread.name = "NatterHost.frames"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    func post(_ message: HostMessage) {
        outbox.withLock { $0.messages.append(message) }
        wake.signal()
    }

    func post(view frame: ViewFrame, transcript: [ChatTurn]) {
        let view = PendingView(frame: frame, transcript: transcript)
        outbox.withLock {
            $0.view = view
            $0.lastView = view
        }
        wake.signal()
    }

    /// A sidebar, throttled unless `immediately`: a selection or membership
    /// change is written at once, in order with the other messages, and drops
    /// any throttled sidebar still waiting (it is older, so writing it after
    /// would put a stale selection back on screen).
    func post(sidebar: Sidebar, immediately: Bool) {
        outbox.withLock {
            if immediately {
                $0.messages.append(.sidebar(sidebar))
                $0.sidebar = nil
            } else {
                $0.sidebar = sidebar
            }
        }
        wake.signal()
    }

    /// The next view carries the whole transcript; re-sends the last one if
    /// nothing newer is waiting.
    func requestResync() {
        outbox.withLock {
            $0.resync = true
            if $0.view == nil { $0.view = $0.lastView }
        }
        wake.signal()
    }

    /// Queues `exited` behind everything already posted and waits up to
    /// `timeout` for it to be written. False when it was not (the frontend is
    /// gone, or not reading).
    func finish(_ exit: HostExit, timeout: TimeInterval) -> Bool {
        let alreadyClosed = outbox.withLock { box -> Bool in
            box.exit = exit
            return box.closed
        }
        if alreadyClosed { return false }
        wake.signal()
        return drained.wait(timeout: .now() + timeout) == .success
    }

    private func run() {
        var composer = ViewFrameComposer()
        var lastViewWrite = Date.distantPast
        var lastSidebarWrite = Date.distantPast
        while true {
            // A throttled sidebar is waiting: wake when it falls due even if
            // nothing else is posted.
            let sidebarWaiting = outbox.withLock { $0.sidebar != nil }
            let sidebarDue = lastSidebarWrite.addingTimeInterval(Self.minimumSidebarInterval)
            _ = wake.wait(timeout: sidebarWaiting ? .now() + max(0, sidebarDue.timeIntervalSinceNow) : .distantFuture)
            let viewWaiting = outbox.withLock { $0.view != nil && $0.exit == nil }
            let sinceLast = Date().timeIntervalSince(lastViewWrite)
            if viewWaiting, sinceLast < Self.minimumViewInterval {
                // Newer views posted meanwhile replace this one: the coalescing.
                Thread.sleep(forTimeInterval: Self.minimumViewInterval - sinceLast)
            }
            let sidebarDueNow = Date().timeIntervalSince(lastSidebarWrite) >= Self.minimumSidebarInterval
            let batch = outbox.withLock { box -> Outbox in
                var taken = box
                box.messages = []
                box.view = nil
                box.resync = false
                if sidebarDueNow || box.exit != nil {
                    box.sidebar = nil
                } else {
                    taken.sidebar = nil
                }
                return taken
            }
            if batch.resync { composer.requestResync() }
            for message in batch.messages where !write(message) { return }
            if let sidebar = batch.sidebar {
                guard write(.sidebar(sidebar)) else { return }
                lastSidebarWrite = Date()
            }
            if let view = batch.view {
                guard write(.view(composer.compose(view.frame, transcript: view.transcript))) else { return }
                lastViewWrite = Date()
            }
            if let exit = batch.exit {
                if write(.exited(exit)) { drained.signal() }
                return
            }
        }
    }

    /// False, after reporting it once, when the frontend has stopped reading.
    private func write(_ message: HostMessage) -> Bool {
        guard let line = try? HostCodec.json.line(message) else {
            FileHandle.standardError.write(Data("NatterHost: could not encode \(message)\n".utf8))
            return true
        }
        let written = line.withUnsafeBytes { raw -> Bool in
            var offset = 0
            while offset < raw.count {
                let count = Foundation.write(fd, raw.baseAddress! + offset, raw.count - offset)
                if count < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += count
            }
            return true
        }
        if !written {
            outbox.withLock { $0.closed = true }
            onClosed()
        }
        return written
    }
}
