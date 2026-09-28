---
status: proposed
date: 2026-09-28
deciders: Hevi (direction, and "keep tool calls and permissions separate … on another channel"), with Claude
---
# 0018. The agent drives the display through its own MCP channel, never the approval channel; narration and display are timed by playback

## Context

natter#190 (2026-09-26) set the direction. natter can only speak, and the agent should also be able to show things while it talks, with the voice channel left as it is. natter#201 (ADR 0017, proposed) built the first surface, a separate Changes window. Until now the only thing that drives it is what the agent *does*: the working tree's diff and the inputs of its edit calls. It shows nothing the agent chooses to *present*.

On 2026-09-28 Hevi asked for the display to be driven by the agent through tools, "so that the agent can show stuff to the user and can narrate it with voice at the same time". The timing is new: token cost has stopped being a constraint (Max 20x, Sonnet 5.5), so round trips and repeated content are affordable where they were not before.

How natter talks to the agent, verified in `ClaudeCLIHarness.swift` on 2026-09-28: one `claude -p` process over stream-json on stdin/stdout. Tool approvals arrive on that same pipe as `control_request` / `can_use_tool` (`--permission-prompt-tool stdio`). natter reads the pipe in order, one line at a time.

The first proposal, in conversation on 2026-09-28, put the display tools on that same pipe as in-process SDK MCP tools. Hevi rejected it: "Might be better to keep tool calls and permissions separate. They are separate context. We need something similar, just on another channel." Examining the proposal bore this out, for reasons that are not the obvious one:

- **Not the reason:** the agent cannot forge a message on the pipe. The CLI writes every control message, and the model only fills in tool arguments, which already reach natter on that pipe today.
- **Head-of-line blocking.** natter handles the pipe serially. A display call that hangs or floods (a huge diff, a stuck file read) would sit in front of the next `can_use_tool`. The approval path's timing rules (barge-in deny-all, teardown deny-all, the approval hold cue) would then run against a queue a display bug had stalled.
- **The separation has to be enforceable.** With one dispatcher, "display code never touches approvals" is a matter of care. With separate entry points, the display code lives in a module the architecture gate forbids from depending on `NatterApprovals`, the way it already checks that "approvals enter only through SessionServer".
- **Review scope.** Display work would otherwise touch approval-path files (`ClaudeCLIHarness.swift` is on the security checklist's path list), and every display PR would owe the 13-question checklist for code that has nothing to do with approvals.

## Decision

1. **A separate channel.** The display tools are served by an MCP server that the CLI launches: a stateless `natter display-mcp` subcommand, registered with `--mcp-config` and `--strict-mcp-config`. It renders nothing and decides nothing. It forwards each call to the running app and returns the app's answer.

   *As implemented 2026-09-28 (natter#202 phase A):* two corrections, both empirical, both discovered building the channel against real CLI 2.1.274:
   - **Never `--strict-mcp-config`.** Verified 2026-09-28: with it, the user's OWN MCP servers vanish from the session — an unasked behavior change this flow does not want. `ClaudeCLIHarness.restrictionArguments` adds `--mcp-config` alone. (`ClaudeOneShot` keeps its own `--strict-mcp-config`; that is a different, single-purpose, non-interactive context where dropping the user's servers is fine.)
   - **A standalone executable, not a `natter display-mcp` subcommand.** `natter-display-mcp` is its own SwiftPM target/binary (`Package.swift`), not a subcommand of `natter`. Reason: `--mcp-config`'s `command` field needs a fixed path the launch flags can hand `claude` without pulling in everything `natter`'s own executable target depends on (`NatterComposition`, the whole app-composition graph) — see `NatterDisplay/README.md`'s "what it must never depend on". A subcommand would have had to either live in the `natter` target (pulling the display code into that dependency graph) or be dispatched some other way `main.swift` does not currently support. The MCP-launch contract (`{"mcpServers": {"natter-display": {"command": <path>, ...}}}`) does not care which; a standalone binary is the smaller graph.

2. **App transport: a per-session Unix domain socket, not TCP.** The socket lives in the app's Application Support folder, mode 0600, created for each engine session and removed at teardown. The app hands the subcommand a one-time session token (in the MCP config's `env`), and every request carries it. Nothing listens on the network. A localhost port would be reachable by any local process, and a socket file is gated by filesystem permissions. *Confirmed by Hevi on 2026-09-28 (review of natter#207).*

   *As implemented 2026-09-28 (natter#202 phase A):* NOT the Application Support folder as written above. `sockaddr_un.sun_path` is 104 bytes on Darwin (103 usable, verified against `<sys/un.h>`), and an Application Support path (`~/Library/Application Support/<bundle id>/…`) routinely exceeds that once a session-scoped subdirectory and a filename are appended. `DisplayChannel` instead takes a short, per-session directory the caller picks (a temp directory under `/private/tmp` in this phase's tests; the production caller's choice is phase B's problem) and creates it mode 0700 before binding the socket inside it mode 0600. `DisplaySocketServer.bind` throws a clear, typed error (`DisplaySocketError.pathTooLong`) rather than silently truncating a path that does not fit, so a caller that ignores this note finds out immediately rather than shipping a socket bound to the wrong path.
3. **A `NatterDisplay` module** turns tool calls into display commands and enters `SessionServer` through its own method. Its allowed edges in `architecture/modules.json` are `NatterProtocol` and `NatterSupport` only. The gate is extended so `NatterDisplay` can never gain an edge to `NatterApprovals`, and the approval door never imports `NatterDisplay`.
4. **Display commands go on the wire.** A new `ServerMessage` case carries each command with a stable panel id (#190's requirement), so any client renders it, a future phone client (natter#36) included. The Changes window becomes one renderer of these messages, not their owner.
5. **Auto-approved, off the approval path.** The display tools are listed in `--allowedTools` (`mcp__natter-display__*`), so the CLI never asks natter about them and they never reach `can_use_tool`. This answers #190's open question.
6. **One `present` tool carries narration and display together, and playback drives the timing.** A presentation is a panel plus a list of steps, each with a `say` and an optional display action (highlight lines, scroll to, switch file). natter speaks each `say` through the ordinary TTS pipeline and applies that step's action **when that step's audio starts playing** (the `spokenStart` event), not when it is queued. Simple tools stand beside it for display without narration: `show_diff`, `show_file`, `show_markdown`, `highlight`, `close`. Each returns a panel id.
7. **The voice outranks the display.**
   - A barge-in stops a presentation, and the tool result says how far playback got ("stopped during step 2 of 4"). The agent then knows what was actually heard (natter#17's idea, for this one case).
   - An approval announcement preempts a presentation: it is stopped, never paused under or interleaved with the announcement. No narrated step can play while an approval is pending, so presentation speech can never sit next to a question the voice-answer parser is listening for.
   - **Undecided (Hevi, 2026-09-28):** stop is what natter#204 builds for now, but whether an approval should instead *pause* a presentation and resume it after the answer is left open. The invariant that no narrated step plays while an approval is pending holds either way; only what happens after the answer would change.
8. **natter's reads obey the agent's read rules.** When a display tool reads a file (`show_file`, `show_diff` for a path), natter applies the conversation's `privateFolders` deny list and confines the read to the workspace, the same limits the agent's own Read tool has. Without this, `show_file("~/.ssh/id_ed25519")` would read through natter a file the agent itself is denied.

## Alternatives rejected

- **In-process SDK MCP tools on the existing stdio pipe.** This was the first proposal. It needs no extra process, but it shares the approval channel: the head-of-line blocking, the unenforceable separation and the review scope described above. Rejected by Hevi on 2026-09-28.
- **An HTTP MCP server inside the app on localhost.** The CLI would connect to it directly. It opens a network listener that any local process can reach, and it needs a token and port management anyway. Once natter runs as a server on another machine (natter#36), the CLI still will not talk to the display directly. It talks to the server, which relays over the natter protocol, which item 4 already provides.
- **Structured markers in the reply text** (a fenced block the harness strips out). This costs nothing to run, but the reply text *is* the voice channel. Every parse miss would be read aloud, and the markers would stream token by token when the display wants finished content (#190: "not streaming").
- **Separate tool calls per step** (`show`, then `highlight`, then `highlight`). Each tool call ends the model's message and costs a round trip of roughly 1–2 s. The narration stalls between steps, and a highlight can never land mid-sentence. The tools remain available for one-off display. Choreographed narration goes through `present`.
- **Timing highlights from estimated speech durations.** natter#191 was filed to collect the data for this. Driving the highlight from the step's own playback start needs no estimate and cannot drift. #191 stays useful for other purposes (latency telemetry, pacing), but this design does not depend on it.
- **The agent passing file contents instead of paths.** Tokens are cheap now, so this is affordable. It removes item 8's read, but the content is then whatever the agent says the file contains, which may not be what the file does contain. Showing the real file is the point. Paths, with the agent's own read rules applied, keep the display truthful.

## Consequences

- There is a second process to manage for each session, with natter#56's failure available to it (an MCP server lost mid-session). To keep that cheap, the subcommand is stateless and reconnects to the socket on every call. When the app is unreachable, the tool returns an error ("display unavailable"). The agent keeps talking and the conversation is otherwise unaffected. A display failure must never become a voice failure.
- The socket, the token and the subcommand are new attack surface on the local machine. The token is per session and never persisted, the socket is 0600, and the subcommand accepts only the display vocabulary.
- **The display tools see untrusted text.** Tool arguments are agent-written. Rendered markdown must not execute anything or load remote content, and links open only on an explicit click. Where a renderer comes from (vendor, fork or depend) is still the deliberate decision #190 asked for, and it is taken in the `show_markdown` issue, not here.
- `present` makes narrated speech arrive through a tool result as well as through reply text. The TTS pipeline gains a second source. Its ordering against reply text in the same turn needs its own rule: a presentation plays in full before reply text that follows it, unless a barge-in stops it.
- Approval-path code is not touched by this design, but items 7 and 8 are security properties. Each gets a `.security`-tagged test and an invariant card when it is enforced.
- Stable panel ids and display messages on the wire make displays replayable from a trace. Deciding whether display messages belong in `ConversationSnapshot` (so a reconnecting client sees open panels) comes with the second client, as for ADR 0017's edits.

## Order of work

Each step is an issue under natter#190:

1. natter#202: the channel. The `display-mcp` subcommand, the socket and the token, and `show_diff` end to end, from the agent to the Changes window.
2. natter#203: `NatterDisplay`, the wire messages and stable panel ids, and the architecture-gate rule.
3. natter#204: `present`, with highlights triggered at playback start, barge-in stop and progress reporting, and approval preemption.
4. natter#205: `show_file`, with the private-folder and workspace read rules.
5. natter#206: `show_markdown`, with the renderer dependency decision.

1 and 2 may land as one PR if 1 turns out small. 3 depends on both, and 4 and 5 depend on 2.
