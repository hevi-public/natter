import Testing
@testable import NatterDisplay

/// `DisplayToken` is the whole authorization boundary for the display
/// socket (ADR 0018 decision 2): anyone who can guess or read the token can
/// make the app show something. `.security`-tagged (CONVENTIONS.md §6).
@Suite(.tags(.security))
struct DisplayTokenTests {
    @Test("a fresh token is 128 bits of hex, and two tokens are not the same")
    func freshTokenShape() {
        let a = DisplayToken()
        let b = DisplayToken()
        #expect(a.rawValue.count == 32)
        #expect(a.rawValue.allSatisfy { $0.isHexDigit })
        #expect(a.rawValue != b.rawValue)
    }

    @Test("a token matches its own exact string")
    func matchesItself() {
        let token = DisplayToken()
        #expect(token.matches(token.rawValue))
    }

    @Test("a token does not match a different string of the same length")
    func rejectsWrongSameLength() {
        let token = DisplayToken(rawValue: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        #expect(!token.matches("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"))
    }

    @Test("a token does not match a shorter or longer string")
    func rejectsWrongLength() {
        let token = DisplayToken(rawValue: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        #expect(!token.matches("aaaa"))
        #expect(!token.matches(token.rawValue + "a"))
    }

    @Test("an empty candidate never matches a non-empty token")
    func rejectsEmpty() {
        let token = DisplayToken()
        #expect(!token.matches(""))
    }
}
