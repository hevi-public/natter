import Foundation
import Testing
@testable import NatterApp

/// Which links in an assistant reply may be clicked (natter#188). A reply is text
/// the agent wrote, and the agent can be steered by what it read, so what a link
/// may do has to be pinned. These guard link honesty, which #188 asks for; they are
/// not `.security` tests, a tag CONVENTIONS section 6 keeps for the approval path,
/// restriction arguments, the audio lease and decision identity. They read the
/// `AttributedString`s the bubble's `Text` is given, not what the parser said.
struct ReplyLinkSchemeTests {
    /// Destinations that must never be clickable: other schemes, the same ones
    /// written to slip past a check on the text, paths, and URLs with nothing to
    /// open.
    static let refused = [
        "javascript:alert(1)",
        "JAVASCRIPT:alert(1)",
        "&#106;avascript:alert(1)",
        "jav&#x61;script:alert(1)",
        "vbscript:msgbox(1)",
        "data:text/html;base64,PHNjcmlwdD4=",
        "file:///etc/passwd",
        "FILE:///etc/passwd",
        "ftp://example.com/pub",
        "ssh://git@example.com/x.git",
        "tel:+15551234567",
        "sms:+15551234567",
        "x-apple.systempreferences:com.apple.preference.security",
        "natter://show/secret",
        "itms-services://?action=download-manifest&url=https://evil.example/x.plist",
        "/Users/hevi/Projects/natter/Sources/NatterApp/README.md",
        "Sources/NatterApp/README.md",
        "../escape.md",
        "#anchor",
        "//example.com/protocol-relative",
        "https://",
        "https:///no-host",
        "http:no-host.example",
        "mailto:",
        "mailto:no-at-sign",
        "mailto:@example.com",
        "mailto:ann@",
        // A domain outside ASCII that is more than a host (a mailto's path is read
        // decoded, so %2F, %3A and %3F are a slash, a colon and a question mark
        // there) cannot be shown whole in ASCII, so it is no address.
        "mailto:x@ex%D0%B0mple.com%2Fevil.example",
        "mailto:x@ex%D0%B0mple.com%3A8080",
        "mailto:x@ex%D0%B0mple.com%3Fcc=1",
        // A web host written with percent-escapes. URL.host hands it back decoded: the
        // first as a Cyrillic host that reads like apple.com and that no xn-- rule sees,
        // then a line break, a slash, a bidirectional override, a space and a colon in it.
        "https://%D0%B0pple.com/",
        "https://apple.com%0A%0A%0A.evil.example/",
        "https://apple.com%2F.evil.example/",
        "https://apple.com%E2%80%AE.evil.example/",
        "http://apple.com%20.evil.example/",
        "https://apple.com%3A8080.evil.example/",
    ]

    @Test("a link to anything but http, https or mailto is not clickable, and its label stays as plain text", arguments: refused)
    func refusedDestination(destination: String) {
        let reply = "see [the thing](\(destination)) now"
        #expect(ReplyReading.links(reply).isEmpty, "\(destination)")
        #expect(ReplyReading.shown(reply) == "see the thing now", "\(destination)")
    }

    @Test("http, https and mailto links are clickable, whatever the case of the scheme")
    func allowedDestination() {
        let links = ReplyReading.links("[a](http://example.com/a) [b](HTTPS://Example.com/b) [c](mailto:ann@example.com)")
        #expect(links.map(\.url.absoluteString) == ["http://example.com/a", "HTTPS://Example.com/b", "mailto:ann@example.com"])
    }

    @Test("hosts as they are written in practice stay clickable: a port, an address, an underscore, punycode, a trailing dot, userinfo")
    func ordinaryHosts() {
        let destinations = [
            "http://localhost:3000/",
            "http://127.0.0.1:8080/x",
            "http://[::1]:8080/",
            "http://[2001:db8::1]/",
            "https://my_bucket.s3.example.com/",
            "https://xn--pple-43d.com/",
            "https://\u{0430}pple.com/",
            "https://EXAMPLE.com./",
            "https://user:pw@example.com:8443/path?q=1#f",
        ]
        for destination in destinations {
            let links = ReplyReading.links("[x](\(destination))")
            #expect(links.count == 1, "\(destination)")
        }
    }

    @Test("a bare URL with a percent-escape in its host is text, not a link")
    func bareUrlWithEscapedHost() {
        let reply = "see https://%D0%B0pple.com/ and https://apple.com%0A.evil.example/ now"
        #expect(ReplyReading.links(reply).isEmpty)
        #expect(ReplyReading.shown(reply) == reply)
    }

    @Test("a bare URL of another scheme is text, not a link")
    func bareUrlOfAnotherScheme() {
        let reply = "mirror: ftp://example.com/pub and ssh://git@example.com/x.git and file:///etc/hosts"
        for link in ReplyReading.links(reply) {
            #expect(["http", "https", "mailto"].contains(link.url.scheme?.lowercased() ?? ""), "\(link.url)")
        }
        #expect(ReplyReading.shown(reply) == reply)
    }

    @Test("an image is its alt text and nothing clickable")
    func imageIsAltText() {
        #expect(ReplyReading.links("![diagram](https://example.com/d.png)").isEmpty)
        #expect(ReplyReading.shown("![diagram](https://example.com/d.png)") == "diagram")
    }

    @Test("an image inside a link leaves the link to the link's destination only")
    func imageInsideLink() {
        let links = ReplyReading.links("[![badge](https://img.example/b.svg)](https://ci.example/run)")
        #expect(links == [ShownLink(label: "badge", url: URL(string: "https://ci.example/run")!, note: "ci.example")])
    }

    @Test("raw HTML is shown as written and never becomes a link")
    func htmlIsText() {
        let reply = #"<a href="javascript:alert(1)">click</a> or <a href="https://evil.example">https://good.example</a>"#
        #expect(ReplyReading.shown(reply) == reply)
        #expect(ReplyReading.links(reply).map(\.url.absoluteString) == ["https://good.example"])
    }

    @Test("a reference-style link to a refused scheme is no link, and the reply is shown as written")
    func referenceStyleLink() {
        let reply = "[label][ref]\n\n[ref]: javascript:alert(1)"
        #expect(ReplyReading.links(reply).isEmpty)
        #expect(ReplyReading.shown(reply) == reply)
    }

    @Test("no link survives from a corpus of hostile and random replies except http, https and mailto")
    func nothingElseSurvives() {
        var generator = SeededGenerator(seed: 188)
        var pieces: [String] = Self.refused.map { "[x](\($0))" }
        pieces += Self.refused.map { "<\($0)>" }
        pieces += Self.refused.map { "![i](\($0))" }
        pieces += ["[ok](https://example.com)", "https://example.com/bare", "a@b.example", "](", "[", ")", "\n", " ", "```", "<a href=\"", "\">"]
        for _ in 0..<1500 {
            var reply = ""
            for _ in 0..<Int.random(in: 1...12, using: &generator) {
                reply += pieces.randomElement(using: &generator) ?? ""
            }
            for link in ReplyReading.links(reply) {
                #expect(["http", "https", "mailto"].contains(link.url.scheme?.lowercased() ?? ""), "\(link.url) from \(reply.debugDescription)")
            }
        }
    }
}

/// What a reply shows beside a link so its label cannot mislead about where it
/// goes (natter#188, the issue's explicit requirement): the label is left alone
/// only when it is the one word that names the destination's host, and a label
/// that reads like another address never is. These guard link honesty (see
/// `ReplyLinkSchemeTests` on why they are not `.security`).
struct ReplyLinkHostNoteTests {
    /// (label, destination, the note shown after the label; nil for none)
    static let cases: [(String, String, String?)] = [
        // The label already says where the link goes.
        ("https://github.com/hevi-public/natter/issues/188", "https://github.com/hevi-public/natter/issues/188", nil),
        ("github.com", "https://github.com/hevi-public/natter", nil),
        ("https://example.com/a", "https://example.com/b", nil),
        ("Example.COM", "https://www.example.com./x", nil),
        ("www.example.com", "https://example.com/", nil),
        ("example.com:8443", "https://example.com:8443/", nil),
        ("localhost", "http://localhost:3000/", nil),
        ("alice@example.com", "mailto:alice@example.com", nil),
        ("mailto:Alice@Example.com", "mailto:alice@example.com", nil),
        // Prose says nothing about the host, even when it names the brand.
        ("the issue", "https://github.com/hevi-public/natter/issues/188", "github.com"),
        ("Apple Support", "https://apple.com/support", "apple.com"),
        ("click here", "https://example.com", "example.com"),
        ("exam ple.com", "https://example.com", "example.com"),
        ("mail me", "mailto:ann@example.com", "ann@example.com"),
        // More than an address, though it begins with one. A URL may carry spaces in
        // its path, so such a label parses to the host: it is the label's words that
        // say it is more than the address.
        ("example.com/a b", "https://example.com/c", "example.com"),
        ("github.com/x apple.com", "https://github.com/y", "github.com"),
        // A label that reads like an address, to a different one: the phishing case.
        ("https://apple.com/support", "https://evil.example/login", "evil.example"),
        ("apple.com", "https://apple.com.evil.example/", "apple.com.evil.example"),
        ("https://apple.com", "https://apple.com@evil.example/", "evil.example"),
        ("apple.com", "https://evil.example/apple.com", "evil.example"),
        ("github.com/hevi-public/natter", "https://evil.example/hevi-public/natter", "evil.example"),
        ("apple.com.evil.example", "https://evil.example/", "evil.example"),
        ("example.com", "https://badexample.com/", "badexample.com"),
        ("example.com", "https://example.com.cn/", "example.com.cn"),
        ("example.com", "https://login.example.com/", "login.example.com"),
        ("see https://github.com/x for more", "https://evil.example/y", "evil.example"),
        ("bob@example.com", "mailto:ann@example.com", "ann@example.com"),
        // A host written outside ASCII always shows its ASCII form, so a name
        // that looks like one the reader knows is told apart from it.
        ("\u{0430}pple.com", "https://\u{0430}pple.com/", "xn--pple-43d.com"),
        ("\u{4F8B}\u{3048}.jp", "https://\u{4F8B}\u{3048}.jp/", "xn--r8jz45g.jp"),
        // A mail address outside ASCII shows its ASCII form too: the domain as xn--
        // labels, a local part percent-encoded as the URL writes it. (Foundation
        // gives a mailto's path decoded, so the xn-- test of a web host never saw
        // these.) A Cyrillic "a" is U+0430.
        ("x@ex\u{0430}mple.com", "mailto:x@ex\u{0430}mple.com", "x@xn--exmple-4nf.com"),
        ("x@example.com", "mailto:x@ex\u{0430}mple.com", "x@xn--exmple-4nf.com"),
        ("admin@example.com", "mailto:\u{0430}dmin@example.com", "%D0%B0dmin@example.com"),
        ("x@xn--exmple-4nf.com", "mailto:x@xn--exmple-4nf.com", "x@xn--exmple-4nf.com"),
        // An ASCII domain is shown as it is, a slash and all.
        ("a@b.com", "mailto:a@b.com%2Fevil.example", "a@b.com/evil.example"),
        // Only visible ASCII (U+0021 to U+007E) is shown as it is. A line break, or a run
        // of spaces, wraps into lines of nothing and pushes the end of an address out of
        // view (rendered 2026-10-09: 2,000 spaces put the end about fourteen lines
        // down), so any other character is written %XX, as one outside ASCII is. These
        // pin a line break in each half, the controls at the bottom, the characters
        // just outside the range (the space, DEL) and its two ends (! and ~).
        ("support", "mailto:x@apple.com%0A%0A%0A.evil.example", "x@apple.com%0A%0A%0A.evil.example"),
        ("support", "mailto:x%0D%0A@apple.com", "x%0D%0A@apple.com"),
        ("support", "mailto:x@apple.com%00%1F", "x@apple.com%00%1F"),
        ("support", "mailto:x@apple.com%20%20%20.evil.example", "x@apple.com%20%20%20.evil.example"),
        ("support", "mailto:x%7F@apple.com", "x%7F@apple.com"),
        ("support", "mailto:a!b~c@apple.com", "a!b~c@apple.com"),
        // A mail link that pre-fills anything shows it, by name, even when the label is
        // its address: a hidden bcc, cc or body is no more honest than a hidden host.
        ("mailto:a@b.com", "mailto:a@b.com?bcc=evil@x.com", "a@b.com, +bcc"),
        ("mail me", "mailto:a@b.com?subject=Hi%20there&body=Hello&cc=c@d.com", "a@b.com, +subject, +body, +cc"),
        ("a@b.com", "mailto:a@b.com?BCC=x&bcc=y", "a@b.com, +bcc"),
        ("a@b.com", "mailto:a@b.com?bcc", "a@b.com, +bcc"),
        ("a@b.com", "mailto:a@b.com?x%0Ay=1&%E2%80%AEz=2&averyveryverylongparametername=3", "a@b.com, +?"),
        ("a@b.com", "mailto:a@b.com?a=1&b=1&c=1&d=1&e=1", "a@b.com, +a, +b, +c, +d, +…"),
        ("a@b.com", "mailto:a@b.com?", nil),
        // Format characters (Unicode Cf) in a label that names an address.
        ("exa\u{200B}mple.com", "https://example.com", "example.com"),
        ("example.com\u{202E}", "https://example.com", "example.com"),
    ]

    @Test("a link's note names the destination's host unless the label is that host", arguments: cases)
    func note(label: String, destination: String, expected: String?) throws {
        let url = try #require(URL(string: destination))
        #expect(ReplyLink.destinationNote(for: url, label: label) == expected, "[\(label)](\(destination))")
    }

    @Test("a link's label is clickable and its note, set after it, is not")
    func noteIsNotPartOfTheLink() throws {
        let runs = ReplyReading.textRuns("see [the issue](https://github.com/hevi-public/natter/issues/188) now")
        let issue = try #require(URL(string: "https://github.com/hevi-public/natter/issues/188"))
        #expect(runs == [
            ShownRun(text: "see ", link: nil, intent: nil, isSecondary: false),
            ShownRun(text: "the issue", link: issue, intent: nil, isSecondary: false),
            ShownRun(text: " (github.com)", link: nil, intent: nil, isSecondary: true),
            ShownRun(text: " now", link: nil, intent: nil, isSecondary: false),
        ])
    }

    @Test("a bare URL is a link shown as written, with no note")
    func bareUrl() throws {
        let reply = "see https://github.com/hevi-public/natter/issues/188 for details"
        #expect(ReplyReading.shown(reply) == reply)
        let links = ReplyReading.links(reply)
        #expect(links == [ShownLink(label: "https://github.com/hevi-public/natter/issues/188", url: try #require(URL(string: "https://github.com/hevi-public/natter/issues/188")), note: nil)])
    }

    @Test("a Markdown link whose label is its own URL, or the same host, is shown as it is")
    func labelIsTheUrl() {
        #expect(ReplyReading.shown("[https://example.com/a](https://example.com/a)") == "https://example.com/a")
        #expect(ReplyReading.shown("[https://example.com/a](https://example.com/b)") == "https://example.com/a")
        #expect(ReplyReading.shown("[example.com](https://example.com/page)") == "example.com")
    }

    @Test("a label that reads like a URL but goes elsewhere shows the real host")
    func lookAlikeLabelShowsTheRealHost() throws {
        let links = ReplyReading.links("[https://apple.com/support](https://evil.example/login)")
        #expect(links == [ShownLink(label: "https://apple.com/support", url: try #require(URL(string: "https://evil.example/login")), note: "evil.example")])
        #expect(ReplyReading.shown("[https://apple.com/support](https://evil.example/login)") == "https://apple.com/support (evil.example)")
    }

    @Test("a mail link shows its address unless the label is that address")
    func mailNote() {
        #expect(ReplyReading.links("[mail me](mailto:ann@example.com)").map(\.note) == ["ann@example.com"])
        #expect(ReplyReading.links("[ann@example.com](mailto:ann@example.com)").map(\.note) == [nil])
        #expect(ReplyReading.links("write to ann@example.com").map(\.note) == [nil])
        #expect(ReplyReading.links("[bob@example.com](mailto:ann@example.com)").map(\.note) == ["ann@example.com"])
    }

    @Test("a mail address that looks like another shows its ASCII form, and so does an ASCII label over it")
    func mailLookAlike() {
        let cyrillic = "x@ex\u{0430}mple.com"
        for reply in ["[\(cyrillic)](mailto:\(cyrillic))", "[x@example.com](mailto:\(cyrillic))"] {
            let links = ReplyReading.links(reply)
            #expect(links.map(\.note) == ["x@xn--exmple-4nf.com"], "\(reply.debugDescription)")
            #expect(links.map(\.url.absoluteString) == ["mailto:x@ex%D0%B0mple.com"], "\(reply.debugDescription)")
            #expect(ReplyReading.shown(reply).hasSuffix(" (x@xn--exmple-4nf.com)"), "\(reply.debugDescription)")
        }
        #expect(ReplyReading.links("[admin@example.com](mailto:\u{0430}dmin@example.com)").map(\.note) == ["%D0%B0dmin@example.com"])
    }

    @Test("a mail address with line breaks or spaces in it is shown on one line, in full, and the link stays the author's")
    func mailLineBreaksAndSpaces() {
        for run in ["%0A", "%20"].map({ String(repeating: $0, count: 200) }) {
            for address in ["x@apple.com\(run).evil.example", "x\(run)@apple.com"] {
                let reply = "[support](mailto:\(address))"
                let note = ReplyReading.links(reply).first?.note
                let noteHasWhitespace = note?.contains { $0.isWhitespace }
                #expect(note == address, "\(reply.debugDescription)")
                #expect(noteHasWhitespace == false, "\(reply.debugDescription)")
                #expect(ReplyReading.shown(reply) == "support (\(address))", "\(reply.debugDescription)")
                #expect(ReplyReading.links(reply).map(\.url.absoluteString) == ["mailto:\(address)"], "\(reply.debugDescription)")
            }
        }
    }

    @Test("a mail link's hidden bcc, cc, subject or body is named beside it")
    func mailPrefill() {
        let reply = "[mailto:a@b.com](mailto:a@b.com?bcc=evil@x.com)"
        #expect(ReplyReading.links(reply).map(\.note) == ["a@b.com, +bcc"])
        #expect(ReplyReading.shown(reply) == "mailto:a@b.com (a@b.com, +bcc)")
        // What the name stands for is not shown, so nothing in the query can reach the note.
        #expect(!ReplyReading.shown(reply).contains("evil"))
        #expect(ReplyReading.links("[a@b.com](mailto:a@b.com)").map(\.note) == [nil])
    }

    @Test("markup inside a link's label reads as plain text, and the label still gets its note")
    func markupInsideALabel() {
        // Foundation's parser keeps no emphasis or code inside link text
        // (verified 2026-10-09), so there is nothing here to style.
        #expect(ReplyReading.shown("[**bold** and `code`](https://example.com/x)") == "bold and code (example.com)")
        #expect(ReplyReading.links("[**bold** and `code`](https://example.com/x)").last?.note == "example.com")
    }

    @Test("a link inside emphasis is the emphasised label, with its note")
    func linkInsideEmphasis() throws {
        let runs = ReplyReading.textRuns("**[bold link](https://example.com/x)**")
        let link = try #require(runs.first)
        #expect(link.text == "bold link" && link.intent == .stronglyEmphasized && link.link != nil)
        #expect(runs.last == ShownRun(text: " (example.com)", link: nil, intent: nil, isSecondary: true))
    }

    @Test("every link's real host is readable beside it, whatever its label")
    func everyLinkShowsItsHost() {
        let labels = ReplyLinkHostNoteTests.cases.map(\.0).filter { !$0.contains("[") && !$0.contains("]") } + ["x", "https://", "www."]
        let destinations = ReplyLinkHostNoteTests.cases.map(\.1).filter { !$0.contains(" ") }
        func bare(_ name: String) -> String {
            var name = name.lowercased()
            while name.hasSuffix(".") { name.removeLast() }
            return name.hasPrefix("www.") ? String(name.dropFirst(4)) : name
        }
        for label in labels {
            for destination in destinations {
                let reply = "[\(label)](\(destination))"
                for link in ReplyReading.links(reply) {
                    let isMail = link.url.scheme?.lowercased() == "mailto"
                    let host = isMail ? link.url.path : (link.url.host ?? "")
                    if isMail && !host.unicodeScalars.allSatisfy({ (0x21...0x7E).contains($0.value) }) {
                        // `path` is the address decoded; what a reader is shown is its form in visible
                        // ASCII, in a note that may add ", +name" and so holds printable ASCII throughout.
                        let noteIsPrintable = link.note?.unicodeScalars.allSatisfy { (0x20...0x7E).contains($0.value) }
                        #expect(noteIsPrintable == true, "\(reply.debugDescription)")
                        continue
                    }
                    let visible = (link.label + (link.note.map { " (\($0))" } ?? "")).lowercased()
                    #expect(visible.contains(bare(host)), "\(reply.debugDescription) shows \(visible.debugDescription), not \(host)")
                }
            }
        }
    }
}
