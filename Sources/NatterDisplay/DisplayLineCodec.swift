import Foundation
import NatterProtocol
import Darwin

/// What one socket request asks the app to do (natter#204): show something
/// (`show_diff` or `show` — one `DisplayCommand`, answered at once) or run a
/// presentation (`present` — answered when the narration ends).
///
/// `panel` (natter#206 phase B, 2026-10-03) is the canvas panel a `show`
/// names; nil for `show_diff`, and for a `show` that wants a fresh panel,
/// which the socket server mints.
public enum DisplaySocketCall: Sendable, Equatable {
    case show(DisplayCommand, panel: PanelID? = nil)
    case present(PresentationScript)
}

/// One request over the display socket: the one-time token plus the call.
/// One request per connection (ADR 0018 decision 2's transport): the client
/// connects, sends exactly one line, reads exactly one line, and closes.
///
/// A `show` call encodes exactly as the request did before natter#204 —
/// `{"token":…,"command":…}` — and a `present` call puts its script under
/// `"present"` instead of `"command"`. The helper and the app ship together,
/// so this is not a compatibility promise to anyone else; it keeps the
/// phase-A request fixture (`DisplayLineCodecTests`) meaning what it did.
public struct DisplaySocketRequest: Codable, Sendable, Equatable {
    public let token: String
    public let call: DisplaySocketCall

    public init(token: String, call: DisplaySocketCall) {
        self.token = token
        self.call = call
    }

    public init(token: String, command: DisplayCommand) {
        self.init(token: token, call: .show(command))
    }

    private enum CodingKeys: String, CodingKey { case token, command, panel, present }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        token = try container.decode(String.self, forKey: .token)
        if let command = try container.decodeIfPresent(DisplayCommand.self, forKey: .command) {
            call = .show(command, panel: try container.decodeIfPresent(PanelID.self, forKey: .panel))
        } else if let script = try container.decodeIfPresent(PresentationScript.self, forKey: .present) {
            call = .present(script)
        } else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: container.codingPath,
                debugDescription: "a display request needs `command` or `present`"))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(token, forKey: .token)
        switch call {
        case .show(let command, let panel):
            try container.encode(command, forKey: .command)
            try container.encodeIfPresent(panel, forKey: .panel)
        case .present(let script): try container.encode(script, forKey: .present)
        }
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
///
/// `presented` (natter#204) is a finished presentation's result sentence —
/// "completed: spoke all 3 steps" or "stopped during step 2 of 3 (…)". A
/// stopped presentation is not an error: the agent is told how far it got.
public enum DisplayResponse: Codable, Sendable, Equatable {
    case ok(PanelID)
    case presented(String)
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
    /// client can't wedge the listener"). 64 KiB until natter#206 phase B
    /// (2026-10-03), which raised it to 256 KiB for a canvas `show`: its data
    /// is capped at `DisplayLimits.maxShowDataBytes` (240 KiB), and the rest
    /// of the line (token, template, panel, title) fits in what is left
    /// (ADR 0019 item 8).
    public static let maxLineBytes = 256 * 1024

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
