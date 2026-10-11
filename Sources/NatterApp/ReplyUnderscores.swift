import Foundation

/// Keeps underscores out of the parser's emphasis rules (natter#188). A coding
/// agent told to write plain text still writes `__init__`, `snake_case` and
/// `_private`, and read as Markdown the first is bold `init`: so no underscore
/// may start emphasis, anywhere. (`*` still does.)
///
/// Each `_` is swapped for a run of letters before the parse and swapped back in
/// every run's text and every link's URL after it. Not a backslash in front of
/// it: an escape is not read inside code, a `<…>` autolink, raw HTML or a bare
/// URL (probed 2026-10-09: it leaves `a%5C_b` in the URL of a link), and a
/// reply's own `\_` would turn into a backslash and a live underscore. Not a
/// character that is not a letter, either: the address and URL rules read only
/// letters, digits and a few marks as a word, so `first_last@example.com` would
/// link as `last@example.com`, and `my_bucket.s3.example.com` not at all
/// (probed 2026-10-09). Letters are part of the word, so those links come out
/// whole, and a code span or a fence needs no special case: the token goes in
/// and comes out of it like anything else.
///
/// Reversible by construction: a token is used only if swapping its occurrences
/// back, in the text it was swapped into, gives the reply again, so a reply that
/// happens to contain one takes the next. What the parser read is longer than the
/// reply by a token less one character for each underscore; a source position
/// taken from it has to allow for that (NatterApp's README, "Positions").
struct ReplyUnderscores {
    /// What the parser is given: the reply with each `_` swapped.
    let parsed: String
    /// What stands for an underscore in `parsed`; nil when the reply has none.
    private let token: String?

    /// Words no reply is likely to hold, made of letters and digits only. Tried
    /// in turn; the reply is shown as written if all of them are in use.
    static let standIns = ["Qz9UnDrScR7", "Kx4NdRsCrE2", "Wv8UsCoRnD5", "Hy2SkRnDcT6"]

    init?(of text: String) {
        guard text.contains("_") else {
            parsed = text
            token = nil
            return
        }
        for standIn in Self.standIns {
            let swapped = text.replacingOccurrences(of: "_", with: standIn)
            if swapped.replacingOccurrences(of: standIn, with: "_") == text {
                parsed = swapped
                token = standIn
                return
            }
        }
        return nil
    }

    func restoring(_ text: String) -> String {
        guard let token else { return text }
        return text.replacingOccurrences(of: token, with: "_")
    }

    /// nil if the restored URL is not one, in which case the link is dropped.
    func restoring(_ url: URL) -> URL? {
        guard let token else { return url }
        return URL(string: url.absoluteString.replacingOccurrences(of: token, with: "_"))
    }
}
