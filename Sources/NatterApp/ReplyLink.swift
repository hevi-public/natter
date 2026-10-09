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
    /// `url` if a reply may make it clickable: http or https with a host, or
    /// mailto with an address. Everything else (`file:`, `javascript:`, a custom
    /// scheme, a relative path, a URL with no host) is nil, and the caller shows
    /// the label as plain text.
    static func clickable(_ url: URL) -> URL? {
        Destination(url)?.url
    }

    /// The text to show in brackets after `label` ("github.com", or the address
    /// for a mailto link), or nil when the label already says where the link
    /// goes. Only one label skips the note: a single word, with no invisible
    /// characters, that names the same host as the destination, so `github.com`,
    /// `https://github.com/a/b` and `www.GitHub.com.` all stand for a link to
    /// github.com. Prose never does, and neither does a look-alike: a label that
    /// reads like another address still gets the real host beside it. A host
    /// written in non-ASCII always gets its ASCII form, because the label and the
    /// destination would otherwise agree on a name that looks like one a reader
    /// knows.
    static func destinationNote(for url: URL, label: String) -> String? {
        guard let destination = Destination(url) else { return nil }
        if destination.isInternational || !destination.isStated(by: label) {
            return destination.shown
        }
        return nil
    }

    /// What a clickable URL points at: a web host or a mail address.
    private struct Destination {
        enum Kind { case web, mail }

        /// The URL as vetted, which is also what becomes clickable.
        let url: URL
        let kind: Kind
        /// What the note says: the host, or the address.
        let shown: String
        /// What a label is compared with: the host without `www.`, or the
        /// lowercased address.
        let key: String

        init?(_ parsed: URL) {
            // Made again from its text: the URLs the Markdown parser hands out
            // are not all built the way `URL(string:)` builds them (a mailto's
            // `path` is empty on the parser's; verified 2026-10-09), and what is
            // vetted should be what is opened.
            guard let url = URL(string: parsed.absoluteString) else { return nil }
            switch url.scheme?.lowercased() {
            case "http", "https":
                guard let host = Self.normalized(host: url.host) else { return nil }
                self.init(url: url, kind: .web, shown: host, key: Self.withoutWWW(host))
            case "mailto":
                guard let address = Self.address(of: url) else { return nil }
                self.init(url: url, kind: .mail, shown: address, key: address.lowercased())
            default:
                return nil
            }
        }

        private init(url: URL, kind: Kind, shown: String, key: String) {
            self.url = url
            self.kind = kind
            self.shown = shown
            self.key = key
        }

        /// A name written outside ASCII reaches here as `xn--` labels, which
        /// `URL` produces for both a bare URL and a link destination (verified
        /// 2026-10-09).
        var isInternational: Bool {
            let domain = kind == .mail ? (shown.split(separator: "@").last.map(String.init) ?? "") : shown
            return domain.lowercased().split(separator: ".").contains { $0.hasPrefix("xn--") }
        }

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

        private static func withoutWWW(_ host: String) -> String {
            host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }

        private static func address(of url: URL) -> String? {
            let address = url.path
            let parts = address.split(separator: "@", omittingEmptySubsequences: false)
            return parts.count == 2 && !parts[0].isEmpty && !parts[1].isEmpty ? address : nil
        }
    }
}
