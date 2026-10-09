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

## Alternatives considered

- **A `` ```say `` fence instead of a tag.** Rejected: models follow XML-style tags reliably, and a tag leaves room for inline use later.
- **Route every code block to the Display window.** Rejected: Hevi asked for sections *in the reply*. Decision 8 draws the line by size.
- **Filter inside `cleanForSpeech` / `SpeechPipeline`.** Rejected by decision 5.

## Consequences

- `VoiceClient.swift` and `ClaudeCLIHarness.swift` are both on the security checklist's path list. The filter PR and the prompt PR each answer the 13 questions. Decision 5 is the core of those answers.
- A replay scenario whose scripted reply contains newlines or Markdown would change its `play start`/`play end` count. Any golden diff is argued for in the PR, never regenerated quietly.
- Copying a message (natter#242) must decide whether `<say>` text is included. Its default is to leave it out, matching what is shown.
- Inline spoken-only text (a path spoken as "your app support folder") is a possible v2 for `<say>`.
