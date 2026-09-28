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

    @Test("a DisplayResponse round-trips through encode/decode, both cases")
    func responseRoundTrips() throws {
        for response: DisplayResponse in [.ok(PanelID(rawValue: "p1")), .error("display unavailable: x")] {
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
