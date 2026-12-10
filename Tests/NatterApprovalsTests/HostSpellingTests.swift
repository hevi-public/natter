import Foundation
import NatterProtocol
import Testing
@testable import NatterApprovals

/// Pins how an approval names the host a call reaches. `URL.host` undoes a
/// host's percent-escapes and does not put the result into `xn--` form (macOS
/// 27.0.1 / Swift 6.4, verified 2026-10-09 in natter#188 and 2026-10-10 here),
/// so `https://%D0%B0pple.com/` used to be announced as "fetch аpple.com" with
/// a Cyrillic а, which reads and sounds exactly like apple.com. A host that is
/// not a name or an address is now named as the URL wrote it, in visible ASCII.
struct HostSpellingTests {
    /// A URL whose host decodes to something other than a name, and the
    /// escaped form the approval must say instead.
    struct Case: Sendable, CustomTestStringConvertible {
        let url: String
        let written: String
        var testDescription: String { url }
    }

    static let escaped: [Case] = [
        // Cyrillic а (U+0430): looks and sounds like apple.com.
        Case(url: "https://%D0%B0pple.com/", written: "%D0%B0pple.com"),
        // A line break: the second line reads as a host of its own.
        Case(url: "https://apple.com%0Aevil.com/", written: "apple.com%0Aevil.com"),
        // A slash: reads as evil.com's path when it is all one host.
        Case(url: "https://evil.com%2Fapple.com/x", written: "evil.com%2Fapple.com"),
        // A right-to-left override: "moc.elppa" displays as apple.com.
        Case(url: "https://%E2%80%AEmoc.elppa/", written: "%E2%80%AEmoc.elppa"),
        // Userinfo and port around it change nothing.
        Case(url: "https://user@%D0%B0pple.com:443/", written: "%D0%B0pple.com"),
    ]

    private static func json(_ object: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
    }

    /// The three ways a URL reaches an announcement: as the whole argument
    /// (WebFetch's object and anchor), as an MCP field's value
    /// (`StructuredOperand` and the reach clause), and inside a command (the
    /// reach clause alone).
    private static func asks(for url: String) throws -> [PermissionAsk] {
        [
            try makeAsk(tool: "WebFetch", inputJSON: try json(["url": url])),
            try makeAsk(tool: "mcp__fetch__get", inputJSON: try json(["url": url])),
            try makeAsk(tool: "Bash", inputJSON: try json(["command": "curl \(url)"])),
        ]
    }

    @Test("an approval names an escaped host as the URL wrote it, never decoded", .tags(.security),
          arguments: escaped)
    func escapedHostIsNamedAsWritten(_ row: Case) throws {
        for ask in try Self.asks(for: row.url) {
            for line in [ask.spokenAnnouncement, ask.writtenDescription] {
                #expect(line.contains(row.written), "\(ask.toolName): missing '\(row.written)' in: \(line)")
                let stray = line.unicodeScalars.filter { !(0x20...0x7E).contains($0.value) }
                #expect(stray.isEmpty, "\(ask.toolName): \(stray.map { String($0.value, radix: 16) }) in: \(line.debugDescription)")
            }
        }
    }

    @Test("an escaped host keeps the fetch's anchor and the reach clause", .tags(.security))
    func escapedHostIsNeverDropped() throws {
        // Presence, not just absence: refusing the decoded host must not
        // empty it, or percent-encoding a host would drop the anchor of a
        // fetch (`INV-S46-anchor-unconditional`) and the "from" clause of a
        // command (`INV-S46-clause-undisarmable`).
        let fetch = try makeAsk(tool: "WebFetch", inputJSON: try Self.json(["url": "https://%65vil.co%0A/x"]))
        #expect(fetch.spokenAnchor == "%65vil.co%0A")
        let clone = try makeAsk(tool: "Bash", inputJSON: try Self.json(["command": "git clone https://%D0%B0pple.com/x"]))
        #expect(clone.spokenAnnouncement.contains("from %D0%B0pple.com"), "\(clone.spokenAnnouncement)")
        let mcp = try makeAsk(tool: "mcp__fetch__get", inputJSON: try Self.json(["url": "https://%D0%B0pple.com/"]))
        // A value that is not a speakable word gives its field name only, and
        // the reach clause carries the host.
        #expect(mcp.spokenAnnouncement == "The agent wants to use Fetch to get: with url, from %D0%B0pple.com. Allow it?")
    }

    @Test("a host written in look-alike or invisible characters is named in visible ASCII", .tags(.security))
    func literalHostIsEscaped() throws {
        // A literal override makes `URL(string:)` return nil, and the old
        // fallback handed back the raw text, override and all.
        let fetch = try makeAsk(tool: "WebFetch", inputJSON: try Self.json(["url": "https://\u{202E}moc.elppa/"]))
        #expect(fetch.spokenAnnouncement == "The agent wants to fetch %E2%80%AEmoc.elppa. Allow it?")
        // A literal Cyrillic host in a command: the reach clause names it
        // escaped, so the clause is now spoken where the command's own words
        // used to stand for it. The command words themselves still carry the
        // literal letter (`speakableCommand`, not changed here).
        let curl = try makeAsk(tool: "Bash", inputJSON: try Self.json(["command": "curl https://\u{430}pple.com/"]))
        #expect(curl.spokenAnnouncement.contains("from %D0%B0pple.com"), "\(curl.spokenAnnouncement)")
    }

    @Test("a fetch names the whole of its host, not the part before a separator", .tags(.security),
          arguments: [
              // `URL` does not parse these at all.
              ("https://apple.com\nevil.com/", "apple.com%0Aevil.com"),
              ("https://apple.com evil.com/", "apple.com%20evil.com"),
              ("https://apple.com\tevil.com/", "apple.com%09evil.com"),
              // `URL` parses these into one host that is not a name.
              ("https://apple.com;evil.com/", "apple.com;evil.com"),
              ("https://apple.com&evil.com/", "apple.com&evil.com"),
              ("https://apple.com'evil.com/", "apple.com'evil.com"),
              // An IPv6 zone: the brackets are kept whole, not cut at a colon.
              ("https://[fe80::1%25en0]:80/", "[fe80::1%25en0]"),
          ])
    func fetchHostIsWhole(_ url: String, _ written: String) throws {
        // The whole argument is the URL, so the shell separators that end a
        // host inside a command do not end it here. Cutting there named
        // `https://apple.com\nevil.com/` as a plain "apple.com".
        let fetch = try makeAsk(tool: "WebFetch", inputJSON: try Self.json(["url": url]))
        #expect(fetch.spokenAnnouncement == "The agent wants to fetch \(written). Allow it?")
    }

    @Test("an argument that is not a URL is cut once, after it is escaped")
    func fallbackKeepsItsEllipsis() {
        let text = "fetch the docs about \u{430} " + String(repeating: "x", count: 50)
        let named = PermissionAsk.host(text)
        #expect(named.hasSuffix("x…"), "\(named)")
        #expect(named.contains("%D0%B0"), "\(named)")
    }

    @Test("a host that is a name or an address is named as before",
          arguments: [
              ("https://api.github.com/repos/x/y", "api.github.com"),
              ("https://APPLE.com/", "APPLE.com"),
              ("https://my_host-1.example.org:8443/", "my_host-1.example.org"),
              ("https://1.2.3.4/", "1.2.3.4"),
              ("https://[::1]:8080/", "::1"),
              // Written in Unicode, `URL` puts it into xn-- form, which is ASCII.
              ("https://\u{430}pple.com/", "xn--pple-43d.com"),
              // An escape that decodes to a plain name names that name: what
              // is fetched is apple.com. Allowed by the rule, on purpose.
              ("https://%61pple.com/", "apple.com"),
          ])
    func plainHostIsUnchanged(_ url: String, _ want: String) {
        #expect(PermissionAsk.host(url) == want)
    }
}
