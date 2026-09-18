import Foundation
import NatterAgent
import Testing

/// `LineSplitter` replaced the `var buffer` the stdout readability handler
/// captured (PR 2.2). The behaviour that matters is what the old loop did:
/// stream-json arrives in arbitrary chunks, and a line must be delivered once,
/// whole, in order, however the chunk boundaries fall.
struct LineSplitterTests {
    private func lines(_ chunks: [String]) -> [[String]] {
        let splitter = LineSplitter()
        return chunks.map { chunk in
            splitter.push(Data(chunk.utf8)).map { String(decoding: $0, as: UTF8.self) }
        }
    }

    @Test("a chunk holding one whole line yields it without the newline")
    func oneLine() {
        #expect(lines(["{\"a\":1}\n"]) == [["{\"a\":1}"]])
    }

    @Test("several lines in one chunk come out in order")
    func manyInOneChunk() {
        #expect(lines(["a\nb\nc\n"]) == [["a", "b", "c"]])
    }

    @Test("a line split across chunks is delivered once, when it completes")
    func splitLine() {
        #expect(lines(["{\"a\":", "1}\n"]) == [[], ["{\"a\":1}"]])
    }

    @Test("a trailing partial is kept, not emitted, and prefixes the next chunk")
    func partialKept() {
        #expect(lines(["a\nb", "c\nd"]) == [["a"], ["bc"]])
    }

    @Test("the unterminated tail is readable but is not a line")
    func partialVisible() {
        let splitter = LineSplitter()
        #expect(splitter.push(Data("done\nhalf".utf8)).count == 1)
        #expect(String(decoding: splitter.partial, as: UTF8.self) == "half")
    }

    @Test("an empty line is a line — the parser, not the splitter, ignores it")
    func emptyLine() {
        #expect(lines(["\n\na\n"]) == [["", "", "a"]])
        #expect(ClaudeCLIHarness.parse(line: Data()) == nil)
    }

    @Test("a chunk with no newline yields nothing")
    func noNewline() {
        #expect(lines(["{\"partial\":true}"]) == [[]])
    }

    @Test("multi-byte UTF-8 survives a chunk boundary inside a character")
    func splitScalar() {
        // "é" is two bytes; the handler can hand over one of them.
        var first = Data("caf".utf8)
        first.append(0xC3)
        let splitter = LineSplitter()
        #expect(splitter.push(first).isEmpty)
        var second = Data([0xA9])
        second.append(Data("\n".utf8))
        let completed = splitter.push(second).map { String(decoding: $0, as: UTF8.self) }
        #expect(completed == ["café"])
    }
}
