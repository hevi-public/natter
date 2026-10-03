import Foundation
import NatterProtocol
import Testing

/// The helpers every d3 template shares (`DisplayKit/canvas-logic.js`,
/// natter#215), in a bare JavaScriptCore context.
@Suite(.timeLimit(.minutes(1)))
struct CanvasLogicTests {
    static func logic() throws -> KitLogic {
        try KitLogic("canvas-logic.js")
    }

    @Test("oneLine collapses every run of whitespace to one space and trims")
    func oneLine() throws {
        let logic = try Self.logic()
        #expect(try logic.call("natterCanvasLogic.oneLine", "  a \n\t b  ") == "a b")
        #expect(try logic.call("natterCanvasLogic.oneLine", "") == "")
        #expect(try logic.call("natterCanvasLogic.oneLine", "\n\n") == "")
    }

    @Test("truncate cuts by code point, with an ellipsis, and leaves a text at the limit alone")
    func truncate() throws {
        let logic = try Self.logic()
        #expect(try logic.call("natterCanvasLogic.truncate", "abcdef", 4) == "abc\u{2026}")
        #expect(try logic.call("natterCanvasLogic.truncate", "abcd", 4) == "abcd")
        #expect(try logic.call("natterCanvasLogic.truncate", "\u{1F600}\u{1F600}\u{1F600}\u{1F600}", 3) == "\u{1F600}\u{1F600}\u{2026}",
                "a character outside the BMP is one code point, not two")
    }

    @Test("quote is one line, at most 40 code points, in quotation marks")
    func quote() throws {
        let logic = try Self.logic()
        #expect(try logic.call("natterCanvasLogic.quote", "a\nb") == "\"a b\"")
        #expect(try logic.call("natterCanvasLogic.quote", .string(String(repeating: "x", count: 41)))
                    == .string("\"" + String(repeating: "x", count: 39) + "\u{2026}\""))
        #expect(try logic.call("natterCanvasLogic.quote", .string(String(repeating: "x", count: 40)))
                    == .string("\"" + String(repeating: "x", count: 40) + "\""))
    }

    @Test("textWidth is deterministic, grows with the text, counts wide and narrow letters differently and scales with size")
    func textWidth() throws {
        let logic = try Self.logic()
        let width = { (text: String, size: Double) throws -> Double in
            try #require(try logic.call("natterCanvasLogic.textWidth", .string(text), .number(size)).double)
        }
        #expect(try width("", 12) == 0)
        #expect(try width("abc", 12) == width("abc", 12))
        #expect(try width("abcd", 12) > width("abc", 12))
        #expect(try width("MMMM", 12) > width("iiii", 12))
        #expect(try width("\u{65E5}\u{672C}", 12) == 24, "two CJK characters are two ems")
        #expect(try width("abc", 24) >= 2 * width("abc", 12) - 1)
    }

    @Test("isNumber accepts finite numbers only; isAbsent is undefined or null; isObject is not an array")
    func predicates() throws {
        let logic = try Self.logic()
        for (expression, expected) in [
            ("natterCanvasLogic.isNumber(1)", true), ("natterCanvasLogic.isNumber(NaN)", false),
            ("natterCanvasLogic.isNumber(Infinity)", false), ("natterCanvasLogic.isNumber('1')", false),
            ("natterCanvasLogic.isAbsent(undefined)", true), ("natterCanvasLogic.isAbsent(null)", true),
            ("natterCanvasLogic.isAbsent(0)", false), ("natterCanvasLogic.isAbsent('')", false),
            ("natterCanvasLogic.isObject({})", true), ("natterCanvasLogic.isObject([])", false),
            ("natterCanvasLogic.isObject(null)", false), ("natterCanvasLogic.isString('')", true),
        ] {
            #expect(try logic.evaluate(expression) == .bool(expected), "\(expression)")
        }
    }

    @Test("formatNumber keeps eight significant digits, so a sum reads 0.3, and leaves tidy numbers alone")
    func formatNumber() throws {
        let logic = try Self.logic()
        #expect(try logic.call("natterCanvasLogic.formatNumber", 0.30000000000000004) == "0.3")
        #expect(try logic.call("natterCanvasLogic.formatNumber", 12) == "12")
        #expect(try logic.call("natterCanvasLogic.formatNumber", 1234567.891) == "1234567.9")
        #expect(try logic.call("natterCanvasLogic.formatNumber", -2.5) == "-2.5")
        #expect(try logic.call("natterCanvasLogic.formatNumber", 1790985600000) == "1790985600000")
    }

    @Test("clamp and round1")
    func numbers() throws {
        let logic = try Self.logic()
        #expect(try logic.call("natterCanvasLogic.clamp", 5, 0, 3) == 3)
        #expect(try logic.call("natterCanvasLogic.clamp", -5, 0, 3) == 0)
        #expect(try logic.call("natterCanvasLogic.clamp", 2, 0, 3) == 2)
        #expect(try logic.call("natterCanvasLogic.round1", 1.26) == 1.3)
        #expect(try logic.call("natterCanvasLogic.round1", 100) == 100)
    }
}
