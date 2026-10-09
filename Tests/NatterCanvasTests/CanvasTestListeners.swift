import Darwin
import Foundation
import Testing

/// A 127.0.0.1 TCP listener that counts accepted connections and records each
/// connection's first request line. It answers nothing and closes each client.
final class TestListener: @unchecked Sendable {
    // Unchecked: `count`, `lines` and `stopped` are only touched under `lock`.
    let port: UInt16
    private let fd: Int32
    private let lock = NSLock()
    private var count = 0
    private var lines: [String] = []
    private var stopped = false

    var connections: Int { lock.withLock { count } }

    /// First request line of each connection, `""` for one that sent nothing in time.
    var requestLines: [String] { lock.withLock { lines } }

    init() throws {
        let bound = try #require(loopbackSocket(SOCK_STREAM))
        fd = bound.fd
        port = bound.port
        Thread { [self] in acceptLoop() }.start()
    }

    /// Second token of each non-empty request line, e.g. `/fetch` from `GET /fetch HTTP/1.1`.
    func paths() -> [String] {
        requestLines.filter { !$0.isEmpty }.compactMap { line in
            line.split(separator: " ").dropFirst().first.map(String.init)
        }
    }

    private func acceptLoop() {
        var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        while !lock.withLock({ stopped }) {
            guard poll(&poller, 1, 100) > 0 else { continue }
            let client = accept(fd, nil, nil)
            if client >= 0 {
                lock.withLock { count += 1 }
                let line = firstLine(of: readRequest(from: client))
                lock.withLock { lines.append(line) }
                close(client)
            }
        }
        close(fd)
    }

    func stop() {
        lock.withLock { stopped = true }
    }
}

/// A 127.0.0.1 UDP listener that counts the datagrams it receives and discards them.
final class TestUDPListener: @unchecked Sendable {
    // Unchecked: `count` and `stopped` are only touched under `lock`.
    let port: UInt16
    private let fd: Int32
    private let lock = NSLock()
    private var count = 0
    private var stopped = false

    var datagrams: Int { lock.withLock { count } }

    init() throws {
        let bound = try #require(loopbackSocket(SOCK_DGRAM))
        fd = bound.fd
        port = bound.port
        Thread { [self] in receiveLoop() }.start()
    }

    private func receiveLoop() {
        var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        var buffer = [UInt8](repeating: 0, count: 2048)
        while !lock.withLock({ stopped }) {
            guard poll(&poller, 1, 100) > 0 else { continue }
            if recv(fd, &buffer, buffer.count, 0) >= 0 {
                lock.withLock { count += 1 }
            }
        }
        close(fd)
    }

    func stop() {
        lock.withLock { stopped = true }
    }
}

/// A socket of `type` bound to 127.0.0.1 on a system-chosen port (listening, if TCP), or nil.
private func loopbackSocket(_ type: Int32) -> (fd: Int32, port: UInt16)? {
    let fd = socket(AF_INET, type, 0)
    guard fd >= 0 else { return nil }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let ready = withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(fd, $0, length) == 0 && (type != SOCK_STREAM || listen(fd, 16) == 0)
                && getsockname(fd, $0, &length) == 0
        }
    }
    guard ready else {
        close(fd)
        return nil
    }
    return (fd, UInt16(bigEndian: address.sin_port))
}

/// Reads from `client` until a newline, 2 KiB or 200 ms, whichever comes first.
private func readRequest(from client: Int32) -> [UInt8] {
    var received: [UInt8] = []
    var buffer = [UInt8](repeating: 0, count: 2048)
    var poller = pollfd(fd: client, events: Int16(POLLIN), revents: 0)
    let deadline = Date().addingTimeInterval(0.2)
    while received.count < 2048, !received.contains(0x0A) {
        let remaining = deadline.timeIntervalSinceNow
        guard remaining > 0, poll(&poller, 1, Int32(remaining * 1000)) > 0 else { break }
        let n = recv(client, &buffer, 2048 - received.count, 0)
        guard n > 0 else { break }
        received += buffer[0..<n]
    }
    return received
}

/// The text of the first line of `bytes`, without its line ending.
private func firstLine(of bytes: [UInt8]) -> String {
    let text = String(decoding: bytes, as: UTF8.self)
    return text.split(maxSplits: 1, omittingEmptySubsequences: false, whereSeparator: { $0.isNewline })
        .first.map(String.init) ?? ""
}
