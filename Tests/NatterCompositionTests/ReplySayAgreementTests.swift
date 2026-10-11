import Foundation
import NatterSpeech
import Testing
@testable import NatterApp

/// The bubble and the speech must agree on what a `<say>` is (ADR 0021): the
/// speech filter (`SpokenReplyFilter`, NatterSpeech, part A) narrates what is
/// inside one, so the bubble leaves out exactly that. One that the filter takes
/// for text and the bubble hides is heard as noise and never seen; one that the
/// filter narrates and the bubble shows is seen as a tag and heard once.
///
/// The filter is not on this branch's base (it is part A's, a separate change),
/// so the agreement is pinned by a corpus that both sides run. (This said until
/// 2026-10-11 that NatterApp does not import NatterSpeech, which was never so:
/// `ChatStore.swift` imports it. Since natter#251 `ReplySay` is in NatterSpeech,
/// the module part A puts the filter in.) These are the inputs of NatterSpeechTests'
/// `SpokenReplyFilterSayTests`, `SpokenReplyFilterFenceTests`, its table cases,
/// `SpokenReplyFilterHoldBackTests` (whole) and the sample replies of
/// `SpokenReplyFilterRangeTests` (branch `claude/spoken-reply-filter`, commit
/// 9befddc, read 2026-10-10), each with what the bubble must show where the
/// filter's tests have what is spoken. When the two sides are one function (the
/// follow-up the coordinator named), these go with it. (Since natter#269, 2026-10-11,
/// they are: `ReplySay` is the reply less the elements the filter narrates. The corpus
/// stays, unchanged, as the regression test of both readings' cases, beside the
/// random-reply fuzz in NatterSpeechTests' `ReplySayReferenceFuzzTests`.)
///
/// 9befddc is the filter's final commit for part A. Since b32887e, which this
/// corpus first cited, the filter ends a link's or an image's label or destination
/// at a `</say>` while it narrates, so the tag closes the narration wherever it
/// stands and the link it cuts is no link; the cases for that are below. The
/// bubble never read links, so it already ended the narration at the first tag.
struct ReplySayAgreementTests {
    private func shown(_ reply: String) -> String { ReplySay(reply).shown }

    /// Each reply and what the bubble shows of it: the element gone, the line it
    /// stood on left as it was.
    static let sayCorpus: [(reply: String, shown: String)] = [
        // SpokenReplyFilterSayTests
        ("<say>This selects every user.</say>\n", "\n"),
        ("```sql\nSELECT 1;\n```\n<say>This selects one row.</say>\n", "```sql\nSELECT 1;\n```\n\n"),
        ("<say>\nFirst line.\nSecond line.\n</say>\nAfter.", "\nAfter."),
        ("<say>The explanation never ends", ""),
        ("Sure.<say>x</say>\n", "Sure.<say>x</say>\n"),
        ("a <say>x\n", "a <say>x\n"),
        ("- <say>x</say>\n", "- \n"),
        ("> <say>x</say>\n", "> \n"),
        ("a </say> b\n", "a </say> b\n"),
        ("```html\n<say>not narration</say>\n```\nAfter.", "```html\n<say>not narration</say>\n```\nAfter."),
        ("<say>Look:\n```\ncode\n```\n</say>\nAfter.", "\nAfter."),
        ("<say>\n| a | b |\n</say>", ""),
        ("<say>one\n<say>two</say>\nthree", "\nthree"),
        ("Wrap it in `<say>` tags.\n", "Wrap it in `<say>` tags.\n"),
        ("<say>Done.</say> And more.\n", " And more.\n"),
        ("<say>no stop</say>text\n", "text\n"),
        // The rule added after review: `</say>` closes an open `<say>` even inside an
        // inline code span that was never closed, and that ends the span.
        // (SpokenReplyFilterSayTests.closerEndsAnOpenCodeSpan, and closerInProseCodeSpan, unchanged at 9befddc)
        ("<say>Use the `foo</say> then more.\n```\ncode\n```\n", " then more.\n```\ncode\n```\n"),
        ("<say>``two ticks`</say> after\n", " after\n"),
        ("<say>a `b</say> **c**\n", " **c**\n"),
        ("<say>`x</say>", ""),
        ("<say>one\nUse `foo</say>\n| a |\n|---|\n| 1 |\nafter", "\n| a |\n|---|\n| 1 |\nafter"),
        ("Wrap it in `</say>` tags.\n", "Wrap it in `</say>` tags.\n"),
        ("<say>Use the `foo</say> then more.", " then more."),
        ("<say>a ``` b</say> after", " after"),
        ("<say>```</say>\nafter", "\nafter"),
        // The tag inside a link or an image, and the filter's rule added in 9befddc:
        // `</say>` ends the narration there too, the link it cuts is no link, what is before the
        // tag is narration as written and what is after it is prose as written, so the bubble
        // shows the rest of the line as it stands, brackets and all.
        // (SpokenReplyFilterSayTests.closerEndsAnOpenLink, and linksAroundTheCloser)
        ("<say>[x]( word </say>)", ")"),
        ("<say>see [docs](a</say>b) word</say> after", "b) word</say> after"),
        ("<say>[a </say> b](c) d", " b](c) d"),
        ("<say>![alt </say> x](u) y", " x](u) y"),
        ("<say>![alt](u </say>)", ")"),
        ("<say>[a [b](c) </say> d](e)", " d](e)"),
        ("<say>[x](</say>)", ")"),
        ("<say>[x](y</say>", ""),
        ("<say>[x](a</sa", ""),
        ("<say>one\n[x](y</say>\n| a |\n|---|\n| 1 |\nafter", "\n| a |\n|---|\n| 1 |\nafter"),
        ("<say>see [docs](http://x.y) now</say> after\n", " after\n"),
        ("<say>[a](b)</say>[c](d)\n", "[c](d)\n"),
        ("<say>[x](a</sa>b) c</say>", ""),
        ("<say>[a<b](c) d</say>", ""),
        // Outside narration the tag is text, in a link too.
        ("[a](b</say>c) d\n", "[a](b</say>c) d\n"),
        ("![alt](u</say>) d\n", "![alt](u</say>) d\n"),
        // SpokenReplyFilterHoldBackTests.sayEndInLinkIsHeld, whole
        ("<say>[x](a</say>b)", "b)"),
        ("<say>see [docs](a</say>b) word", "b) word"),
        // SpokenReplyFilterRangeTests.marked
        ("<say>[x]( word </say>)\n<say>see [docs](a</say>b) word</say> after\n- <say>![alt </say> x](u) y\n```\ncode\n```\n",
         ")\nb) word</say> after\n-  x](u) y\n```\ncode\n```\n"),
        ("# Plan\n\nHere is the query:\n```sql\nSELECT id, name FROM users\nWHERE created_at > now() - interval '7 days';\n```\n"
            + "<say>This selects every user who signed up this week, newest first.</say>\n\nAnything else?\n",
         "# Plan\n\nHere is the query:\n```sql\nSELECT id, name FROM users\nWHERE created_at > now() - interval '7 days';\n```\n"
            + "\n\nAnything else?\n"),
        ("Results:\n\n| name | age |\n|:-----|----:|\n| Ann | 30 |\n| Bo | 41 |\n<say>Two people, Ann and Bo.</say>\n",
         "Results:\n\n| name | age |\n|:-----|----:|\n| Ann | 30 |\n| Bo | 41 |\n\n"),
        ("1. Install it:\n   ```bash\n   npm install\n   ```\n2. Run it with `npm start`.\n<say>That installs and then starts it.</say>\n",
         "1. Install it:\n   ```bash\n   npm install\n   ```\n2. Run it with `npm start`.\n\n"),
        ("Header\r\n```\r\ncode\r\n```\r\n<say>Narration.</say>\r\nEnd\r\n", "Header\r\n```\r\ncode\r\n```\r\n\r\nEnd\r\n"),
        ("<say>\nMulti\nline\n</say>\ntext <say>not at line start</say> tail", "\ntext <say>not at line start</say> tail"),
        ("Look \u{1F440} here:\n```\ncode \u{1F600}\n```\n<say>ok \u{1F44D}</say>\n\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} done",
         "Look \u{1F440} here:\n```\ncode \u{1F600}\n```\n\n\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} done"),
        ("~~~\nunclosed fence\n<say>never narrated</say>", "~~~\nunclosed fence\n<say>never narrated</say>"),
        ("![diagram](https://x.org/d.png)\n<say>Use the `foo</say> then more.\n```\ncode\n```\n",
         "![diagram](https://x.org/d.png)\n then more.\n```\ncode\n```\n"),
        // SpokenReplyFilterHoldBackTests.sayEndInSpanIsHeld, whole
        ("<say>`x</say> y", " y"),
    ]

    @Test("the bubble hides what the speech filter narrates and shows the rest, over the filter's own cases",
          arguments: ReplySayAgreementTests.sayCorpus)
    func agreesOnSay(reply: String, shown shownText: String) {
        #expect(shown(reply) == shownText, "\(reply.debugDescription)")
    }

    /// Where `{c}` stands the filter has code, which it does not speak and the bubble
    /// must show: `<say>kept</say>`. Where `{s}` stands a line of its own outside any
    /// fence: the filter narrates it and the bubble must leave it out.
    static let fenceCorpus: [String] = [
        // SpokenReplyFilterFenceTests
        "Here is the query:\n```sql\nSELECT * FROM users;\n{c}\n```\n{s}\nThat is all.\n",
        "Try:\n~~~sh\nls -la\n{c}\n~~~\n{s}\nDone.",
        "a\n````\nx\n```\n{c}\n~~~~\ny\n{c}\n````\n{s}\nb\n",
        "a\n~~~\nx\n```\n{c}\n~~~\n{s}\nb",
        "Markdown looks like:\n````md\n```js\ncode\n{c}\n```\n````\n{s}\nOkay.",
        "Before.\n```\nnever spoken\n{c}\nnor this",
        "1. Install it:\n   ```bash\n   npm install\n   {c}\n   ```\n2. Run it.\n{s}\n",
        "- ```\n  {c}\n  ```\n{s}\nAfter.",
        "```code``` is how it looks.\n{s}\n",
        "a\n```\nx\n{c}\n```  \n{s}\nb\n",
        "a\r\n```\r\nx\r\n{c}\r\n```\r\n{s}\r\nb\r\n",
        "a\n> ```\n> x\n> {c}\n> ```\n{s}\nb\n",
        "a\n```\nx\n``` not a closer\n{c}\n```\n{s}\nb\n",
        "```\n```\n```py\nprint(1)\n{c}\n```\n{s}\nEnd.",
        "Steps:\n    - a nested item\n    {s}\n    - another\n{s}\n",
        "``\n{s}\n``\n",
        // SpokenReplyFilterTableTests: a line that is not a row ends the table, and narrates
        "Results:\n| name | age |\n|------|-----|\n| Ann | 30 |\n{s}\nThat is it.\n",
        "| a |\n|---|\n| 1 |\n\n{s}\nafter\n",
    ]

    @Test("the bubble shows a say where the speech filter has code and hides it where the filter narrates, over the filter's fence cases",
          arguments: ReplySayAgreementTests.fenceCorpus)
    func agreesOnFences(template: String) {
        let kept = "<say>kept</say>"
        let gone = "<say>gone</say>"
        let reply = template.replacingOccurrences(of: "{c}", with: kept).replacingOccurrences(of: "{s}", with: gone)
        let expected = template.replacingOccurrences(of: "{c}", with: kept).replacingOccurrences(of: "{s}", with: "")
        #expect(shown(reply) == expected, "\(template.debugDescription)")
    }
}
