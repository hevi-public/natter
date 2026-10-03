import Foundation
import NatterProtocol
// Darwin only: `Package.swift` targets macOS exclusively (`platforms:
// [.macOS(.v26)]`), and this file uses `sockaddr_un.sun_len`, a BSD field
// Linux's `sockaddr_un` does not have.
import Darwin

/// Why a `DisplayCommand` could not be shown — the handler's own failure,
/// distinct from a transport problem (`DisplaySocketError`), which the
/// caller never sees: a socket-level failure never reaches the handler at
/// all.
public enum DisplayError: Error, Sendable, Equatable {
    case failed(String)
}

/// Why `DisplaySocketServer.bind` could not start.
public enum DisplaySocketError: Error, Sendable, Equatable {
    /// `sun_path` is 104 bytes on Darwin, including the NUL terminator a C
    /// string needs — 103 usable bytes.
    case pathTooLong(String)
    /// Something exists at the path that is not a stale socket — refused
    /// rather than unlinked (ADR 0018 consequences: "new attack surface on
    /// the local machine").
    case pathOccupied(String)
    case systemError(String)
}

/// Binds a Unix domain socket and answers one `DisplaySocketRequest` per
/// connection (ADR 0018 decision 2). The transport half of the display
/// channel: token verification and line framing live here; the MCP/JSON-RPC
/// shape lives in `DisplayMCPServer`; what a `DisplayCommand` actually DOES
/// is the handler closure the caller supplies — this type never looks
/// inside one.
///
/// A `present` call (natter#204) goes to a second closure, `presenter`, after
/// the same token check: the token is checked once, before either closure
/// could run. A caller that serves no presentations leaves `presenter` at its
/// default, which answers every one with an error.
///
/// `@unchecked Sendable`: `listenFD` and `readSource` are set once in `bind`
/// before the instance is handed to anyone, and touched afterwards only from
/// the read source's own serial `queue` (the accept loop and every
/// connection's read/respond) and from that same source's cancel handler —
/// one queue owns the file descriptor's lifecycle end to end, so there is
/// never a second thread racing to close it. `stop()` only calls `cancel()`,
/// which is documented safe to call from any thread.
public final class DisplaySocketServer: @unchecked Sendable {
    public let socketPath: String
    private let listenFD: Int32
    private let queue: DispatchQueue
    private var readSource: DispatchSourceRead?

    private init(socketPath: String, listenFD: Int32, queue: DispatchQueue) {
        self.socketPath = socketPath
        self.listenFD = listenFD
        self.queue = queue
    }

    /// Binds `path`. Refuses to bind over anything at `path` that is not a
    /// stale socket (`removeStaleSocketIfAny`) rather than unlinking it
    /// blindly. After bind, `chmod`s the socket file to 0600 and verifies
    /// that with `stat` — umask alone is not trusted; the caller is expected
    /// to have created `path`'s parent directory 0700 first
    /// (`DisplayChannel` does).
    ///
    /// The listening socket is non-blocking and driven by a
    /// `DispatchSourceRead`: closing a blocking listener's fd from another
    /// thread does not reliably wake a thread parked in `accept()` on
    /// Darwin, so `stop()` cancelling the source is the only teardown path.
    ///
    /// The handler gets the panel a canvas `show` draws into, already
    /// validated or minted here (natter#206 phase B); nil for `showDiff`.
    public typealias Handler = @Sendable (DisplayCommand, PanelID?) async -> Result<PanelID, DisplayError>
    /// Answers a presentation with its result sentence when the narration ends.
    public typealias Presenter = @Sendable (PresentationScript) async -> Result<String, DisplayError>

    public static let noPresenter: Presenter = { _ in
        .failure(.failed("display unavailable: presentations are not served here"))
    }

    public static func bind(
        path: String,
        token: DisplayToken,
        handler: @escaping Handler,
        presenter: @escaping Presenter = noPresenter
    ) throws -> DisplaySocketServer {
        guard path.utf8.count < 104 else {
            throw DisplaySocketError.pathTooLong(path)
        }

        try removeStaleSocketIfAny(at: path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw DisplaySocketError.systemError("socket: \(lastErrorMessage())")
        }

        var address = unixSocketAddress(for: path)
        let addressLength = socklen_t(MemoryLayout<sockaddr_un>.size)
        // Qualified as `Darwin.bind`: `DisplaySocketServer.bind(path:...)`,
        // this very method, would otherwise shadow the free function.
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.bind(fd, sockaddrPointer, addressLength)
            }
        }
        guard bound == 0 else {
            let message = lastErrorMessage()
            close(fd)
            throw DisplaySocketError.systemError("bind: \(message)")
        }

        guard chmod(path, 0o600) == 0 else {
            let message = lastErrorMessage()
            close(fd)
            unlink(path)
            throw DisplaySocketError.systemError("chmod: \(message)")
        }
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & 0o777 == 0o600 else {
            close(fd)
            unlink(path)
            throw DisplaySocketError.systemError("socket did not end up mode 0600: \(path)")
        }

        guard listen(fd, 16) == 0 else {
            let message = lastErrorMessage()
            close(fd)
            unlink(path)
            throw DisplaySocketError.systemError("listen: \(message)")
        }

        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        let queue = DispatchQueue(label: "natter-display.socket-server")
        let server = DisplaySocketServer(socketPath: path, listenFD: fd, queue: queue)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak server] in
            server?.acceptPendingConnections(token: token, handler: handler, presenter: presenter)
        }
        source.setCancelHandler {
            close(fd)
            unlink(path)
        }
        server.readSource = source
        source.resume()
        return server
    }

    /// Stops accepting NEW connections, closes the listening socket and
    /// unlinks the socket file (the source's cancel handler). A connection
    /// already accepted finishes on its own.
    public func stop() {
        readSource?.cancel()
    }

    /// The listener is non-blocking and level-triggered, so one readability
    /// event can mean several pending connections; drain until `accept`
    /// reports nothing left (`EAGAIN`) or the listener is gone.
    private func acceptPendingConnections(
        token: DisplayToken, handler: @escaping Handler, presenter: @escaping Presenter
    ) {
        while true {
            let clientFD = accept(listenFD, nil, nil)
            guard clientFD >= 0 else { return }
            handleConnection(clientFD, token: token, handler: handler, presenter: presenter)
        }
    }

    /// One request, one response, one connection. The read happens
    /// synchronously on the accept queue — bounded and receive-timeout
    /// guarded, so a stuck client cannot wedge the listener behind it — and
    /// once a request is parsed and the token checked, the handler and the
    /// write happen inside a `Task`, off this queue.
    private func handleConnection(
        _ fd: Int32, token: DisplayToken, handler: @escaping Handler, presenter: @escaping Presenter
    ) {
        // `accept()` on a non-blocking listener hands back a non-blocking
        // client fd on Darwin (verified empirically, 2026-09-28: a
        // non-blocking read here raced the client's own write and returned
        // EAGAIN instead of waiting). Cleared explicitly so `SO_RCVTIMEO`
        // below actually bounds a BLOCKING read instead of being silently
        // meaningless on a non-blocking one.
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)

        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        // A client that connects and vanishes before we respond would raise
        // SIGPIPE on the `write` in `respond` otherwise — Darwin's per-write
        // opt-out, so a write failure comes back as EPIPE instead.
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        guard let line = DisplayLineCodec.readLine(fd: fd) else {
            close(fd)
            return
        }
        guard let request = try? DisplayLineCodec.decode(DisplaySocketRequest.self, from: line) else {
            respond(.error("malformed request"), to: fd)
            return
        }
        guard token.matches(request.token) else {
            // Refused before the handler is ever called — the property the
            // `.security` tests pin (NatterDisplayTests).
            respond(.error("unauthorized"), to: fd)
            return
        }
        Task {
            switch request.call {
            case .show(let command, let panel):
                respond(await Self.show(command, panel: panel, handler: handler), to: fd)
            case .present(let script):
                // Answered when the narration ends — up to the app's cap, not
                // the 5 s send timeout below, which bounds only the write.
                switch await presenter(script) {
                case .success(let result):
                    respond(.presented(result), to: fd)
                case .failure(.failed(let message)):
                    respond(.error(message), to: fd)
                }
            }
        }
    }

    /// One show call: checked, its panel resolved, then handed to the app.
    private static func show(
        _ command: DisplayCommand, panel: PanelID?, handler: @escaping Handler
    ) async -> DisplayResponse {
        switch resolvePanel(for: command, requested: panel) {
        case .failure(.failed(let message)):
            return .error(message)
        case .success(let resolved):
            switch await handler(command, resolved) {
            case .success(let shown): return .ok(shown)
            case .failure(.failed(let message)): return .error(message)
            }
        }
    }

    /// The panel a command draws into, or why it is refused before the
    /// handler runs (natter#206 phase B, 2026-10-03; `showFile` and `step`
    /// added by natter#205). `showDiff` names none
    /// (the server's Workspace tab). A `show` is held to `ShowCall`'s rules,
    /// the same the MCP helper applies, and gets a fresh panel when it names
    /// none. `showElided` is the replay ring's own marker and is never
    /// accepted from outside.
    static func resolvePanel(for command: DisplayCommand, requested: PanelID?) -> Result<PanelID?, DisplayError> {
        switch command {
        case .showDiff:
            return .success(nil)
        case .showElided:
            return .failure(.failed("display unavailable: an elided show is not accepted"))
        case .show:
            if let problem = ShowCall.validate(command, panel: requested) { return .failure(.failed(problem.message)) }
            return .success(requested ?? .mintCanvas())
        case .showFile:
            // natter#205: the call's shape here; whether the path may be read
            // is the handler's (`ReadScope.resolve`, in VoiceSession).
            if let problem = ShowFileCall.validate(command, panel: requested) {
                return .failure(.failed(problem.message))
            }
            return .success(requested ?? .mintCanvas())
        case .step:
            // natter#205: a panel step comes only from a presentation's
            // scheduler, after `present`'s own validation; never from outside.
            return .failure(.failed("display unavailable: a step is not accepted"))
        }
    }

    private func respond(_ response: DisplayResponse, to fd: Int32) {
        if let data = try? DisplayLineCodec.encode(response) {
            DisplayLineCodec.writeLine(data, to: fd)
        }
        close(fd)
    }

    /// A stale socket (bound, but nothing listening any more — the app quit
    /// without a clean `stop()`) is removed so the next session can bind.
    /// Anything else at `path` refuses the bind instead: a regular file, a
    /// directory, or a socket something IS actually listening on.
    private static func removeStaleSocketIfAny(at path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else { return }   // nothing there
        guard info.st_mode & S_IFMT == S_IFSOCK else {
            throw DisplaySocketError.pathOccupied("not a socket: \(path)")
        }
        let probeFD = socket(AF_UNIX, SOCK_STREAM, 0)
        guard probeFD >= 0 else {
            throw DisplaySocketError.systemError("socket (stale probe): \(lastErrorMessage())")
        }
        defer { close(probeFD) }
        var address = unixSocketAddress(for: path)
        let addressLength = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                connect(probeFD, sockaddrPointer, addressLength)
            }
        }
        if connected == 0 {
            throw DisplaySocketError.pathOccupied("already in use: \(path)")
        }
        guard errno == ECONNREFUSED else {
            // Anything other than "nobody home" is treated conservatively:
            // refuse rather than guess.
            throw DisplaySocketError.pathOccupied(
                "could not confirm a stale socket at \(path): \(lastErrorMessage())")
        }
        unlink(path)
    }

    private static func lastErrorMessage() -> String {
        String(cString: strerror(errno))
    }
}

/// `sockaddr_un` for `path`, with `sun_len`/`sun_family` set and `sun_path`
/// copied in byte by byte (the tuple Swift imports it as has no subscript,
/// so this is `withUnsafeMutableBytes` over the tuple rather than a `strcpy`
/// into a rebound pointer). Shared by `bind` and the stale-socket probe, and
/// by `DisplaySocketClient`'s own `connect`.
func unixSocketAddress(for path: String) -> sockaddr_un {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    withUnsafeMutableBytes(of: &address.sun_path) { rawBuffer in
        for (index, byte) in path.utf8CString.enumerated() {
            rawBuffer[index] = UInt8(bitPattern: byte)
        }
    }
    return address
}

