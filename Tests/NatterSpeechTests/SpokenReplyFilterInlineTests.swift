import NatterSpeech
import Testing

/// ADR 0021 decision 1: prose is spoken as written, minus the Markdown that has no
/// spoken form. Each case is also run at every cut of the text into deltas.
struct SpokenReplyFilterLinkTests {
    @Test("a link is spoken as its label, and an image as its alt text", arguments: [
        ("![a diagram](https://x.org/d.png) is shown\n", "a diagram is shown\n"),
        ("![**bold** alt](u) end", "bold alt end"),
        ("![](u) x", " x"),
        ("Wow! [see](u) now", "Wow! see now"),
        ("- ![shot](s.png)\n", "shot\n"),
        ("[the docs](https://example.com/docs) are good.\n", "the docs are good.\n"),
        ("See [**bold** label](http://x.org/a_b) now", "See bold label now"),
        ("[a [b] c](u) end", "a [b] c end"),
        ("- [Home](/home)\n", "Home\n"),
        ("[w](https://en.wikipedia.org/wiki/Foo_(bar)) ok", "w ok"),
        ("[](u) x", " x"),
        ("[a](b)", "a"),
        ("[https://github.com/x/y](https://github.com/x/y)", "github.com"),
    ])
    func linkIsItsLabel(input: String, spoken: String) {
        expectSpoken(input, spoken)
    }

    @Test("brackets that are not a link are spoken as written", arguments: [
        "see [1] and array[0] and [note] (aside)\n",
        "an open [bracket\nnext line\n",
        "[a](b",
        "[a]",
        "[",
        "[a] [b](",
        "[a](b\nc) end\n",
        "wow![note] and ![a](b",
        "bang! [a] and ! \n",
    ])
    func notALink(input: String) {
        expectSpoken(input, input)
    }

    @Test("a link longer than the filter will wait for is spoken as written, and one just inside the limit is not")
    func linkLimits() {
        let label = String(repeating: "x", count: 450)
        expectSpoken("[\(label)](u) end", "[\(label)](u) end")
        let shortLabel = String(repeating: "x", count: 390)
        expectSpoken("[\(shortLabel)](u) end", "\(shortLabel) end")
        let destination = String(repeating: "d", count: 1_300)
        expectSpoken("[a](\(destination)) end", "[a](\(destination)) end")
        let shortDestination = String(repeating: "d", count: 1_100)
        expectSpoken("[a](\(shortDestination)) end", "a end")
    }

    @Test("a bracket that never closes is released at the end of its line, not held for the paragraph")
    func strayBracketDoesNotHoldTheParagraph() {
        var filter = SpokenReplyFilter()
        let held = filter.feed("an open [bracket and more words")
        #expect(FilterHarness.spoken(held) == "an open ")
        let released = filter.feed("\nnext")
        #expect(FilterHarness.spoken(released) == "[bracket and more words\nnext")
    }
}

struct SpokenReplyFilterURLTests {
    @Test("a bare URL is spoken as its host", arguments: [
        ("Go to https://github.com/hevi-public/natter/issues/135. Then rest.\n",
         "Go to github.com. Then rest.\n"),
        ("http://user:secret@example.com:8080/p?q=1#f is up", "example.com is up"),
        ("(see https://example.org/path)", "(see example.org)"),
        ("https://en.wikipedia.org/wiki/Foo_(bar) done", "en.wikipedia.org done"),
        ("Is it https://x.org/a? Yes", "Is it x.org? Yes"),
        ("HTTPS://Example.COM/x", "Example.COM"),
        ("see https://example.com", "see example.com"),
        ("http://[::1]:3000/x", "[::1]"),
        ("<https://example.com/x> is it\n", "example.com is it\n"),
        ("<https://example.com/x not closed\n", "<example.com not closed\n"),
        ("1, https://a.org/x, 2\n", "1, a.org, 2\n"),
    ])
    func urlIsItsHost(input: String, spoken: String) {
        expectSpoken(input, spoken)
    }

    @Test("what only looks like the start of a URL is spoken as written", arguments: [
        "the http protocol and httpd\n",
        "xhttps://a.b is glued to a word\n",
        "https:// is a scheme\n",
        "www.example.com is spoken as is\n",
        "ftp://files.example.com\n",
        "<http is not a tag\n",
        "a < b and c > d\n",
    ])
    func notAURL(input: String) {
        expectSpoken(input, input)
    }

    @Test("the mark a sentence puts after a URL stays out of it, and an emphasis mark is read as one", arguments: [
        (".", "."), (",", ","), (";", ";"), (":", ":"), ("!", "!"), ("?", "?"), ("'", "'"), ("~", "~"),
        ("*", ""), ("_", ""),
    ])
    func markAfterAURL(mark: String, spoken: String) {
        expectSpoken("see https://x.org/a\(mark) end", "see x.org\(spoken) end")
    }

    @Test("a closing bracket after a URL belongs to the URL only if the URL opened one", arguments: [
        ("[see https://x.org/a] end", "[see x.org] end"),
        ("see https://x.org/a[1] end", "see x.org end"),
    ])
    func bracketAfterAURL(input: String, spoken: String) {
        expectSpoken(input, spoken)
    }

    @Test("a URL longer than the filter will wait for is spoken as written, and one just inside the limit is not")
    func urlLimits() {
        let long = "https://example.com/" + String(repeating: "p", count: 2_100)
        expectSpoken("see \(long) end", "see \(long) end")
        let short = "https://example.com/" + String(repeating: "p", count: 1_900)
        expectSpoken("see \(short) end", "see example.com end")
    }

    @Test("a URL in inline code is spoken as written")
    func urlInCode() {
        expectSpoken("run `curl https://example.com/x` now", "run curl https://example.com/x now")
    }

    @Test("the credentials in a URL are never spoken")
    func credentialsAreNotSpoken() {
        let spoken = FilterHarness.spoken("clone https://token:hunter2@github.com/x/y.git today")
        #expect(spoken == "clone github.com today")
    }
}

struct SpokenReplyFilterEmphasisTests {
    @Test("emphasis marks are dropped and the words kept", arguments: [
        ("This is **bold** and *italic* and ***both*** and _under_ and __dunder__.",
         "This is bold and italic and both and under and dunder."),
        ("**Note:** text\n", "Note: text\n"),
        ("_leading and trailing_", "leading and trailing"),
        ("* item\n*emph* text\n", "item\nemph text\n"),
        ("**_nested_**", "nested"),
    ])
    func marksDropped(input: String, spoken: String) {
        expectSpoken(input, spoken)
    }

    @Test("a mark that is not emphasis is spoken as written", arguments: [
        "use snake_case_names and my_var_2 here\n",
        "2 * 3 = 6\n",
        "a _ b and c * d\n",
        "~~gone~~ and ~5 minutes\n",
    ])
    func notEmphasis(input: String) {
        expectSpoken(input, input)
    }

    /// The filter does not look for a partner: finding one would hold the rest of
    /// the line back, and the bubble's renderer shows an unmatched `_private` as
    /// written. Said aloud the difference is a dropped underscore.
    @Test("a mark that could open or close emphasis is dropped even when nothing pairs with it")
    func unpairedMarkIsDropped() {
        expectSpoken("5*3 is fifteen", "53 is fifteen")
        expectSpoken("the _private prefix", "the private prefix")
        expectSpoken("a footnote*\n", "a footnote\n")
    }
}

struct SpokenReplyFilterInlineCodeTests {
    @Test("the backticks of inline code are dropped and its text is spoken as written", arguments: [
        ("Run `npm install` now.\n", "Run npm install now.\n"),
        ("`a_b_c` and `**x**` and `[l](u)`", "a_b_c and **x** and [l](u)"),
        ("``a`b`` c", "a`b c"),
        ("`open\nnext `x`\n", "open\nnext x\n"),
    ])
    func codeSpan(input: String, spoken: String) {
        expectSpoken(input, spoken)
    }
}

struct SpokenReplyFilterLineMarkerTests {
    @Test("headings lose their #s", arguments: [
        ("# Title\n## Sub\n###### Six\n", "Title\nSub\nSix\n"),
        ("####### Seven\n", "####### Seven\n"),
        ("#hashtag stays\n", "#hashtag stays\n"),
        ("#\ntext\n", "\ntext\n"),
    ])
    func headings(input: String, spoken: String) {
        expectSpoken(input, spoken)
    }

    @Test("list markers are dropped, indentation with them", arguments: [
        ("- a\n* b\n+ c\n1. d\n2) e\n", "a\nb\nc\nd\ne\n"),
        ("  - nested\n    * deeper\n", "nested\ndeeper\n"),
        ("-\n- \n", "\n\n"),
        ("10) ten\n1984. A good year\n", "ten\nA good year\n"),
        ("- 1. both\n", "both\n"),
        ("9. ninth\n", "ninth\n"),
    ])
    func listMarkers(input: String, spoken: String) {
        expectSpoken(input, spoken)
    }

    @Test("a number or a dash that is not a list marker is spoken as written", arguments: [
        "-5 degrees\n+1 is next\n3.5 million\n2026-10-09 was Friday\n",
        "-- not a rule\n",
        "+++\n",
        "1.5\n",
        "12345678901. too long to be a marker\n",
    ])
    func notAMarker(input: String) {
        expectSpoken(input, input)
    }

    @Test("a quote's > is dropped", arguments: [
        ("> quoted\n> > deeper\n>tight\n", "quoted\ndeeper\ntight\n"),
        ("> - item\n", "item\n"),
    ])
    func quotes(input: String, spoken: String) {
        expectSpoken(input, spoken)
    }

    @Test("a line of dashes, stars or underscores is not spoken", arguments: [
        ("a\n---\nb\n***\nc\n___\nd\n- - -\ne\n", "a\n\nb\n\nc\n\nd\n\ne\n"),
        ("a\n   ---   \nb", "a\n\nb"),
    ])
    func thematicBreaks(input: String, spoken: String) {
        expectSpoken(input, spoken)
    }
}

/// Where the filter and the bubble's renderer read a line differently, and the filter
/// is the one that is wrong or short (ADR 0021, consequences). They are pinned as they
/// are, not as they should be: a change to any of them is meant to be seen, and the ADR
/// changed with it. `cleanForSpeech` strips every `*` on every line anyway, so a fix on
/// this side for the stars would not change what is heard.
struct SpokenReplyFilterKnownLossTests {
    @Test("known loss: what the filter reads as Markdown and the bubble shows as written, and the reverse", arguments: [
        // A `*` that opens emphasis on the filter's flanking rule but pairs with nothing.
        ("all *.swift files\n", "all .swift files\n"),
        // A quote marker is taken wherever a line starts with `>`, `>=` included.
        (">= 5 is true\n", "= 5 is true\n"),
        // Reference-style links and strikethrough are not read at all.
        ("see [r][ref] and ~~strike~~\n", "see [r][ref] and ~~strike~~\n"),
        // An unpaired backtick leaves the rest of its line as it is, markup included.
        ("Use the `foo and **bold** and [a](u)\n", "Use the foo and **bold** and [a](u)\n"),
    ])
    func knownLoss(input: String, spoken: String) {
        expectSpoken(input, spoken)
    }
}
