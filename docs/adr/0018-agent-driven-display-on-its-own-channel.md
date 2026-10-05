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

   *As implemented 2026-09-28 (natter#202 phase A), corrected 2026-09-28 (phase B, owner review):* phase A's note here overstated the problem — worth recording exactly why, since the fix (a length guard, not a relocation) works either way. `sockaddr_un.sun_path` is 104 bytes on Darwin, 103 usable once the C string's NUL terminator is counted (verified against `<sys/un.h>`). The PRODUCTION path this decision actually describes is `<Application Support>/Natter/display/<8 hex chars>.sock` — for example `/Users/hevi/Library/Application Support/Natter/display/a1b2c3d4.sock`, 68 bytes, nowhere near the limit. It is deep TEST temp paths (`FileManager.default.temporaryDirectory`, which nests a long per-run UUID directory on this machine) that overflow — that was phase A's whole reason for using a short `/private/tmp/nd-…` directory in `DisplaySocketTests` instead. So: production binds inside `AppSupportLocator`'s directory (`~/Library/Application Support/Natter/display/`, created mode 0700), one 8-hex-character socket per session, mode 0600. **If a path does not fit anyway** (an unusually long username, a relocated Application Support), `DisplaySocketServer.bind` throws `DisplaySocketError.pathTooLong` rather than truncating silently, and phase B's caller (`VoiceSession`) treats that exactly like any other display-channel setup failure (decision below): the display channel is disabled for that session — logged/traced, the voice session proceeds unaffected, no fallback location is tried. Tests keep their short `/private/tmp` directories, which is a test-only accommodation, not a claim about where production binds.
3. **A `NatterDisplay` module** turns tool calls into display commands and enters `SessionServer` through its own method. Its allowed edges in `architecture/modules.json` are `NatterProtocol` and `NatterSupport` only. The gate is extended so `NatterDisplay` can never gain an edge to `NatterApprovals`, and the approval door never imports `NatterDisplay`.
4. **Display commands go on the wire.** A new `ServerMessage` case carries each command with a stable panel id (#190's requirement), so any client renders it, a future phone client (natter#36) included. The Changes window becomes one renderer of these messages, not their owner.
5. **Auto-approved, off the approval path.** The display tools are listed in `--allowedTools` (`mcp__natter-display__*`), so the CLI never asks natter about them and they never reach `can_use_tool`. This answers #190's open question.
6. **One `present` tool carries narration and display together, and playback drives the timing.** A presentation is a panel plus a list of steps, each with a `say` and an optional display action (highlight lines, scroll to, switch file). natter speaks each `say` through the ordinary TTS pipeline and applies that step's action **when that step's audio starts playing** (the `spokenStart` event), not when it is queued. Simple tools stand beside it for display without narration: `show_diff`, `show_file`, `show_markdown`, `highlight`, `close`. Each returns a panel id.
7. **The voice outranks the display.**
   - A barge-in stops a presentation, and the tool result says how far playback got ("stopped during step 2 of 4"). The agent then knows what was actually heard (natter#17's idea, for this one case).
   - An approval announcement preempts a presentation. The presentation **pauses**: it is never talked over or interleaved with the announcement. No narrated step can play while an approval is pending, so presentation speech can never sit next to a question the voice-answer parser is listening for.
   - **Decided (Hevi, 2026-09-28, amending the first draft's "stop"):** pause, then resume once the approval is answered, because "an approval is an interruption, not new focus normally". The interrupted step starts again from its beginning, since resuming mid-sentence is awkward to hear, and its display action is reapplied. Whatever the answer (allow or deny), the presentation resumes. A barge-in still stops it, as above. The tool result reports that a pause happened. Note that `present` is a blocking tool call, so an approval can arrive during one only from a tool call issued alongside it or from a background subagent.
   *As implemented 2026-09-28 (natter#204):* three things differ from the
   decision as written above, all settled for natter#204 on 2026-09-28.
   - **The pause is a hold at the step boundary, and nothing restarts.** "The
     interrupted step starts again from its beginning, … and its display
     action is reapplied" is replaced by: *no step is enqueued while an
     approval is pending* (`INV-PRESENT-no-step-enqueued-during-approval`). A
     step already enqueued plays to its end, the announcement queues behind
     it as it does behind reply audio, and the next step is enqueued once
     nothing is pending. The reason is mechanical: the speech epoch is the TTS
     pipeline's only cancel mechanism, and bumping it drops everything queued
     in the turn, so a step cannot be cut mid-sentence or pulled back out of
     the queue without muting the rest of the reply. Since step k+1 is
     enqueued when step k's audio starts, at most one step — the one already
     queued — plays after an ask lands, and it plays before the announcement.
     Neither display tool carries `readOnlyHint`, so the CLI runs the other
     tool calls of the same assistant message only after a presentation
     returns (verified against CLI 2.1.274 with a stub server, 2026-09-28):
     an approval from that message cannot land mid-narration at all, and the
     hold covers the remaining case, a background subagent's ask.
   - **The barge-in progress result cannot reach the agent.** natter answers
     the `present` call with "stopped during step k of N (barge-in)" before it
     interrupts the agent, but on the interrupt control_request the CLI sends
     `notifications/cancelled` to the MCP server within about 12 ms,
     synthesizes its own error tool_result ("The user doesn't want to proceed
     with this tool use…") and ends the turn with `terminal_reason:
     aborted_tools`; the server's late answer is discarded and never reaches
     the model (verified 2026-09-28, CLI 2.1.274). So the "what was actually
     heard" half of the first bullet of this item holds for the trace
     (`present.finish`) but not for the agent. Getting it to the agent needs
     another route — a follow-up issue, to be filed by the orchestrator of
     natter#204.
   - **No say-less steps in v1.** Every step has a non-empty `say` of at most
     240 characters, and a call has at most 8 steps; a step that only shows
     something is a `show_diff` call. The step's display action is one
     `showDiff` carrying an optional new-file `lines` range, not a separate
     `highlight` tool, because the client keeps only the latest display
     request and a step's file and range must arrive together. It shows in
     the same Changes panel `show_diff` uses, so no second panel id was
     needed. A step shows its effective file — its own `file`, else the
     call's — with its `lines` if it gives any, and a step that would show
     the same file and lines as the last one fired shows nothing new; the
     app re-reads the diff only when the path changes (or nothing has been
     read yet) and brings the Changes window up only when it is not already
     open (natter#204 QA, 2026-09-28), so a presentation does not re-run
     `git diff` or pull the window forward on every step.

8. **natter's reads obey the agent's read rules.** When a display tool reads a file (`show_file`, `show_diff` for a path), natter applies the conversation's `privateFolders` deny list and confines the read to the workspace, the same limits the agent's own Read tool has. Without this, `show_file("~/.ssh/id_ed25519")` would read through natter a file the agent itself is denied.
   - *As implemented 2026-10-03 (natter#205):* the rule lives in `NatterProtocol`'s `ReadScope`. `ReadScope.denyPaths` is the private-folder computation, moved out of `ClaudeCLIHarness.restrictionArguments` unchanged; `restrictionArguments` now calls it, and its output is byte-identical (`RestrictionArgumentsTests` passed unchanged). `ReadScope.resolve` is the read side: `realpath`, strictly inside the resolved workspace, and neither the requested nor the resolved path at or under a deny path. Every refusal gets one message, so a refusal never says whether the file exists. `show_file` is checked in `VoiceSession`'s display socket handler before anything reaches `SessionServer`, and again by the app before it reads, with a re-check of the opened file's own path. The card is `INV-DISPLAY-read-never-wider-than-agent`. `show_diff` for a path still reads through `git diff --relative` in the workspace, which confines it to the workspace. It does not apply the private-folder list. A changed file under a private folder inside the workspace would still show in the diff, and so would an untracked one, because `GitWorkspace` reads the content of up to 50 untracked, not-ignored files (read in `WorkspaceChanges.swift`, 2026-10-03; not tested). That was out of scope here and is left as a finding.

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
  - *Amended 2026-09-28 by ADR 0019:* display content renders in a contained web canvas, and scripts run there. "Must not execute anything" becomes "scripts run only inside ADR 0019's containment, and nothing loads from the network". Links still open only on an explicit click, after natter shows the URL. The renderer question is answered by vendored JavaScript libraries inside that sandbox, with no Swift package dependency.
- `present` makes narrated speech arrive through a tool result as well as through reply text. The TTS pipeline gains a second source. Its ordering against reply text in the same turn needs its own rule: a presentation plays in full before reply text that follows it, unless a barge-in stops it.

  *As implemented 2026-09-28 (natter#204):* the rule needed no code of its
  own. The steps are `.reply` utterances in the same FIFO pipeline, under the
  turn's epoch. Text the agent writes BEFORE the call in the same message is
  fully streamed before `tools/call` reaches the MCP server (verified
  2026-09-28), so its sentences are queued ahead of step 1 and play first; text
  AFTER the call can only be written once the call has returned, which is
  when the last step's audio has ended. The call itself is capped at 120 s
  (natter's own `PresentationLimits.wallClockCap`), under the 150 s that was
  verified to complete normally against CLI 2.1.274, whose own tool timeouts'
  defaults are unknown but above that.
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

*As implemented 2026-09-28 (natter#202 phases A+B):* 1 turned out small,
and both landed as one PR, in two chapters — phase A (the channel, in
isolation: `NatterDisplay`, `natter-display-mcp`, the launch flags, the
architecture-gate rule) and phase B (wiring it end to end: `VoiceSession`
owns one `DisplayChannel` per session, `SessionServer.showDisplay` assigns
the panel and broadcasts, the client fold reaches `AppModel`, which opens
and selects the Changes window). `show_diff` reaches the Changes window
exactly as decision 4 describes, resolving to one constant `PanelID.changes`
— there is exactly one display surface today, so no id-minting scheme was
needed yet; that question returns with `present`'s second panel (natter#204).
Every item under "Consequences" that this phase touches held: setup or
socket failure is traced and swallowed (never a voice failure), the token
is per-session and never persisted, and the display tools never reach
`can_use_tool` (`--allowedTools`'s server-level form, verified against real
CLI 2.1.274). Items 7 and 8's `.security` tests and invariant card are for
`present` and `show_file` respectively, when those land — this phase's own
security-relevant properties (the token check, the architecture gate's
forbidden pair) are `.security`-tested without needing a new invariant
card: the property fits an architecture-gate rule more naturally than the
card mechanism, which expects a `Sources/` symbol to grep for.

*As implemented 2026-09-28 (natter#210):* the paragraph above turned out to
be wrong about the card mechanism, not about the property. The owner
decided (2026-09-28) that a script-enforced property still gets a card —
cards are where someone looks for "what must never happen", and a security
rule missing from them gets lost even when a script, not a `Sources/`
symbol, is what actually enforces it. `docs/invariants/README.md` and
`scripts/check-invariant-refs.sh` gained a second `enforced_in`/`verified_by`
form for exactly this case: `scripts/<path>#name`, resolved against a
script's own declarations instead of a Swift file's. The forbidden pair now
has a card, `docs/invariants/INV-DISPLAY-no-approval-reach.md`, pointing at
`scripts/check-architecture.py#forbidden_pair_violations` (rule 9's logic,
pulled out into its own function so it has a name to point at and a
self-test — `scripts/test-quality-checks.py`'s `ForbiddenPairTests` — can
drive directly, including the transitive case a direct-edge check alone
would miss).

*As implemented 2026-09-28 (natter#204):* item 3, `present`, landed on its
own branch stacked on natter#210. The TTS pipeline's requests gained an id
and a dropped signal, so the display action fires at its own step's
`spokenStart` and a step that never plays ends the presentation instead of
leaving the call waiting. `NatterDisplay.PresentationScheduler` is the pure
rule-holder, hosted by `VoiceSession`, and approval state reaches it as one
Bool so the forbidden pair holds. The Changes window highlights the step's
lines and scrolls to them. Item 7's note above records what differs from the
decision as written.
