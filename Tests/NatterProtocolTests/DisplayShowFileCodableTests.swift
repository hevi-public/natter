import Foundation
import NatterProtocol
import Testing

/// `DisplayCommand.showFile` and `.step` (natter#205, 2026-10-03): pinned
/// wire forms, like `DisplayShowCodableTests` for `show`.
struct DisplayShowFileCodableTests {
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    static let cases: [(DisplayCommand, String)] = [
        (.showFile(path: "Sources/a.swift", lines: LineRange(start: 3, end: 9)),
         #"{"showFile":{"lines":{"end":9,"start":3},"path":"Sources/a.swift"}}"#),
        (.showFile(path: "a.swift"), #"{"showFile":{"path":"a.swift"}}"#),
        (.step(panel: PanelID(rawValue: "src"), focus: .object(["lines": .string("12-18")])),
         #"{"step":{"focus":{"lines":"12-18"},"panel":"src"}}"#),
        (.step(panel: PanelID(rawValue: "graph"), focus: .object([:])), #"{"step":{"focus":{},"panel":"graph"}}"#),
    ]

    @Test("showFile and step encode to their pinned JSON and round-trip", arguments: 0..<cases.count)
    func pinnedForms(_ index: Int) throws {
        let (command, json) = Self.cases[index]
        #expect(String(decoding: try Self.encoder.encode(command), as: UTF8.self) == json)
        #expect(try JSONDecoder().decode(DisplayCommand.self, from: Data(json.utf8)) == command)
    }

    @Test("a showFile inside ServerMessage.display carries its panel beside it")
    func insideServerMessage() throws {
        let message = ServerMessage.display(PanelID(rawValue: "src"), .showFile(path: "a.swift"))
        let json = String(decoding: try Self.encoder.encode(message), as: UTF8.self)
        #expect(json == #"{"display":{"_0":"src","_1":{"showFile":{"path":"a.swift"}}}}"#)
        #expect(try JSONDecoder().decode(ServerMessage.self, from: Data(json.utf8)) == message)
    }

    @Test("an invalid range in a showFile does not decode")
    func invalidRangeDoesNotDecode() {
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(
                DisplayCommand.self, from: Data(#"{"showFile":{"path":"a","lines":{"start":5,"end":2}}}"#.utf8))
        }
    }
}
