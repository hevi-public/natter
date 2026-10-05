import Foundation
import NatterProtocol
import Darwin

/// Connects to `DisplaySocketServer`, sends one `DisplaySocketRequest`, reads one
/// `DisplayResponse`, with a timeout — the client half of ADR 0018 decision
/// 2's "stateless … reconnects to the socket on every call".
public struct DisplaySocketClient: Sendable {
    public let socketPath: String
    public let token: String
    public let timeout: TimeInterval

    public init(socketPath: String, token: String, timeout: TimeInterval = 5) {
        self.socketPath = socketPath
        self.token = token
        self.timeout = timeout
    }

    /// Never throws: a connect failure, a timeout, or a malformed reply all
    /// come back as `.error("display unavailable: …")` — exactly the shape
    /// `DisplayMCPServer` needs to answer with a tool-level error rather
    /// than aborting the turn (ADR 0018 consequences: "a display failure
    /// must never become a voice failure").
    public func send(_ command: DisplayCommand) -> DisplayResponse {
        guard socketPath.utf8.count < 104 else {
            return .error("display unavailable: socket path too long")
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            return .error("display unavailable: \(String(cString: strerror(errno)))")
        }
        defer { close(fd) }

        var timeoutValue = timeval(
            tv_sec: Int(timeout),
            tv_usec: Int32((timeout - timeout.rounded(.down)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeoutValue, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeoutValue, socklen_t(MemoryLayout<timeval>.size))
        // See `DisplaySocketServer.handleConnection`'s comment: a write to a
        // peer that already hung up would otherwise raise SIGPIPE.
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var address = unixSocketAddress(for: socketPath)
        let addressLength = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                connect(fd, sockaddrPointer, addressLength)
            }
        }
        guard connected == 0 else {
            return .error("display unavailable: \(String(cString: strerror(errno)))")
        }

        guard let requestData = try? DisplayLineCodec.encode(
            DisplaySocketRequest(token: token, command: command))
        else {
            return .error("display unavailable: could not encode request")
        }
        guard DisplayLineCodec.writeLine(requestData, to: fd) else {
            return .error("display unavailable: short write")
        }
        guard let responseLine = DisplayLineCodec.readLine(fd: fd) else {
            return .error("display unavailable: no response")
        }
        guard let response = try? DisplayLineCodec.decode(DisplayResponse.self, from: responseLine)
        else {
            return .error("display unavailable: malformed response")
        }
        return response
    }
}
