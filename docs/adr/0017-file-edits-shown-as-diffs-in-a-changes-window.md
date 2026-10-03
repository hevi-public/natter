---
status: proposed
date: 2026-09-27
deciders: Hevi (direction: "a diff view, in a different panel"), with Claude
---
# 0017. The agent's file edits are shown as diffs in a separate Changes window, built from the tool call's own input

*Amended 2026-09-28 by ADR 0019:* the Changes window becomes the Display window. The workspace diff renders through the web canvas's `diff` template, fed the same parsed data, and this ADR's SwiftUI diff rendering (`DiffViewKit`'s views) retires once the template reaches parity. The git reading, the parsing and the decisions below stand.

*As implemented 2026-10-03 (natter#214):* both tabs, Workspace and Agent edits, render through the `diff` template, and DiffViewKit's SwiftUI views are deleted. The per-call edit list, newest first and following the newest until a row is picked, is kept in the template. The native "Reveal in Finder" button is not: the page cannot tell natter which file is selected.

*Amended 2026-10-04 by natter#228:* the **tabs** this ADR and its 2026-09-28 amendment name are no longer tabs. The Display window is a sidebar list, with Workspace and Agent edits as its two pinned rows at the top; what each one shows, and every decision below about how it is read, are unchanged. The reasoning is in ADR 0019 item 5's natter#228 note. Read "tab" below as "row".

*Amended 2026-10-03 (natter#223):* the Workspace tab no longer shows *all* uncommitted changes, which the amendment of 2026-09-28 below said it does. What lies under one of the conversation's private folders inside the workspace is left out: not read, not diffed, not named. It is the rule natter's other reads for the display follow (ADR 0018 item 8). Untracked files are opened through `WorkspaceFile.read` instead of directly, so a link in the workspace is followed only to a file the rule allows; the 50-file and 256 KB limits stand, and a private untracked file does not count toward the 50. The cost is that the tab cannot say a private file changed, and with a private folder inside the workspace an empty tab reads "Nothing outside its private folders differs from the last commit." instead of "The workspace matches its last commit."

## Context

Natter can only speak. natter#190 (2026-09-26) sets the direction: a second, additive display channel beside the voice, which stays untouched. It asks for a separate window rather than a pane, stable ids from the first version, finished content rather than streamed, and no weakening of the approval path. Its first phase is a general markdown `show` tool.

On 2026-09-27 Hevi asked for a diff view specifically, "in a different panel", pointing at #190's direction. The diff is the most useful thing to show in a voice session about code: an edit read aloud is useless, and a one-line `[edit notes.md…]` row says nothing about what changed.

Two things were already true of the code (verified in `ClaudeCLIHarness.swift` and `ConversationReducer.swift`, 2026-09-27). The CLI's `assistant` line carries each `tool_use` block's complete `input` and its `id`. And the reducer already emits a `ToolActivity` for every tool call. So an edit's content was reaching the adapter and being dropped there.

## Decision

1. **The source is the tool call's input, not the file.** `ClaudeFileEdit` (NatterAgent) reads Edit, MultiEdit and Write inputs into a `FileEdit` (NatterProtocol): the path, and one `old → new` replacement per edit, with Write as a replacement from empty text. It rides the existing `HarnessEvent.toolUse` and `ToolActivity` as an optional field. No new message kind and no new tool.
2. **Its id is the harness's `tool_use` id.** That is the stable id #190 requires, and it already exists.
3. **The client keeps the edits outside `Projection.State`.** `ConversationSnapshot` does not carry them, and the snapshot-fallback equivalence compares `State`. They reach the app through `ClientViewState` and `ConversationViewModel`, with their own revision counter (H7's rule).
4. **The window is a single SwiftUI `Window` scene, "Changes".** It follows the selected conversation and lists that conversation's edits newest first, showing the selected one as a unified diff. It opens from a toolbar button with a count badge, or with ⇧⌘D. It never opens by itself.
5. **The diff is `DiffViewKit`, a dependency-free leaf.** It uses the standard library's `CollectionDifference` for matching and adds only the walk into unified rows. Like `TranscriptViewKit` it is pure SwiftUI and never sees a wire type.

## Alternatives rejected

- **Read the file and diff the real contents.** This would give true line numbers and surrounding context. But the `tool_use` line arrives before an approval is answered, and an auto-approved edit may already be running, so any read races the edit it describes. A diff that is sometimes before and sometimes after is worse than a snippet that is always exactly what was asked for. The snippet's line numbers are labelled as snippet-relative.
- **Build #190's general `show` tool first and render diffs through it.** That needs natter to expose a tool to the CLI (an MCP server; see natter#151 for why natter is not yet an MCP participant). It also needs an answer to #190's open auto-approval question, and the model would have to restate every edit it has already made. The edit is already on the wire, so re-sending it through a second channel would give the same content two producers.
- **Render the diff inline in the transcript.** #190 already ruled this out. Tall rows of varying height are exactly what `INV-LAYOUT-loop` guards, and a second renderer of the same data is what `INV-TRANSCRIPT-one-producer-per-row` forbids.
- **An inspector pane or split in the main window.** #190 rules this out too: it cramps the chat and cannot move to another monitor.
- **Carry edits in `ConversationSnapshot` so a reconnecting client has them.** This is the right end state once there is a second client (natter#36). With one in-process client today, a client catches up by snapshot only when it is created, so it would mean new server-side state for a case that does not occur yet. It is left as a consequence below.
- **A diff library.** `Package.swift` has no external dependencies, and #190 asks that the first one be a deliberate choice. `CollectionDifference` is enough for line diffs.

## Consequences

- Edits live only for the session that saw them. A relaunched app, or a restored conversation, shows none of the earlier ones. Persisting them was deferred, then decided against for now (see Consequences, 2026-09-28).
- A MultiEdit with any malformed replacement is dropped whole rather than shown in part. An edit without a `tool_use` id is dropped too, because nothing could address it later.
- Subagent edits are not shown. The adapter skips lines with `parent_tool_use_id`, as it already did for the transcript line.
- NotebookEdit and other file-touching tools (Bash `sed`, for example) are not shown. Only calls whose input *is* the change can be shown this way.
- The approval card does not link to the diff. Doing so would put the change on the approval path (`docs/SECURITY-REVIEW-CHECKLIST.md`), which this slice deliberately stays off. Since the window is open beside the card, the user can already look before answering.
- `HarnessEvent.toolUse` gained an associated value. Pattern matches on it name four bindings now.

## Amendment, 2026-09-28: the working tree is the primary source

**What happened.** On 2026-09-28 Hevi tried the first build. The agent rewrote the README with a Bash command (a `the` → `train` substitution across 51 lines), and the Changes window stayed empty. That was the design working as written: the Consequences above listed Bash edits as not shown. The call was wrong for this agent, which uses the shell as freely as it uses Edit. The tool-call input is exact but incomplete.

**Decision.** The window's default tab, **Workspace**, is now the conversation workspace's `git diff`:
- It covers staged and unstaged changes against `HEAD`, plus untracked files shown as new.
- Paths are relative to the workspace (`--relative`).
- Line numbers are the file's real ones.

It is read by the app (`GitWorkspace`, NatterApp) with `/usr/bin/git --no-optional-locks`, so a refresh never takes `index.lock` from the agent. The refresh is event-driven, with no polling. Every transcript update schedules one, coalesced over 600 ms: every tool call and reply moves the transcript, so the diff is re-read as the agent works and after it finishes. The window also refreshes when it appears and from a button.

The per-call view from the original decision stays as the second tab, **Agent edits**. It is still the only one that can show an edit before an approval lets it run.

**Open automatically.** Hevi's answer to the PR's question was "should be configurable". So it is `AppPreferences.openChangesAutomatically`, off by default, set from a checkbox in the window and from View ▸ Open Changes Automatically. When it is on, the window opens the first time the workspace diff *changes* after the conversation's workspace was first read. A tree that was already dirty when the chat opened does not open it, and the window is never re-fronted while it is already showing.

**Alternatives rejected.**
- *Snapshot files before each Bash call and diff after.* This needs to know which files a command will touch, and it cannot.
- *Poll git on a timer.* It costs a git run every few seconds for a window that is usually closed. The transcript already signals every moment the agent acts.
- *Run git through the server.* Today there is one in-process client on the same Mac as the workspace. Once the workspace moves server-side (natter#30), this reader belongs there, behind the protocol, and the window would show what the server sends.

**Consequences.**
- The Workspace tab shows *all* uncommitted changes, including the user's own and ones made before the conversation, not only the agent's. Anything else would need a baseline to be taken, and to survive, per conversation.
- A workspace that is not a git repository gets a message instead of a diff. The Agent edits tab still works there.
- Untracked files are read only up to 50 files and 256 KB each. Beyond that, or when a file is not UTF-8 text, it is listed as binary.
- **Edits do not survive a relaunch. Decided by Hevi on 2026-09-28**, once the window worked. The Agent edits list stays in memory for the session. The Workspace tab already shows the real current state after a relaunch, and a restored edit list would go stale as soon as the files change again. If it is ever wanted, it goes into the conversation record, not the snapshot.
