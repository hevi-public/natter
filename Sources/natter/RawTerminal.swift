import Darwin

/// Raw mode for `natter chat`'s interactive terminal (no echo, no line editing,
/// every byte delivered at once), and the settings it found put back on every
/// way out the process has (natter#251):
///
/// - the chat loop's own return, and an error thrown out of it (a `defer`);
/// - `exit` from anywhere (`atexit`);
/// - SIGINT (Ctrl-C), SIGTERM, SIGHUP and SIGQUIT (Ctrl-\): a handler restores
///   the terminal, puts the default action back and raises the signal again,
///   so the process still dies of it as it did before.
///
/// Not covered: a crash and SIGKILL, which leave the terminal raw, and a stop
/// (Ctrl-Z), which this does not handle; whether the shell puts its own
/// settings back while the job is stopped was not checked (natter#251).
///
/// Ctrl-C was the common case: until natter#251 it killed the process with
/// echo still off, and the shell took no visible input until `stty sane`.
enum RawTerminal {
    /// Raw mode on `fd`. False, and nothing changed, when `fd` is not a
    /// terminal. Once only: a second call while raw is on changes nothing.
    @discardableResult
    static func enter(fd: Int32 = STDIN_FILENO) -> Bool {
        guard isatty(fd) == 1, state.pointee.on == 0 else { return false }
        guard tcgetattr(fd, &state.pointee.saved) == 0 else { return false }
        var raw = state.pointee.saved
        raw.c_lflag &= ~tcflag_t(ECHO | ICANON)
        raw.c_cc.16 = 1  // VMIN: deliver every byte
        raw.c_cc.17 = 0  // VTIME: no read timeout
        state.pointee.fd = fd
        state.pointee.on = 1
        guard tcsetattr(fd, TCSANOW, &raw) == 0 else {
            state.pointee.on = 0
            return false
        }
        if !handlersInstalled {
            handlersInstalled = true
            atexit { RawTerminal.restore() }
            for signal in [SIGINT, SIGTERM, SIGHUP, SIGQUIT] {
                Darwin.signal(signal, rawTerminalSignalled)
            }
        }
        return true
    }

    /// The settings `enter` found, back. Safe to call any number of times, and
    /// from the signal handler.
    static func restore() {
        guard state.pointee.on != 0 else { return }
        state.pointee.on = 0
        tcsetattr(state.pointee.fd, TCSANOW, &state.pointee.saved)
    }

    static var isOn: Bool { state.pointee.on != 0 }

    /// Heap storage the signal handler can read without Swift's exclusivity
    /// checks or a lazy global's first-use initialisation, both of which `enter`
    /// has already been through by the time a handler can run.
    fileprivate struct State {
        var saved = termios()
        var fd: Int32 = STDIN_FILENO
        var on: sig_atomic_t = 0
    }

    fileprivate static let state: UnsafeMutablePointer<State> = {
        let pointer = UnsafeMutablePointer<State>.allocate(capacity: 1)
        pointer.initialize(to: State())
        return pointer
    }()

    private static var handlersInstalled = false
}

/// Restores the terminal, then dies of the signal as the default action would.
/// `tcsetattr`, `signal` and `raise` are async-signal-safe.
private func rawTerminalSignalled(_ signal: Int32) {
    let state = RawTerminal.state
    if state.pointee.on != 0 {
        state.pointee.on = 0
        tcsetattr(state.pointee.fd, TCSANOW, &state.pointee.saved)
    }
    Darwin.signal(signal, SIG_DFL)
    raise(signal)
}
