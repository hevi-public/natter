import NatterSpeech

/// What `natter chat` prints of one assistant reply while it streams (natter#251):
/// the reply as the app's bubble shows it, through the same `ReplySay`
/// (ADR 0021 part B), so `<say>…</say>` is spoken and never printed.
///
/// A terminal cannot take back what it printed, so this only adds to it.
/// `ReplySay` holds back a `<`, `<s`, `<sa` or `<say` that opens a line at the
/// end of the text, so a tag is never printed for a token and then turned out
/// to be one. What is shown of a longer text starts with what was shown of a
/// shorter one (`ShownReplyStreamTests` checks this over the strip's own
/// streaming sample). If it ever does not, the whole shown text is printed
/// again on a new line rather than leaving the screen wrong.
///
/// The watermark is in UTF-8 bytes, not `Character`s. The renderer counted
/// `Character`s before, and a combining mark that arrived in its own delta
/// joined the last printed character without changing the count, so it was
/// never printed.
struct ShownReplyStream {
    enum Output: Equatable {
        /// Print this after what is on screen (it may be empty).
        case append(String)
        /// What is shown no longer starts with what was printed: print the
        /// whole shown text again.
        case restart(String)
    }

    /// The shown text printed so far, as UTF-8.
    private var printed: [UInt8] = []
    /// The UTF-8 length of the raw text last read. A publish that did not
    /// change a reply's text, which is every publish for every reply but the
    /// one streaming, is not read again.
    private var rawLength: Int?

    mutating func update(_ raw: String) -> Output {
        let length = raw.utf8.count
        guard length != rawLength else { return .append("") }
        rawLength = length
        let shown = Array(ReplySay(raw).shown.utf8)
        guard shown.starts(with: printed) else {
            printed = shown
            return .restart(String(decoding: shown, as: UTF8.self))
        }
        let added = shown[printed.count...]
        printed = shown
        return .append(String(decoding: added, as: UTF8.self))
    }
}
