# natter (the CLI)

> Verified against source: 2026-10-11, commit 50e87c0, by Claude (natter#251: written with the role statement; the commands, the scripts that call them and the chat's limits read from `Main.swift`, `Chat.swift` and `scripts/` at that commit); reply-printing notes added 2026-10-11 over 71a0712 by Claude (natter#251: `ShownReplyStream`, `Tests/natterTests`)

## Purpose

The command-line tool, built as `.build/<config>/natter`. It has two jobs, and
being a way to chat is not one of them (decided 2026-10-11, natter#251).

- **The engine's probe harness.** `natter chat --headless` runs a real
  `VoiceSession` and a real `claude` over null audio, STT and TTS. It is driven
  through piped stdin by `scripts/verify-typed.sh`, `verify-session.sh`,
  `verify-permission.sh` (through `scripts/permission_driver.py`, which
  watches stdout for the ask) and `verify-thinking.sh`. `natter narrate` is driven by
  `verify-narration.sh`, `natter canvas-check` by `verify-canvas.sh`, and
  `natter trace` is how `scripts/lib/trace.sh` renders a probe's trace
  (`trace_lines`). `diff-decisions.sh` and `update-app.sh` name it in their
  instructions, and `gen-views.sh` names `natter trace kinds` as what a
  deferred view will need. This is the job that must not break: those scripts
  are how a change to the engine is verified on a Mac with no microphone.
- **A speech playground.** `voices`, `speak`, `transcribe` and `listen` try
  Apple's and the local speech APIs directly. `chat` without `--headless`
  is the same conversation as the app's, with a microphone and a voice, in
  a terminal. `narrate` and `trace` are tools for reading what the engine
  did, and `canvas-check` runs the display canvas's containment checks.

**Not a supported way to chat.** `natter chat` lags the app, on purpose. It
has no saved conversations: each run is a fresh session unless `--resume`
names one. It has no display channel (no Display window, no `show`/`present`),
no approval card (a parked ask is two printed lines and three keys), no
settings, and no Markdown: a reply is printed as text (since natter#251,
without its `<say>`s; below). Feature parity with the
app is a non-goal. A change that makes the CLI a better chat client is welcome
only where it makes the harness or the playground better. Otherwise it is
cost: every line here is one more thing the probes depend on.

## Public surface

The commands, from `Main.swift`'s `printUsage`:

- `natter voices [--lang en]`
- `natter speak <text> [--engine kokoro|qwen|apple] [--voice <name>] [--out <file>]`
- `natter transcribe <audio-file> [--api classic|modern] [--locale en-US]`
- `natter listen [--api classic|modern] [--locale en-US]`
- `natter chat [--engine …] [--voice …] [--locale …] [--mic open|ptt|toggle]
  [--barge-in full|speech|off] [--model …] [--capability read-only|edit|full]
  [--workspace <dir>] [--private-folders a,b|none] [--resume <session>]
  [--pause <s>] [--new-thought <s>] [--aec off] [--cues off] [--headless]`.
  `--headless` goes last, because the option parser takes the argument after a
  flag as its value.
- `natter narrate <tool> <input-json>`
- `natter trace <validate|query|timeline|stats|kinds|convert-legacy>`
- `natter canvas-check [listener|runaway|all]`

**`natter chat`'s input** has two forms, and the probes use only the first.

- **Piped stdin** (not a terminal) is read a line at a time. A blank line or
  `q` quits. A whitespace-only line is Space. `b` cycles barge-in. A bare
  `y`, `a` or `n` answers a parked ask, if there is one. Anything else is
  sent as a typed message, and a typed "yes" or "no" answers a parked ask
  through the engine's typed channel (`VoiceClient.typed`). Every `verify-*`
  script depends on this exactly.
- **A terminal** is read a key at a time, in raw mode (no echo, no line
  editing): Space is the mic gesture, `b` cycles barge-in, `y`/`a`/`n` answer
  a parked ask, and Return or `q` quits.

*As implemented 2026-10-11 (natter#251):* a reply is printed as the app's
bubble shows it, without its `<say>…</say>` (ADR 0021, part B). It goes
through the same function, `ReplySay`, which moved to NatterSpeech for this,
and not through a copy. The `claude: ` prefix is printed when a reply starts
even if nothing of it is shown yet, since `verify-typed.sh` looks for it.
Markdown is still printed as written.

- **Streaming holds back the start of a tag, as the bubble does.** `render`
  prints each reply's new text as it arrives and cannot take back what it
  printed. Printing a `<` that opens a line and then finding that it began a
  `<say>` would leave the tag, or its first letters, on screen for good. The
  bubble only shows it for a token. So the hold-back matters more here than in
  the app, and the CLI takes `ReplySay`'s as it is: a `<`, `<s`, `<sa` or `<say`
  that opens a line at the end of the text waits until the next delta settles
  it.
- **The cost of that.** A reply whose final text ends in one of those
  where a line starts never prints it, just as the bubble never shows it.
  Part A's filter would speak it as text once its block ends. That is the
  grammar's open difference (NatterApp's README) and is left as it is.
- **How it prints.** `ShownReplyStream` keeps per reply the shown text it has
  printed, in UTF-8 bytes, and prints what a new shown text adds after it. If
  a shown text ever stopped starting with what was printed, the whole shown
  text would be printed again on a new line. The tests have not found a text
  where that happens. Before this, the renderer counted `Character`s, so a
  combining mark that arrived in its own delta joined a printed character
  without changing the count and was never printed; counting bytes prints it.
  A reply whose raw text has not changed since the last publish is not read
  again, so each publish reads only the reply that is streaming.

## What it must never depend on

`NatterApp`: it is an executable, and a second `@main` cannot be linked in. The
CLI reaches the engine through `NatterComposition` like the app does, and it
reaches what the two share through the modules that declare it. The allowed
edges are in `architecture/modules.json` (`"natter"`):
`NatterComposition`, `NatterProtocol`, `NatterApprovals`, `NatterSupport`,
`NatterSpeech`, `NatterTrace` and `NatterCanvas`. `natter trace` touches only
`NatterTrace`, `NatterSupport` and `NatterProtocol`, and `natter canvas-check`
touches only `NatterCanvas`, so either can run without the engine. It is the
one target still in Swift 5 (`legacyV5`; the reason is in `Package.swift`).

## Events it emits

None of its own. `natter chat` runs a `VoiceSession`, which records to the
flight recorder (`NatterComposition`). The probes read that trace, not this
tool's stdout, with three exceptions: `verify-typed.sh` checks that a line
starting `claude: ` was printed, `verify-permission.sh` waits for the
`[approval] ` lines, and `verify-narration.sh` reads `natter narrate`'s
`template: ` and `narrated: ` lines. Changing those prefixes is a probe change.

## Tests that cover it

Most of what it runs is tested where it lives: the engine in
`NatterCompositionTests` and `NatterReplayTests`, the trace tools in
`NatterTraceTests`, the narration in `NatterApprovalsTests`. The end-to-end
check is the probes above, run by hand (`scripts/verify-typed.sh --headless`
needs `claude` auth).

*Added 2026-10-11 (natter#251):* `Tests/natterTests` is the CLI's own test
target. It depends on this executable (check-architecture.py rule 4 allows a
`<X>Tests` to depend on `X`) and on NatterSpeech for `ReplySay`.
`ShownReplyStreamTests` covers several things. Every prefix of a sample reply
with says prints exactly `ReplySay(prefix).shown`, with no spoken word.
Deltas of random sizes print the same text as the whole reply. Over 500
random texts of tags, fences and markers, every prefix only adds to what was
printed. A combining mark in its own delta is printed. The start of a tag is
held back and then released. A text read again prints nothing, and a text
that no longer extends what was printed is printed again whole.

## Open hazards

- `natter chat`'s terminal handling (raw mode, key reading) is untested.
- Ctrl-C in a terminal kills the process with raw mode still on, so the shell
  is left with no echo until `stty sane`.
