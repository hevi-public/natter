import Foundation

/// One JSON value per line, encoded the way `NatterProtocol.WireCodec` encodes
/// the wire (`secondsSince1970`, slashes unescaped, keys in declaration order)
/// so a frontend needs one decoder dialect for both.
public struct HostCodec: Sendable {
    public static let json = HostCodec()

    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init() {
        encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.withoutEscapingSlashes]
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
    }

    /// `message` as one line, newline included. Synthesized Codable never
    /// emits a raw newline (strings escape it), so the line is the frame.
    public func line(_ message: HostMessage) throws -> Data {
        var data = try encoder.encode(message)
        data.append(0x0A)
        return data
    }

    public func line(_ command: HostCommand) throws -> Data {
        var data = try encoder.encode(command)
        data.append(0x0A)
        return data
    }

    public func decodeCommand(_ line: Data) throws -> HostCommand {
        try decoder.decode(HostCommand.self, from: line)
    }

    public func decodeMessage(_ line: Data) throws -> HostMessage {
        try decoder.decode(HostMessage.self, from: line)
    }
}
