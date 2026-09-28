import Foundation
import NatterProtocol
import Testing
import Darwin
@testable import NatterDisplay

/// `DisplayLineCodec`'s two halves: the JSON round trip (`encode`/`decode`)
/// and the raw-fd line framing (`readLine`/`writeLine`), the second driven
/// over a real `pipe()` so it exercises the actual `read`/`write` syscalls
/// rather than a stand-in.
struct DisplayLineCodecTests {
    @Test("a DisplaySocketRequest round-trips through encode/decode")
    func requestRoundTrips() throws {
        let request = DisplaySocketRequest(token: "abc123", command: .showDiff(path: "Sources/A.swift"))
        let data = try DisplayLineCodec.encode(request)
        let decoded = try DisplayLineCodec.decode(DisplaySocketRequest.self, from: data)
        #expect(decoded == request)
    }

    /// natter#204 moved the command under `call`; the show form's JSON keeps
    /// the `command` key it always had.
    @Test("a show request written in the pre-present form decodes as a show call")
    func preexistingShowFormDecodes() throws {
        let line = Data(#"{"token":"abc123","command":{"showDiff":{"path":"Sources/A.swift"}}}"#.utf8)
        let decoded = try DisplayLineCodec.decode(DisplaySocketRequest.self, from: line)
        #expect(decoded == DisplaySocketRequest(token: "abc123", call: .show(.showDiff(path: "Sources/A.swift"))))
        let encoded = try JSONSerialization.jsonObject(with: DisplayLineCodec.encode(decoded)) as? [String: Any]
        #expect(encoded?.keys.sorted() == ["command", "token"])
    }

    @Test("a present request round-trips, its script under `present`")
    func presentRequestRoundTrips() throws {
        let request = DisplaySocketRequest(token: "abc123", call: .present(PresentationScript(
            file: "a.swift",
            steps: [PresentationStep(say: "Here.", lines: LineRange(start: 3, end: 9))])))
        let data = try DisplayLineCodec.encode(request)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(object?.keys.sorted() == ["present", "token"])
        #expect(try DisplayLineCodec.decode(DisplaySocketRequest.self, from: data) == request)
    }

    @Test("a request with neither a command nor a presentation does not decode")
    func emptyRequestIsRefused() {
        #expect(throws: DecodingError.self) {
            _ = try DisplayLineCodec.decode(DisplaySocketRequest.self, from: Data(#"{"token":"abc"}"#.utf8))
        }
    }

    @Test("a DisplayResponse round-trips through encode/decode, every case")
    func responseRoundTrips() throws {
        for response: DisplayResponse in [
            .ok(PanelID(rawValue: "p1")), .presented("completed: spoke all 2 steps"),
            .error("display unavailable: x"),
        ] {
            let data = try DisplayLineCodec.encode(response)
            #expect(try DisplayLineCodec.decode(DisplayResponse.self, from: data) == response)
        }
    }

    /// A real pipe, not a fake: `writeLine` appends the framing `\n` and
    /// `readLine` stops at it, leaving the byte out of what it returns.
    @Test("writeLine then readLine over a real pipe returns exactly the payload")
    func lineFramingOverAPipe() throws {
        var fds: [Int32] = [0, 0]
        #expect(pipe(&fds) == 0)
        let (readFD, writeFD) = (fds[0], fds[1])
        defer { close(readFD); close(writeFD) }

        let payload = Data(#"{"hello":"world"}"#.utf8)
        #expect(DisplayLineCodec.writeLine(payload, to: writeFD))
        let received = DisplayLineCodec.readLine(fd: readFD)
        #expect(received == payload)
    }

    @Test("a line over maxBytes is refused rather than returned truncated")
    func oversizedLineIsRefused() throws {
        var fds: [Int32] = [0, 0]
        #expect(pipe(&fds) == 0)
        let (readFD, writeFD) = (fds[0], fds[1])
        defer { close(readFD) }

        let oversized = Data(repeating: 0x41, count: 32)
        #expect(DisplayLineCodec.writeLine(oversized, to: writeFD))
        close(writeFD)   // EOF right after, so readLine does not block forever
        #expect(DisplayLineCodec.readLine(fd: readFD, maxBytes: 8) == nil)
    }
}
