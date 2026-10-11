import NatterSpeech
import Testing

/// ADR 0021 decision 2: fenced code and tables are shown and never spoken. Every
/// case runs through `expectSpoken`, so it is also checked at every way of cutting
/// the reply into deltas, and for where each spoken piece came from.
struct SpokenReplyFilterFenceTests {
    @Test("a backtick fence, its info string and its lines are not spoken")
    func backtickFence() {
        expectSpoken("Here is the query:\n```sql\nSELECT * FROM users;\n```\nThat is all.\n",
                     "Here is the query:\nThat is all.\n")
    }

    @Test("a tilde fence is a fence too")
    func tildeFence() {
        expectSpoken("Try:\n~~~sh\nls -la\n~~~\nDone.", "Try:\nDone.")
    }

    @Test("a fence needs a closer at least as long, of its own character")
    func closerMustMatch() {
        // A shorter run, and the other character, are lines of code.
        expectSpoken("a\n````\nx\n```\n~~~~\ny\n````\nb\n", "a\nb\n")
        expectSpoken("a\n~~~\nx\n```\n~~~\nb", "a\nb")
    }

    @Test("a longer fence can hold a shorter one")
    func fenceHoldingFence() {
        expectSpoken("Markdown looks like:\n````md\n```js\ncode\n```\n````\nOkay.", "Markdown looks like:\nOkay.")
    }

    @Test("a fence with no closer swallows the rest of the block")
    func unclosedFence() {
        expectSpoken("Before.\n```\nnever spoken\nnor this", "Before.\n")
    }

    @Test("a fence under a list item is still a fence")
    func indentedFence() {
        expectSpoken("1. Install it:\n   ```bash\n   npm install\n   ```\n2. Run it.\n", "Install it:\nRun it.\n")
    }

    @Test("a fence opened right after a list marker is a fence")
    func fenceOnTheMarkerLine() {
        expectSpoken("- ```\n  code\n  ```\nAfter.", "After.")
    }

    @Test("a line of inline code that starts with backticks is not a fence")
    func tripleBacktickInlineCode() {
        expectSpoken("```code``` is how it looks.\n", "code is how it looks.\n")
    }

    @Test("a closing fence may carry trailing spaces, a quote mark or a carriage return")
    func lenientCloser() {
        expectSpoken("a\n```\nx\n```  \nb\n", "a\nb\n")
        expectSpoken("a\r\n```\r\nx\r\n```\r\nb\r\n", "a\r\nb\r\n")
        expectSpoken("a\n> ```\n> x\n> ```\nb\n", "a\nb\n")
    }

    @Test("a line that starts like a closer but goes on is a line of code")
    func closerHasNothingAfterIt() {
        expectSpoken("a\n```\nx\n``` not a closer\nstill code\n```\nb\n", "a\nb\n")
    }

    @Test("an empty fence, and two in a row, speak nothing between them")
    func emptyAndAdjacentFences() {
        expectSpoken("```\n```\n```py\nprint(1)\n```\nEnd.", "End.")
    }

    @Test("an indented code block is not a fence, so a nested list is still read")
    func indentedCodeIsNotAFence() {
        expectSpoken("Steps:\n    - a nested item\n    - another\n", "Steps:\na nested item\nanother\n")
    }

    @Test("a fence needs three characters")
    func twoBackticksAreNotAFence() {
        expectSpoken("``\nstill spoken\n``\n", "\nstill spoken\n\n")
    }
}

struct SpokenReplyFilterTableTests {
    @Test("a table, header to last row, is not spoken")
    func tableIsSilent() {
        expectSpoken("Results:\n| name | age |\n|------|-----|\n| Ann | 30 |\n| Bo | 41 |\nThat is it.\n",
                     "Results:\nThat is it.\n")
    }

    @Test("alignment colons and bare dashes make a delimiter row")
    func delimiterVariants() {
        expectSpoken("| a | b | c |\n|:--|:-:|--:|\n| 1 | 2 | 3 |\nafter", "after")
        expectSpoken("| a |\n| - |\n| 1 |\nafter", "after")
        expectSpoken("| a | b |\n--- | ---\n| 1 | 2 |\nafter", "after")
    }

    @Test("a second line made of delimiter characters that is not a delimiter row starts no table", arguments: [
        ("| a | b |\n- - -\nafter\n", "| a | b |\n\nafter\n"),
        ("| a |\n|-- --|\n| 1 |\n", "| a |\n|-- --|\n| 1 |\n"),
        ("| a |\n| : |\n", "| a |\n| : |\n"),
        ("| a |\n||\n", "| a |\n||\n"),
    ])
    func notADelimiterRow(input: String, spoken: String) {
        expectSpoken(input, spoken)
    }

    @Test("a blank line ends a table")
    func blankLineEnds() {
        expectSpoken("| a |\n|---|\n| 1 |\n\nSpoken.\n", "\nSpoken.\n")
    }

    @Test("lines that start with a pipe but have no delimiter row are prose")
    func pipesWithoutDelimiterAreProse() {
        expectSpoken("| just a line\nand another\n", "| just a line\nand another\n")
        expectSpoken("| a | b |\n| 1 | 2 |\n", "| a | b |\n| 1 | 2 |\n")
    }

    @Test("a header at the very end of the block is prose")
    func headerAtTheEnd() {
        expectSpoken("Cols: \n| a | b |", "Cols: \n| a | b |")
        expectSpoken("| a | b |\n", "| a | b |\n")
    }

    @Test("a pipe in the middle of a line is just text")
    func midLinePipe() {
        expectSpoken("Use a | b to pick one.\n|\n", "Use a | b to pick one.\n|\n")
    }

    @Test("two tables with prose between them are both silent")
    func twoTables() {
        expectSpoken("| a |\n|---|\n| 1 |\nbetween\n| b |\n|---|\n| 2 |\n", "between\n")
    }
}

struct SpokenReplyFilterSayTests {
    @Test("<say> is spoken, its tags are not")
    func sayAlone() {
        expectSpoken("<say>This selects every user.</say>\n", "This selects every user.\n\n")
    }

    @Test("narration after a fence is spoken and the fence is not")
    func sayAfterFence() {
        expectSpoken("```sql\nSELECT 1;\n```\n<say>This selects one row.</say>\n", "This selects one row.\n\n")
    }

    @Test("narration may run over several lines")
    func multiLineSay() {
        expectSpoken("<say>\nFirst line.\nSecond line.\n</say>\nAfter.",
                     "\nFirst line.\nSecond line.\n\nAfter.")
    }

    @Test("an unclosed <say> is spoken")
    func unclosedSay() {
        expectSpoken("<say>The explanation never ends", "The explanation never ends")
    }

    @Test("<say> only opens at the start of a line")
    func sayMustStartALine() {
        expectSpoken("Sure.<say>x</say>\n", "Sure.<say>x</say>\n")
        expectSpoken("a <say>x\n", "a <say>x\n")
    }

    @Test("a <say> after a list or quote marker opens")
    func sayAfterMarker() {
        expectSpoken("- <say>x</say>\n", "x\n\n")
        expectSpoken("> <say>x</say>\n", "x\n\n")
    }

    @Test("</say> with nothing open is text")
    func strayCloser() {
        expectSpoken("a </say> b\n", "a </say> b\n")
    }

    @Test("inside a fence, <say> is code")
    func sayInsideFence() {
        expectSpoken("```html\n<say>not narration</say>\n```\nAfter.", "After.")
    }

    @Test("inside <say>, a fence and a table are spoken text and the first </say> ends it")
    func fenceInsideSay() {
        expectSpoken("<say>Look:\n```\ncode\n```\n</say>\nAfter.", "Look:\n\ncode\n\n\nAfter.")
        expectSpoken("<say>\n| a | b |\n</say>", "\n| a | b |\n")
    }

    @Test("a <say> inside <say> is text")
    func sayInsideSay() {
        expectSpoken("<say>one\n<say>two</say>\nthree", "one\n<say>two\n\nthree")
    }

    @Test("in inline code, <say> is text")
    func sayInInlineCode() {
        expectSpoken("Wrap it in `<say>` tags.\n", "Wrap it in <say> tags.\n")
    }

    /// An unbalanced backtick in narration used to swallow the tag: the span ran on to
    /// the end of the line, `</say>` was spoken as text, the narration stayed open, and
    /// the fence after it was read aloud (a review finding, 2026-10-10). The tag ends
    /// the narration wherever it stands, and an open span with it.
    @Test("</say> ends the narration even inside an inline code span, and ends the span", arguments: [
        ("<say>Use the `foo</say> then more.\n```\ncode\n```\n", "Use the foo\n then more.\n"),
        ("<say>``two ticks`</say> after\n", "two ticks`\n after\n"),
        ("<say>a `b</say> **c**\n", "a b\n c\n"),
        ("<say>`x</say>", "x\n"),
        ("<say>one\nUse `foo</say>\n| a |\n|---|\n| 1 |\nafter", "one\nUse foo\n\nafter"),
    ])
    func closerEndsAnOpenCodeSpan(input: String, spoken: String) {
        expectSpoken(input, spoken)
    }

    @Test("inside a code span in prose, </say> is still text: only an open narration is ended by it")
    func closerInProseCodeSpan() {
        expectSpoken("Wrap it in `</say>` tags.\n", "Wrap it in </say> tags.\n")
    }

    /// The same tag inside a link or an image. The label's closing bracket and the
    /// destination are removed unread, so a tag in the destination went with them, the
    /// narration stayed open, and the bubble (which ends it at the tag) hid text the
    /// voice never said (found by part B's differential fuzz of the bubble against this
    /// filter, 2026-10-10). A link the tag cuts is no link: what is before the tag is
    /// narration as written, and what is after it is prose as written.
    @Test("</say> ends the narration inside a link's or an image's label or destination, and a link it cuts is no link", arguments: [
        ("<say>[x]( word </say>)", "[x]( word \n)"),
        ("<say>see [docs](a</say>b) word</say> after", "see [docs](a\nb) word</say> after"),
        ("<say>[a </say> b](c) d", "[a \n b](c) d"),
        ("<say>![alt </say> x](u) y", "![alt \n x](u) y"),
        ("<say>![alt](u </say>)", "![alt](u \n)"),
        ("<say>[a [b](c) </say> d](e)", "[a b \n d](e)"),
        ("<say>[x](</say>)", "[x](\n)"),
        ("<say>[x](y</say>", "[x](y\n"),
        ("<say>[x](a</sa", "[x](a</sa"),
        ("<say>one\n[x](y</say>\n| a |\n|---|\n| 1 |\nafter", "one\n[x](y\n\nafter"),
    ])
    func closerEndsAnOpenLink(input: String, spoken: String) {
        expectSpoken(input, spoken)
    }

    @Test("a link that closes before the tag is still a link, a tag that is not </say> does not cut one, and outside narration the tag is text inside a link")
    func linksAroundTheCloser() {
        expectSpoken("<say>see [docs](http://x.y) now</say> after\n", "see docs now\n after\n")
        expectSpoken("<say>[a](b)</say>[c](d)\n", "a\nc\n")
        expectSpoken("<say>[x](a</sa>b) c</say>", "x c\n")
        expectSpoken("<say>[a<b](c) d</say>", "a<b d\n")
        expectSpoken("[a](b</say>c) d\n", "a d\n")
        expectSpoken("![alt](u</say>) d\n", "alt d\n")
    }

    @Test("narration and prose on one line never share a sentence")
    func sayIsSeparated() {
        expectSpoken("<say>Done.</say> And more.\n", "Done.\n And more.\n")
        expectSpoken("<say>no stop</say>text\n", "no stop\ntext\n")
    }
}
