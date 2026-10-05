import Foundation
import NatterProtocol
import Testing

/// `LineRange` and `DisplayCommand.showDiff`'s `lines` (natter#204,
/// 2026-09-28). The range is agent-written text, so its parser is strict and
/// its decoder refuses what the parser would; the command's wire form without
/// `lines` is the one natter#202 pinned, unchanged.
struct LineRangeParseTests {
    @Test("a single line and a range parse; the description gives the same text back",
          arguments: [("12", 12, 12), ("12-18", 12, 18), ("1", 1, 1), ("7-7", 7, 7)])
    func validForms(_ sample: (String, Int, Int)) throws {
        let range = try #require(LineRange(parsing: sample.0))
        #expect(range.start == sample.1)
        #expect(range.end == sample.2)
        #expect(range.description == (sample.1 == sample.2 ? "\(sample.1)" : sample.0))
    }

    @Test("anything but digits, one optional dash and more digits is refused",
          arguments: [
              "", "0", "0-3", "18-12", "12-", "-12", "12--18", "12-18-20", " 12", "12 ",
              "12 - 18", "+12", "1e3", "12,18", "twelve", "１２", "99999999999999999999",
          ])
    func invalidForms(_ text: String) {
        #expect(LineRange(parsing: text) == nil)
    }

    @Test("contains is inclusive at both ends")
    func containsIsInclusive() throws {
        let range = try #require(LineRange(start: 3, end: 5))
        #expect(!range.contains(2))
        #expect(range.contains(3))
        #expect(range.contains(5))
        #expect(!range.contains(6))
    }
}

struct DisplayCommandLinesCodableTests {
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    @Test("a showDiff with lines encodes its range under `lines`, next to `path`")
    func encodesLines() throws {
        let message = ServerMessage.display(
            .changes, .showDiff(path: "Sources/A.swift", lines: LineRange(start: 12, end: 18)))
        let json = String(decoding: try Self.encoder.encode(message), as: UTF8.self)
        #expect(json == #"{"display":{"_0":"changes","_1":{"showDiff":{"lines":{"end":18,"start":12},"path":"Sources/A.swift"}}}}"#)
        #expect(try JSONDecoder().decode(ServerMessage.self, from: Data(json.utf8)) == message)
    }

    /// The form every message had before natter#204, and still has when no
    /// range is given: no `lines` key at all.
    @Test("a showDiff without lines encodes exactly as before, and an old message decodes with lines nil")
    func absentLinesIsBackwardCompatible() throws {
        let command = DisplayCommand.showDiff(path: "a.swift")
        let json = String(decoding: try Self.encoder.encode(command), as: UTF8.self)
        #expect(json == #"{"showDiff":{"path":"a.swift"}}"#)
        let decoded = try JSONDecoder().decode(
            DisplayCommand.self, from: Data(#"{"showDiff":{"path":"a.swift"}}"#.utf8))
        #expect(decoded == .showDiff(path: "a.swift", lines: nil))
    }

    @Test("a range the parser would refuse is refused by the decoder too",
          arguments: [#"{"start":0,"end":3}"#, #"{"start":9,"end":4}"#, #"{"start":-1,"end":-1}"#])
    func invalidRangeDoesNotDecode(_ json: String) {
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(LineRange.self, from: Data(json.utf8))
        }
    }
}
