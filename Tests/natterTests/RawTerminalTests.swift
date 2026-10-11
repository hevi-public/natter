import Darwin
import Foundation
import Testing
@testable import natter

/// `natter chat`'s raw mode, and the terminal's settings put back (natter#251).
/// Run against a pseudo-terminal this process opens, so no real terminal is
/// touched. Settings belong to the device, so one process can see what another
/// left on it. Serialized: raw mode is one per process, and the exit tests
/// hand their child the terminal through the environment.
@Suite(.serialized)
struct RawTerminalTests {
    private struct PseudoTerminal {
        let primary: Int32
        let secondary: Int32
        let path: String

        init() throws {
            var primary: Int32 = -1
            var secondary: Int32 = -1
            guard openpty(&primary, &secondary, nil, nil, nil) == 0 else { throw POSIXError(.ENXIO) }
            self.primary = primary
            self.secondary = secondary
            path = String(cString: ttyname(secondary))
        }

        func settings() -> termios {
            var settings = termios()
            tcgetattr(secondary, &settings)
            return settings
        }

        func close() {
            Darwin.close(primary)
            Darwin.close(secondary)
        }
    }

    /// Field by field: the struct has padding, which a byte compare would read.
    /// PENDIN is left out: the kernel sets it itself when a terminal goes back
    /// to line editing (seen 2026-10-11 on a pseudo-terminal, macOS 27), and it
    /// is not a setting anyone chose.
    private static func same(_ a: termios, _ b: termios) -> Bool {
        let lflag = { (flags: tcflag_t) in flags & ~tcflag_t(PENDIN) }
        let flags = a.c_iflag == b.c_iflag && a.c_oflag == b.c_oflag && a.c_cflag == b.c_cflag
            && lflag(a.c_lflag) == lflag(b.c_lflag)
        let speeds = a.c_ispeed == b.c_ispeed && a.c_ospeed == b.c_ospeed
        var ac = a.c_cc, bc = b.c_cc
        let controls = withUnsafeBytes(of: &ac) { x in withUnsafeBytes(of: &bc) { y in x.elementsEqual(y) } }
        return flags && speeds && controls
    }

    @Test("raw mode turns echo and line editing off, and restore puts back exactly what it found, once")
    func enterAndRestore() throws {
        let terminal = try PseudoTerminal()
        defer { terminal.close() }
        let before = terminal.settings()
        #expect(before.c_lflag & tcflag_t(ECHO) != 0, "a new pseudo-terminal echoes")

        #expect(RawTerminal.enter(fd: terminal.secondary))
        #expect(RawTerminal.isOn)
        let raw = terminal.settings()
        #expect(raw.c_lflag & tcflag_t(ECHO | ICANON) == 0)
        #expect(raw.c_lflag & tcflag_t(ISIG) != 0, "Ctrl-C is still a signal")
        #expect(raw.c_cc.16 == 1 && raw.c_cc.17 == 0)
        #expect(!RawTerminal.enter(fd: terminal.secondary), "a second enter changes nothing")

        RawTerminal.restore()
        #expect(!RawTerminal.isOn)
        #expect(Self.same(terminal.settings(), before))
        RawTerminal.restore()
        #expect(Self.same(terminal.settings(), before), "a second restore changes nothing")
    }

    @Test("a descriptor that is not a terminal is left alone")
    func notATerminal() {
        var ends: [Int32] = [0, 0]
        #expect(pipe(&ends) == 0)
        defer { ends.forEach { close($0) } }
        #expect(!RawTerminal.enter(fd: ends[0]))
        #expect(!RawTerminal.isOn)
    }

    /// The case natter#251 found: Ctrl-C killed `natter chat` with echo still
    /// off. Each child puts the terminal in raw mode and is killed by a signal;
    /// the terminal must have its settings back, and the child must still die
    /// of the signal.
    @Test("a process killed by SIGINT, SIGTERM, SIGHUP or SIGQUIT in raw mode dies of it, and leaves the terminal as it found it")
    func signalRestores() async throws {
        // One signal after another, not as arguments: the child finds the
        // terminal and the signal through the environment (an exit test's body
        // cannot capture), which cases running side by side would share.
        for signal in [SIGINT, SIGTERM, SIGHUP, SIGQUIT] {
            let terminal = try PseudoTerminal()
            defer { terminal.close() }
            let before = terminal.settings()
            setenv("NATTER_TEST_PTY", terminal.path, 1)
            setenv("NATTER_TEST_SIGNAL", String(signal), 1)
            defer {
                unsetenv("NATTER_TEST_PTY")
                unsetenv("NATTER_TEST_SIGNAL")
            }
            await #expect(processExitsWith: .signal(signal), "signal \(signal)") {
                let environment = ProcessInfo.processInfo.environment
                let path = environment["NATTER_TEST_PTY"] ?? ""
                let signal = Int32(environment["NATTER_TEST_SIGNAL"] ?? "") ?? 0
                let fd = open(path, O_RDWR | O_NOCTTY)
                guard fd >= 0, RawTerminal.enter(fd: fd) else { _exit(3) }
                // This body runs on a thread with the four signals blocked
                // (seen 2026-10-11: sigprocmask reported all four, and a raise
                // was left pending), which natter's main thread does not have.
                // So the signal goes to the process, and is taken by whichever
                // thread does not block it. The child waits for it and then
                // leaves through `_exit`, which skips `atexit`, so only the
                // signal handler can have put the terminal back. (With `raise`
                // and `exit`, the atexit restore ran first and the test could
                // not see a missing handler.)
                var unblocked = sigset_t()
                sigemptyset(&unblocked)
                sigaddset(&unblocked, signal)
                sigprocmask(SIG_UNBLOCK, &unblocked, nil)
                kill(getpid(), signal)
                for _ in 0..<500 { usleep(10_000) }
                _exit(4)
            }
            #expect(Self.same(terminal.settings(), before), "signal \(signal)")
        }
    }

    @Test("a process that calls exit in raw mode leaves the terminal as it found it")
    func exitRestores() async throws {
        let terminal = try PseudoTerminal()
        defer { terminal.close() }
        let before = terminal.settings()
        setenv("NATTER_TEST_PTY", terminal.path, 1)
        defer { unsetenv("NATTER_TEST_PTY") }
        await #expect(processExitsWith: .exitCode(7)) {
            let path = ProcessInfo.processInfo.environment["NATTER_TEST_PTY"] ?? ""
            let fd = open(path, O_RDWR | O_NOCTTY)
            guard fd >= 0, RawTerminal.enter(fd: fd) else { exit(3) }
            exit(7)
        }
        #expect(Self.same(terminal.settings(), before))
    }
}
