---
id: INV-COPILOT-private-folder-never-asked
title: A Copilot ask that names a path in a private folder is refused by the harness and never put to the user
status: enforced
incident: none — design constraint from ADR 0023 decision 5 (2026-12-02), carded with the code that introduced it
enforced_in: NatterAgent/CopilotACPSession.swift#touchesPrivateFolder(_:)
verified_by: NatterAgentTests/CopilotACPSessionTests/privateFolderNeverAsked
last_verified: 2026-12-02 by test run (local); mutation-checked the same day (the refusal removed, the test failed, the code restored)
---
## Why

A private folder (`ChatConfig.privateFolders`: `~/Documents`, `~/.ssh` and
the like) is a place the agent must not read at any capability level. Under
Claude that is the CLI's own deny rule plus the sandbox. Under Copilot the
launch flag `--deny-tool=read(<folder>)` stops Copilot's file tools, and,
measured on 2026-12-02 against CLI 1.0.119, does not stop a shell command:
`cat <folder>/plan.txt` raises a path ask ("Access paths outside trusted
directories", kind `read`, the path in `rawInput.path`) which, passed on,
would be an ordinary approval. Spoken approvals are answered quickly and by
voice. "Read plan dot t x t?" answered "yes" must not be the way a private
file is read.

## What is enforced, and how

`CopilotACPSession`, on every `session/request_permission`, collects the
paths the ask names (`CopilotToolCall.read(ask:earlierTitle:)`) and, if any
of them equals or lies under a private folder, answers `reject_once` itself
and emits no `permissionAsk`. Nothing above the harness learns there was an
ask, so no rule, no voice answer and no always-allow can grant it. A path is
checked as given and as `realpath` resolves it, because a link inside the
workspace may lead into a private folder. The deny list is
`ReadScope.DenyList`, the same one the launch flags and `show_file` use, so
a workspace that itself lies inside a private folder is not refused.

`privateFolderNeverAsked` replays two real captures, one where the path ask
comes from Copilot's file tool and one where it comes from a shell `cat`,
with the folder marked private, and expects no ask and one `reject_once`.
`otherPrivateFolderStillAsks` is the control: a different private folder,
and the same capture is asked as usual.

## Where this does not hold

The refusal sees only what the ask names. Measured on 2026-12-02:

- A shell command that builds the path (`d=$(printf …); cat "$d/plan.txt"`)
  was asked as a path ask naming the literal prefix, which is not inside
  the private folder.
- One that decodes it (`cat "$(echo … | base64 -d)"`) was asked as an
  ordinary shell ask, naming no path.

Neither ran unasked, and both reach the user as ordinary approvals; a user
who says yes lets the file be read. So under Copilot a private folder is a
hard boundary for the file tools and for a command that names the path, and
no more than an approval for a command that hides it. A shell sandbox would
close this; ADR 0023 lists it as follow-up.

This card also says nothing about writes: the deny rules passed are `read`
rules, and an edit ask naming a private path is refused only because the
same path check runs on every ask.
