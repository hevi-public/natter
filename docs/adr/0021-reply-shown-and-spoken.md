---
status: proposed
date: 2026-10-09
deciders: Hevi (direction: "a display and a speak section in the reply … the written and spoken text should be exact same, except for when it's something weird"; "chat should only show smaller snippets … everything else should be through the artifacts"), with Claude
---
# 0021. A reply is shown and spoken as the same text, except code and tables, which are only shown, and `<say>`, which is only spoken

## Context

Until 2026-10-09 the voice prompt (`voiceSystemPrompt`, `ClaudeCLIHarness.swift`) said "No markdown, no lists, no code blocks". That was because the reply was only ever spoken, and the chat bubble showed it as plain text. natter#188 makes the bubble render Markdown, so a reply can now carry a code block, a query or a table the user reads rather than hears.

Speech is a different medium. A spoken SQL query, or a code block read line by line, is noise. `cleanForSpeech` (`SentenceChunker.swift`) only strips `*`, `` ` `` and `#`. The sentence chunker ends a sentence at every newline, so a code block would be spoken one line at a time.

On 2026-10-09 Hevi asked for the reply to have a part that is shown and a part that is spoken, so the agent can show a section and explain it out loud. The written and spoken text must stay identical except where the content is "weird", meaning code, SQL or Markdown syntax. Hevi also asked that the chat show only smaller snippets, and that anything larger go through the display tools (ADR 0018, ADR 0019).

## Decision

1. **The default is identity.** Prose is shown and spoken as the same words. Speech drops only Markdown syntax that has no spoken form:
   - emphasis markers, heading `#`s and list markers;
   - a quote's `>`;
   - a link's brackets and destination, so `[label](url)` is spoken as its label;
   - a bare URL, which is spoken as its host (`github.com`), not character by character.

   Pinned by a test: for prose with no Markdown, the spoken text equals the shown text, apart from whitespace.
2. **Fenced code blocks and tables are shown, never spoken.** No markup is needed. That covers code, SQL, commands and output.
3. **`<say>…</say>` is spoken, never shown.** It is the narration for what the user is looking at, typically placed right after a fence ("This selects every user who signed up this week, newest first"). In v1 it is block-level.
4. **No `<show>` tag in v1.** Fences already cover "shown only". A second escape hatch would weaken the identity rule (decision 1) for no stated need.
5. **The filter sits on the reply path only.** A streaming state machine in `NatterSpeech`, beside `SentenceChunker`, runs in front of the sentence chunker in `VoiceClient.replyText` / `replyFlush`. It is not in `SpeechPipeline` or `VoiceClient.speak`. Those serve every kind of speech, including approval announcements and `present` steps, and agent-controlled reply text must never be able to change what an approval announcement says. The filter never sees an announcement.
6. **Unfinished input at a block end.** An unclosed fence is not spoken. An unclosed `<say>` is spoken, because losing the explanation is worse than saying it.
7. **Each spoken sentence carries where it came from:** its raw range in the reply row, and for a `<say>`, the range of the block it narrates. The read-along highlight (natter#135) needs both. While a `<say>` plays, the block it narrates is highlighted, not the hidden `<say>` text.
8. **Chat holds small snippets only.** The prompt tells the agent to keep code and tables in a reply to a short snippet, roughly ten lines. Anything larger goes through the display tools: a file through `show_file`, a change through `show_diff`, a long document or data through `show`, and a walkthrough through `present`. This rule is included only when the display channel is configured (`ChatConfig.displayOptions` non-nil); without it, the agent still keeps snippets short.
9. **The prompt change is the switch.** The filter (decisions 1–7) is safe to ship first. A compliant agent emits no fences under the old prompt, and a disobedient fence goes from being read line by line to being skipped. The prompt is relaxed last, together with the bubble hiding `<say>`.

### Details fixed while implementing decisions 1–7 (2026-10-09, Claude)

The draft left these open. They are decisions, with their reasons, so they are here and not only in code. Each is pinned by a test in `Tests/NatterSpeechTests` (`SpokenReplyFilter*Tests`).

- **Decision 1's test is on the filter's output, and is stricter than "apart from whitespace":** prose with no Markdown comes out byte for byte as it went in. That is what keeps the replay goldens and the chunker's sentence boundaries where they were. What `cleanForSpeech` does to it afterwards is a gap against decision 1 (Consequences).
- **"Block-level" means the tag starts a line.** `<say>` is narration only as the first thing on a line, after any list or quote marker. `</say>` closes an open `<say>` wherever it stands, so narration can end mid-line. A `<say>` anywhere else, and a `</say>` with nothing open, are ordinary text. Reason: recognising the tag anywhere would let prose that merely mentions it ("the <say> tag") swallow what follows, and part B hides what the filter takes for narration, so a false positive there is text the user can no longer read. A model that writes the tag mid-line gets it spoken as written, which is visible, rather than hidden.
- **The outermost construct wins.** Inside a fence everything is code, `<say>` included. Inside a `<say>` everything is spoken text, a fence or a table included, until the first `</say>`. Reason: one rule with no exceptions to remember, and the narration is by definition what the agent wants said.
- **A fence** is a line of three or more backticks or tildes, indented by any amount, and for backticks with no backtick after them on the line (so ```` ```code``` is how… ```` is inline code). A line of at least as many of the same character, with nothing after it, closes it. An indented code block (four spaces) is not a fence: indentation also means a nested list, and mistaking its items for code would silently drop them. A fence under a list item is a fence.
- **A table** is a line that starts with `|` followed by a delimiter row (`|---|:-:|`); each following line that starts with `|` is a row; a blank line, or any other line, ends it. A table written without leading pipes is not recognised and is spoken. A `|` line with no delimiter row after it is prose. Reason: this is how models write them, and recognising the other form would mean holding back every line that contains a pipe.
- **Offsets are UTF-16 code units, counted from the start of the content block's text.** That is the unit of `NSRange` and of `String.Index(utf16Offset:in:)`. A `Character` count changes when a delta ends inside an emoji sequence. The row's text is the block's deltas appended verbatim, with no trimming (read in `ConversationState.swift:242-254`, `TranscriptLog.swift:48-52` and `Projection.swift:237-247`, 2026-10-09), so these are offsets in the row. A row sealed in the middle of a block by a tool notice (not a case the CLI produces, ADR 0014) would start counting again from the seal; the read-along work has to treat that as its own case.
- **Spoken text is a subsequence of the raw text.** Every transformation in decision 1 deletes. A piece's text is exactly the raw text at its range, so a sentence's raw range is the span of the pieces it covers, and #135 can compute it without re-deriving anything. The one exception is a newline the filter adds at each edge of a `<say>` (empty range) so that narration and prose never share a sentence.
- **`narrates`** is the raw range of the nearest earlier fence or table, from the start of its first line to the end of its last, provided only whitespace and other `<say>` elements come between. Prose in between, or no block at all, gives nil. Several `<say>`s after one block all narrate it.
- **Emphasis is read by CommonMark's flanking rules without looking for a partner.** Looking for one would hold the rest of the line back. So `snake_case` and `2 * 3` are spoken as written, and `_private` or `5*3` lose their mark even though the bubble's renderer shows them as written.
- **A URL is spoken as its host** with its scheme, credentials, port and path dropped; credentials are never read out. Punctuation a sentence puts after a URL stays.
- **A list marker (`-`, `*`, `+`, `1.`, `1)` with up to nine digits) at the start of a line is dropped, with its indentation.** `1984. A good year` is a list item to CommonMark and loses its number here too.
- **A hold is never longer than its line.** Only a table header waits for the next line. A `[` that never becomes a link is released at the end of its line, a link whose label is over 400 characters or destination over 1,200, and a URL over 2,048, are text, and a newline is never held. Without that, a stray `[1]` would silence a paragraph, and a sentence would not end until the next delta.

## Alternatives rejected

- **A `` ```say `` fence instead of a tag.** Rejected: models follow XML-style tags reliably, and a tag leaves room for inline use later.
- **Route every code block to the Display window.** Rejected: Hevi asked for sections *in the reply*. Decision 8 draws the line by size.
- **Filter inside `cleanForSpeech` / `SpeechPipeline`.** Rejected by decision 5.
- **`<say>` recognised anywhere in the text** (considered while implementing). Rejected for the reason under "Block-level" above.
- **Pairing emphasis marks before dropping them.** Rejected: it holds back the rest of the line, and the cost of the miss is a dropped underscore.

## Consequences

- `VoiceClient.swift` and `ClaudeCLIHarness.swift` are both on the security checklist's path list. The filter PR and the prompt PR each answer the 13 questions. Decision 5 is the core of those answers.
- A replay scenario whose scripted reply contains newlines or Markdown would change its `play start`/`play end` count. Any golden diff is argued for in the PR, never regenerated quietly. Checked 2026-10-10 against the 18 goldens: none changes. The scripted replies are plain sentences, and the two field traces never logged reply text.
- Copying a message (natter#242) must decide whether `<say>` text is included. Its default is to leave it out, matching what is shown.
- Inline spoken-only text (a path spoken as "your app support folder") is a possible v2 for `<say>`.
- **Known gap against decision 1.** `speak` runs `cleanForSpeech` on every line, replies, announcements and `present` steps alike, and it strips every `#`, `*` and backtick wherever it finds them. So "issue #135" is spoken as "issue 135" and "C#" as "C", and the filter cannot prevent it from this side. The identity in decision 1 holds for the filter's output (pinned), not yet for what reaches the synthesizer. Closing it means `speak` no longer stripping for replies, which changes a path announcements share; that is its own change.
- A fence the agent forgets to close silences the rest of its content block (decision 6), not the rest of the reply. A fence opened mid-line is not a fence.
- **Held-back text delays speech by a token, a link or a line, never longer.** A line that starts with `|` waits for the line after it, so a prose line that begins with a pipe is spoken one line late.
- **Part B must hide exactly what the filter takes for narration.** Two parsers would disagree about a `<say>` in a code span or after other text on its line. The filter's `.say` pieces give the narration's content ranges and not its tags', so part B needs the tag ranges too (a field on `SpokenPiece`, or a second entry point); that is its change to make, and it should reuse this grammar rather than restate it.
