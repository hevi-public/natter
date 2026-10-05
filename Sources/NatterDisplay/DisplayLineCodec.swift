import Foundation
import NatterProtocol
import Darwin

/// One request over the display socket: the one-time token plus the command.
/// One request per connection (ADR 0018 decision 2's transport): the client
/// connects, sends exactly one line, reads exactly one line, and closes.
public struct DisplaySocketRequest: Codable, Sendable, Equatable {
    public let token: String
    public let command: DisplayCommand

    public init(token: String, command: DisplayCommand) {
        self.token = token
        self.command = command
    }
}

/// The one response to a `DisplaySocketRequest`. Deliberately not
/// `NatterProtocol.DisplayRequest` (the `ServerMessage.display` payload,
/// panel + command — a different type, deliberately named similarly but
/// kept apart, see `DisplaySocketRequest`'s own name): the socket's own
/// success/failure shape only needs an id or a message, and using the
/// wire's own type for both would make a future "let the wire carry more
/// than the socket does" question look like a breaking change to this one
/// instead.
public enum DisplayResponse: Codable, Sendable, Equatable {
    case ok(PanelID)
    case error(String)
}

/// The line-framed codec every socket connection speaks: one JSON value per
/// line, no length prefix, no multiplexing — `DisplaySocketServer` and
/// `DisplaySocketClient` both read and write exactly one line per connection.
/// The raw-fd read/write helpers live here too, so "one line" has one
/// implementation instead of two that could drift.
public enum DisplayLineCodec {
    /// Caps how much a single request/response line may be before the read
    /// gives up (ADR 0018 consequences: "bounded request size … so a stuck
    /// client can't wedge the listener"). Far more than any `DisplayCommand`
    /// needs — it bounds a hostile or buggy write, not a real one.
    public static let maxLineBytes = 64 * 1024

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        try JSONEncoder().encode(value)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from line: Data) throws -> T {
        try JSONDecoder().decode(type, from: line)
    }

    /// Reads bytes from `fd` one at a time until `\n`, EOF, a read
    /// error/timeout (the fd's own `SO_RCVTIMEO`, set by the caller), or
    /// `maxLineBytes` is exceeded. nil for anything but a clean line; the
    /// trailing newline itself is not included in the result.
    public static func readLine(fd: Int32, maxBytes: Int = maxLineBytes) -> Data? {
        var buffer = Data()
        var byte: UInt8 = 0
        while true {
            let n = read(fd, &byte, 1)
            if n <= 0 { return nil }   // EOF, error, or the receive timeout firing
            if byte == 0x0A { return buffer }
            buffer.append(byte)
            if buffer.count > maxBytes { return nil }
        }
    }

    /// Appends the framing `\n` and writes it whole; false on any short
    /// write or error (the caller is about to close the connection either
    /// way, so there is nothing useful to retry).
    @discardableResult
    public static func writeLine(_ data: Data, to fd: Int32) -> Bool {
        var line = data
        line.append(0x0A)
        let wrote = line.withUnsafeBytes { pointer -> Int in
            write(fd, pointer.baseAddress, pointer.count)
        }
        return wrote == line.count
    }
}
