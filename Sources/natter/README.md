# natter (the CLI)

> Verified against source: 2026-10-11, commit 50e87c0, by Claude (natter#251: written with the role statement; the commands, the scripts that call them and the chat's limits read from `Main.swift`, `Chat.swift` and `scripts/` at that commit); reply-printing notes added 2026-10-11 over 71a0712 by Claude (natter#251: `ShownReplyStream`, `Tests/natterTests`); line-mode and terminal notes added 2026-10-11 over bc2f129 by Claude (natter#251: `ChatKeys`, `RawTerminal`, their tests, and a pseudo-terminal run of the built binary); ADR 0023 notes added and restamped 2026-12-02 over 1a10302 by Claude (GitHub Copilot CLI as a second harness); per-agent rules, the `rm` refusal and no Full agent for Copilot added and restamped 2026-12-02 over 524d0fc by Claude (ADR 0023 decisions 5 and 8, owner decisions of that day); agent-wording notes added and restamped 2026-12-02 over e75a7ef by Claude (user-visible text names the agent that is answering; `swift build`, the new tests and a mutation check of them ran, nothing was rendered and the app was not launched)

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

*As implemented 2026-12-02 (ADR 0023):* `natter chat` takes
`--harness claude|copilot` (default `claude`). `--harness copilot` together
with `--model` is an error, because the model names are Claude's. The reply
line is still prefixed `claude:` under either harness;
`scripts/verify-typed.sh` matches that prefix *(no longer so: see the
agent-wording note of 2026-12-02 below)*. Run on 2026-12-02 with
Copilot CLI 1.0.119, headless: a plain reply; a shell approval answered `y`
(allowed once, the file was written); one answered `n` (denied, the turn
ended, no file); and at `--capability edit` a workspace file written through
a shell redirection with no ask (ADR 0023 decision 5).

*As implemented 2026-12-02, later the same day:* `--harness copilot
--capability full` is an error. The CLI reads and records "always allow"
rules for the agent it was started with (`PermissionRuleStore`, per agent).
Run that day with Copilot CLI 1.0.119, headless, `--capability edit`:
"run rm victim.txt" was refused with no ask and the file stayed.

*As implemented 2026-12-02 (agent wording, stacked on natter#275):* the reply
line is prefixed with the agent's `--harness` name: `claude: ` for a Claude
chat, as before, and `copilot: ` for a Copilot chat. The ready line says
`streaming claude session` or `streaming copilot session`. Both come from
`ChatAgentLines` (`ChatAgentLinesTests`). The `--harness` name was chosen over
`displayName` because it is one lower-case word, it is what the user typed to
get that agent, and it leaves a Claude chat's output byte-identical.
`scripts/verify-typed.sh` now looks for the prefix of the `--harness` it was
passed (`claude: ` when none). `natter help` lists `--harness`. Not run: a
live `verify-typed.sh` for either agent after this change; the prefix is
unit-tested.

## Public surface

The commands, from `Main.swift`'s `printUsage`:

- `natter voices [--lang en]`
- `natter speak <text> [--engine kokoro|qwen|apple] [--voice <name>] [--out <file>]`
- `natter transcribe <audio-file> [--api classic|modern] [--locale en-US]`
- `natter listen [--api classic|modern] [--locale en-US]`
- `natter chat [--engine …] [--voice …] [--locale …] [--mic open|ptt|toggle]
  [--barge-in full|speech|off] [--harness claude|copilot] [--model …]
  [--capability read-only|edit|full]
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
  a parked ask, and Return or `q` quits. Since natter#251, `t` opens line
  mode (below).

*As implemented 2026-10-11 (natter#251):* a reply is printed as the app's
bubble shows it, without its `<say>…</say>` (ADR 0021, part B). It goes
through the same function, `ReplySay`, which moved to NatterSpeech for this,
and not through a copy. The `claude: ` prefix (since 2026-12-02 the agent's own:
`copilot: ` for a Copilot chat) is printed when a reply starts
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

*As implemented 2026-10-11 (natter#251):* in a terminal, `t` opens **line
mode**, for typing a message without a microphone. The piped path above is
unchanged: its code was not edited (the `approvalDecision(forKey:)` it calls
moved to `ChatKeys.swift` with its body as it was), and the probes drive only
that path.

- **The gesture.** `t` at the keys opens a `> ` prompt on a line of its own.
  - What is typed is echoed. Backspace takes off a character, all of its
    bytes. Ctrl-U clears the line.
  - Return sends the line, trimmed, through `engine.sendText`, as the app's
    text field does. The prompt then stays open for the next line. It comes
    back with the next character typed, so the reply prints on a line of
    its own.
  - A blank Return sends nothing.
  - **Esc**, or Ctrl-D on an empty line, goes back to the keys and drops an
    unsent line.

  Why a key that opens a prompt rather than another scheme:
  - Every printable key the keys mode reads keeps its meaning.
  - Return still quits at the keys, as the usage text says.
  - `t` was free, and it reads as "type".
- **Why the prompt stays open after a send.** A pasted block is several lines.
  If line mode closed after the first, the rest of the paste would be read as
  keys. Any `y`, `a` or `n` in it would answer a parked ask, and any newline
  or `q` would quit. Kept open, a paste is only ever more lines. Only Esc and
  Ctrl-D leave line mode. A terminal sends Esc alone for the Esc key and Esc
  followed at once by more bytes for an arrow or an Alt chord, so after an Esc
  the loop waits 50 ms (`ChatKeys.escapeQuiet`) for a following byte. An Esc
  with something after it is swallowed with that something and does not leave.
- **A typed line is never an approval answer.** At the keys, `y`, `a` and `n`
  answer a parked ask. They are approval input (`DecisionSource.ui`).
  Line mode keeps typed text away from that input in two ways:
  - In line mode every byte goes to the line. No byte reaches the keys'
    answer check, so `ChatKeys.feed` in line mode has no path to
    `.approval`.
  - A line is not sent while an ask is parked. Return then keeps the line
    and prints how to answer: Esc, then `y`, `a` or `n`. This matters
    because the engine's typed channel (`VoiceClient.typed`) takes a short
    "yes" or "no" as an answer `via: .typed`, as it does from the app's
    text field and from the piped path.

  The check reads `viewModel.pendingApprovals`, the main-actor mirror. An ask
  that the engine parks after that read and before it reads the line can
  still be answered by a line that is a short yes or no. That is the engine's
  typed rule, recorded as typed, and not the keys. Closing that window needs
  a `sendText` that is never an answer, in `VoiceSession`/`VoiceClient`,
  which are on the security path. It is left for an issue.
- **The terminal is put back on every way out** (`RawTerminal`):
  - the chat's own return, and an error thrown out of it (a `defer`);
  - `exit` (`atexit`);
  - SIGINT (Ctrl-C), SIGTERM, SIGHUP and SIGQUIT. A handler restores the
    settings, puts the default action back and raises the signal again, so
    the process still dies of it as before.

  ISIG is left on, so Ctrl-C is still a signal and Ctrl-Z still stops the
  process. Before, Ctrl-C left the shell with no echo.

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
starting with the agent's prefix (`claude: `, or `copilot: ` under
`--harness copilot`) was printed, `verify-permission.sh` waits for the
`[approval] ` lines, and `verify-narration.sh` reads `natter narrate`'s
`template: ` and `narrated: ` lines. Changing those prefixes is a probe change.

## Tests that cover it

Most of what it runs is tested where it lives: the engine in
`NatterCompositionTests` and `NatterReplayTests`, the trace tools in
`NatterTraceTests`, the narration in `NatterApprovalsTests`. The end-to-end
check is the probes above, run by hand (`scripts/verify-typed.sh --headless`
needs `claude` auth).

*Added 2026-10-11 (natter#251):* `ChatKeysTests.swift` and `RawTerminalTests.swift`
are in `Tests/natterTests`:

- **`ChatKeysKeyModeTests`.** Every byte but `t` does at the keys exactly
  what the old key loop did; the old switch is restated in the test as the
  reference. `t` opens the prompt. A quiet changes nothing at the keys.
- **`ChatKeysLineIsNeverAnApprovalTests`** (five of them `.security`):
  - in line mode no byte is a control;
  - a line is not sent while an ask is parked, whatever it says, and is sent
    once nothing is;
  - a pasted block is only lines;
  - escape sequences and Alt chords are swallowed without leaving;
  - 2,000 random byte runs, with an ask parked at random, never yield a
    control, and the line is always whole UTF-8;
  - the two ways out work, and after them the keys are the keys.
- **`ChatKeysLineEditingTests`.** Echo and send, a blank line, the prompt
  after a send, Backspace over multi-byte characters, Ctrl-U, UTF-8 arriving
  a byte at a time, invalid bytes dropped, other control bytes ignored.
- **`RawTerminalTests`**, on a pseudo-terminal the test opens:
  - raw mode clears ECHO and ICANON and keeps ISIG;
  - restore puts back exactly what it found, once;
  - a pipe is left alone;
  - exit tests: a child in raw mode killed by each of the four signals dies
    of it and leaves the terminal restored, and so does one that calls
    `exit`.

`Tests/natterTests` is the CLI's own test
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
  (Since natter#251, 2026-10-11: the key and line logic is the pure `ChatKeys`
  and raw mode is `RawTerminal`, and both are tested in `Tests/natterTests`.
  The loop that reads stdin and hands bytes over, `readKeys` in `Chat.swift`,
  is not unit-tested. It was driven under a pseudo-terminal by a scratch
  script, not kept, which checked the prompt, the echo, Backspace, the answer
  keys as text, Esc, a sent line, and the terminal after Ctrl-C, SIGTERM and
  `q`.)
- Ctrl-C in a terminal kills the process with raw mode still on, so the shell
  is left with no echo until `stty sane`. (Fixed 2026-10-11, natter#251:
  `RawTerminal` restores the terminal on SIGINT, SIGTERM, SIGHUP, SIGQUIT,
  `exit` and the normal return.)
- *Added 2026-10-11 (natter#251):* a crash or SIGKILL leaves the terminal
  raw. Ctrl-Z stops the process with raw mode set and is not handled either.
  Shells such as zsh and bash save and restore their own terminal settings
  around a stopped job, so the shell may well be fine while it is stopped,
  and raw mode back after `fg`. Neither was checked.
- *Added 2026-10-11 (natter#251):* output that arrives while a line is being
  typed lands on the line being typed: a streaming reply, an `[approval]`
  line, the `you:` line, which erases the line it is printed over. The line
  itself is unaffected, and Return sends what was typed. A chat client would
  redraw the prompt under the output; this one does not, because it is not a
  chat client.
- *Added 2026-10-11 (natter#251):* the window between the CLI's view of a
  parked ask and the engine's, described under line mode above.
