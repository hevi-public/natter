import Foundation
import Testing
@testable import NatterAgent

/// The stream-json `user` line `ClaudeCLIHarness.send` writes (natter#211):
/// natter's notes as their own text blocks, each ending in a newline because
/// the model reads consecutive blocks joined with nothing between, ahead of
/// the user's words, which are always the last block, unchanged. Both were
/// probed against CLI 2.1.277 on 2026-10-03.
struct UserMessageEncodingTests {
    private func line(_ text: String, notes: [String]) throws -> String {
        String(decoding: try #require(ClaudeCLIHarness.userMessageLine(text, notes: notes)), as: UTF8.self)
    }

    @Test("a turn with a note is two text blocks: the note first, ending in a newline, then the user's words unchanged")
    func noteThenWords() throws {
        let golden = #"{"message":{"content":[{"text":"[natter: the user interrupted your presentation during step 2 of 4, while the user was hearing: \"Then its caller.\". Steps 3–4 were not spoken.]\n","type":"text"},{"text":"what was I looking at?","type":"text"}],"role":"user"},"type":"user"}"#
        #expect(try line("what was I looking at?", notes: [
            #"[natter: the user interrupted your presentation during step 2 of 4, while the user was hearing: "Then its caller.". Steps 3–4 were not spoken.]"#,
        ]) == golden)
    }

    @Test("a turn with no note is the one text block it has always been")
    func wordsAlone() throws {
        #expect(try line("hello there", notes: [])
            == #"{"message":{"content":[{"text":"hello there","type":"text"}],"role":"user"},"type":"user"}"#)
    }
}
