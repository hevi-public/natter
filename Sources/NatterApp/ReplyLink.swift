import Foundation

/// The link rules for an assistant reply (natter#188). Two questions, both pure:
/// may this destination be clickable at all, and what must be shown beside the
/// label so it cannot mislead about where it goes.
///
/// A reply is text the agent wrote, and the agent can be steered by what it
/// read, so a link in it is untrusted in the way a link in an email is. The
/// rules therefore fail towards showing more: the only way to skip the host
/// note is a positive match between the label and the destination.
enum ReplyLink {
    /// `url` if a reply may make it clickable: http or https with a host that is
    /// a name or an address and nothing more, or mailto with an address.
    /// Everything else (`file:`, `javascript:`, a custom scheme, a relative path,
    /// a URL with no host, a host that has a percent-escape in it) is nil, and
    /// the caller shows the label as plain text.
    static func clickable(_ url: URL) -> URL? {
        Destination(url)?.url
    }

    /// The text to show in brackets after `label` ("github.com", or for a mailto
    /// link its address), or nil when the label already says where the link
    /// goes. Only one label skips the note: a single word that has no format
    /// character in it (Unicode category Cf: zero-width and bidirectional
    /// controls, the soft hyphen; other marks a reader cannot see, a variation
    /// selector such as U+FE0F among them, are not looked for) and names the same
    /// host as the destination, so `github.com`, `https://github.com/a/b` and
    /// `www.GitHub.com.` all stand for a link to github.com. Prose never does, and
    /// neither does a look-alike: a label that reads like another address still
    /// gets the real host beside it.
    ///
    /// A name written outside ASCII always gets its ASCII form, because the label
    /// and the destination would otherwise agree on a name that looks like one a
    /// reader knows: a host, or the domain of a mail address, as `xn--` labels,
    /// and a mail address's local part percent-encoded. A mail address is shown
    /// in visible ASCII throughout, so a line break or a space in it reads `%0A`
    /// or `%20` and the note stays on one line. A mail link that
    /// pre-fills anything (`?bcc=`, `?subject=`) always gets the note, which
    /// names what it pre-fills: `a@b.com, +bcc`.
    static func destinationNote(for url: URL, label: String) -> String? {
        guard let destination = Destination(url) else { return nil }
        if destination.isInternational || !destination.extras.isEmpty || !destination.isStated(by: label) {
            return destination.shown + destination.extras
        }
        return nil
    }

    /// Whether any label of `host` is an `xn--` label, which `URL` makes of a
    /// name written outside ASCII, for a bare URL and a link destination alike
    /// (verified 2026-10-09).
    private static func hasPunycode(_ host: String) -> Bool {
        host.lowercased().split(separator: ".").contains { $0.hasPrefix("xn--") }
    }

    /// What a clickable URL points at: a web host or a mail address.
    private struct Destination {
        enum Kind { case web, mail }

        /// The URL as vetted, which is also what becomes clickable.
        let url: URL
        let kind: Kind
        /// What the note says: the host, or the address, in ASCII.
        let shown: String
        /// What a label is compared with: the host without `www.`, or the
        /// lowercased address.
        let key: String
        /// Whether `shown` had to be put into ASCII, or already is.
        let isInternational: Bool
        /// A mail link's pre-filled parts, named: ", +bcc, +subject". Empty for
        /// a web link, and for a mail link that pre-fills nothing.
        let extras: String

        init?(_ parsed: URL) {
            // Made again from its text: the URLs the Markdown parser hands out
            // are not all built the way `URL(string:)` builds them (a mailto's
            // `path` is empty on the parser's; verified 2026-10-09), and what is
            // vetted should be what is opened.
            guard let url = URL(string: parsed.absoluteString) else { return nil }
            switch url.scheme?.lowercased() {
            case "http", "https":
                guard let host = Self.normalized(host: url.host), Self.isHostname(host) else { return nil }
                self.init(url: url, kind: .web, shown: host, key: Self.withoutWWW(host),
                          isInternational: ReplyLink.hasPunycode(host), extras: "")
            case "mailto":
                guard let mailbox = Mailbox(url) else { return nil }
                self.init(url: url, kind: .mail, shown: mailbox.address, key: mailbox.address.lowercased(),
                          isInternational: mailbox.isInternational, extras: mailbox.extras)
            default:
                return nil
            }
        }

        private init(url: URL, kind: Kind, shown: String, key: String, isInternational: Bool, extras: String) {
            self.url = url
            self.kind = kind
            self.shown = shown
            self.key = key
            self.isInternational = isInternational
            self.extras = extras
        }

        /// Whether the label is one word that names this destination: no space
        /// in it, no format character (the doc of `destinationNote` says what
        /// that covers), and the same host or address.
        func isStated(by label: String) -> Bool {
            let word = label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty,
                  !word.contains(where: \.isWhitespace),
                  !word.unicodeScalars.contains(where: { $0.properties.generalCategory == .format })
            else { return false }
            switch kind {
            case .web:
                return Self.host(named: word) == key
            case .mail:
                let lowered = word.lowercased()
                return (lowered.hasPrefix("mailto:") ? String(lowered.dropFirst(7)) : lowered) == key
            }
        }

        /// The host a label stands for, read the way a browser reads what is
        /// typed into its address bar: with or without a scheme.
        private static func host(named word: String) -> String? {
            let candidate = word.contains("://") ? word : "https://" + word
            return normalized(host: URL(string: candidate)?.host).map(withoutWWW)
        }

        private static func normalized(host: String?) -> String? {
            guard var host = host?.lowercased() else { return nil }
            while host.hasSuffix(".") { host.removeLast() }
            return host.isEmpty ? nil : host
        }

        /// Whether `host` (lower-cased) is a name or an address and nothing more:
        /// letters, digits, `.`, `-` and `_`, or an IPv6 address (hex digits, `:`
        /// and `.`). `URL.host` hands a host back with its percent-escapes undone
        /// (verified 2026-10-09), so `https://%D0%B0pple.com/` came back as a
        /// Cyrillic host that no `xn--` rule sees, beside a label `apple.com` that
        /// it reads like, and `%0A`, `%2F` or `%E2%80%AE` as a line break, a slash
        /// or a bidirectional override in the note. A host written in Unicode is
        /// already `xn--` here, so it passes. The price: an IPv6 zone (`%en0`) and
        /// the sub-delimiters RFC 3986 allows in a name (`$`, `+`, `!`) are not
        /// linked either.
        private static func isHostname(_ host: String) -> Bool {
            let isAddress = host.contains(":")
            return host.unicodeScalars.allSatisfy { scalar in
                if isAddress { return scalar == ":" || scalar == "." || scalar.properties.isASCIIHexDigit }
                return ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) || scalar == "." || scalar == "-" || scalar == "_"
            }
        }

        private static func withoutWWW(_ host: String) -> String {
            host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
    }

    /// A mailto URL, read for what a reader can check. `URL.path` is the address
    /// with its percent-encoding undone (verified 2026-10-09), so a character
    /// outside ASCII is in it as itself and the `xn--` test of a host never
    /// matches: the domain is put into ASCII the way a web host is. The address
    /// is then written in visible ASCII, every other character as the URL writes
    /// it (`%XX`), a line break and a space among them: a run of either wraps
    /// into lines of nothing, and would push the end of an address out of view.
    /// The address is also what a label has to match, so a label in the same
    /// non-ASCII letters never does.
    private struct Mailbox {
        /// The address in visible ASCII.
        let address: String
        /// Whether the domain has an `xn--` label, which one outside ASCII has now.
        let isInternational: Bool
        /// ", +bcc, +subject": the names of what the URL pre-fills beyond its
        /// address. Names and not values: a body can be a paragraph, and a name
        /// is bounded where a value is not.
        let extras: String

        /// How many names are listed before "+…".
        private static let namesShown = 4

        init?(_ url: URL) {
            let parts = url.path.split(separator: "@", omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
            var domain = String(parts[1])
            if !domain.unicodeScalars.allSatisfy(\.isASCII) {
                // Only a bare host can be put into ASCII this way: URL sets a path, a
                // query or a port aside from the host (verified 2026-10-09), and the
                // note would then show less than the address says. Such a domain is
                // not an address, and the link is not clickable.
                guard let probe = URL(string: "https://" + domain), let host = probe.host,
                      probe.absoluteString == "https://" + host else { return nil }
                domain = host
            }
            address = Self.visibleASCII(String(parts[0])) + "@" + Self.visibleASCII(domain)
            isInternational = ReplyLink.hasPunycode(domain)
            extras = Self.extras(of: url)
        }

        /// `text` with each character outside visible ASCII (U+0021 to U+007E)
        /// written as `%XX` per UTF-8 byte: one outside ASCII, a control character,
        /// a line break, DEL, and the space. The space is written too: rendered
        /// 2026-10-09, a run of 2,000 of them wraps into about fourteen lines of
        /// nothing and puts the end of the address below them, as line breaks do.
        private static func visibleASCII(_ text: String) -> String {
            text.unicodeScalars.map { scalar in
                (0x21...0x7E).contains(scalar.value) ? String(scalar) : String(scalar).utf8.map { String(format: "%%%02X", $0) }.joined()
            }.joined()
        }

        private static func extras(of url: URL) -> String {
            var names: [String] = []
            for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] where !item.name.isEmpty {
                let name = plain(item.name)
                if !names.contains(name) { names.append(name) }
            }
            guard !names.isEmpty else { return "" }
            return names.prefix(namesShown).map { ", +" + $0 }.joined() + (names.count > namesShown ? ", +…" : "")
        }

        /// A parameter's name when it is short and plain, in lower case; "?" for
        /// anything else, so a name cannot carry a line break or a bidirectional
        /// control into the note.
        private static func plain(_ name: String) -> String {
            let lowered = name.lowercased()
            let isPlain = lowered.count <= 16 && lowered.unicodeScalars.allSatisfy {
                ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_"
            }
            return isPlain ? lowered : "?"
        }
    }
}
