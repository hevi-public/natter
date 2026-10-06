---
id: INV-DISPLAY-read-never-wider-than-agent
title: natter never reads for display what the agent could not read
status: enforced
incident: none — design constraint from ADR 0018 item 8 (2026-09-28), carded when natter#205 gave natter its first read on the agent's behalf (`show_file`, 2026-10-03)
enforced_in: NatterProtocol/ReadScope.swift#resolve(_:workspaceDirectory:privateFolders:home:)
verified_by: NatterCompositionTests/VoiceSessionShowFileTests/forbiddenNeverReachesTheServer
last_verified: 2026-10-06 by test run (local), natter#233 (the archive, item added below); 2026-10-03 by test run (local), natter#205; every refusal mutation-checked the same day; the Workspace tab's read (item 4, natter#223) re-verified and mutation-checked 2026-10-03
---
## Why

`show_file(path)` makes natter, not the agent, read a file and put it on
screen. Without a rule, `show_file("~/.ssh/id_ed25519")` would read through
natter a file the agent's own Read tool is denied (ADR 0018 item 8, the
example it gives). The agent cannot change its own deny list, so a display
tool that read more widely than the agent would be a way around the
`privateFolders` rule the user set, steered by the agent. natter#46's
principle applies: nothing the gated agent controls may switch off anything
deterministic, and a path argument is something it controls.

The agent takes a path, never content, on purpose (ADR 0018, alternatives
rejected): showing the real file is the point, and agent-supplied text
could differ from what is on disk. So natter has to read, and the read has
to be no wider than the agent's.

## What is enforced, and how

**One deny list, two enforcers.** `ReadScope.denyPaths` (NatterProtocol)
computes the paths a conversation may never read: its `privateFolders`,
`~` expanded, standardised, and a folder skipped when the workspace lies
inside it. `ClaudeCLIHarness.restrictionArguments` (NatterAgent) calls it
for the agent's `Read(...)` deny rules and Seatbelt `denyRead`, and
`ReadScope.resolve` calls it for natter's own reads. It moved there from
`restrictionArguments` unchanged in natter#205, so the two cannot drift:
`RestrictionArgumentsTests`, `goldenPerCapability` included, passed
unchanged, and `NatterAgentTests/ReadScopeAgreementTests/sameDenyPaths`
(`.security`) asserts the launch flags deny exactly `denyPaths`' output for
the same inputs and that `resolve` refuses each.

*Added 2026-10-03 (natter#223):* the same list can be asked about a NAME, for a
path with no file to open, through `ReadScope.DenyList` (`covers(_:)`, and
`insideWorkspace`, the deny paths inside the workspace relative to it).
`resolve`'s own deny check goes through it (`permits`), and so does the
Workspace tab's git read (item 4 below), so a third caller cannot drift
either: `NatterProtocolTests/ReadScopeTests` asks it every question `resolve`
is asked, and requires the same answers. A name check follows no link in the
path it is given; it decides what to leave out, never what is safe to open.

**The read rule** (`ReadScope.resolve`). A path is readable for display only
when every one of these holds:

- there is a workspace, and both it and the file resolve under `realpath`
  (`..`, every symlink on the way and the last one followed);
- the resolved file lies strictly inside the resolved workspace, matched by
  whole path components (`/ws-other` is not inside `/ws`);
- neither the requested path (standardised, unresolved) nor the resolved
  one is at or under a deny path, in that path's own spelling or resolved;
- it is a regular file.

Every refusal is the same value with the same message,
`ReadScope.refusalMessage` ("that path is outside what this conversation may
read"), so a refusal never says whether the file exists.

**Where it runs.** Four places, each a test of its own (the fourth added
2026-10-03, natter#223):

1. **The display socket's handler in `VoiceSession`**
   (`VoiceSession.checkedForDisplay`), before the command reaches
   `SessionServer`. A refusal is the agent's tool error, and nothing is
   broadcast. The wire then carries the path relative to the resolved
   workspace (ADR 0019 item 8). Verified by this card's `verified_by`
   (`.security`), over the real socket.
2. **The app, again, before it reads** (`NatterApp`'s `WorkspaceFile.read`):
   `ReadScope.resolve` with the bound engine's workspace and private folders.
   It then opens the file `O_NOFOLLOW` and checks the descriptor's own path
   (`F_GETPATH`) with `ReadScope.permitsResolved`, the same rule for a path
   already resolved, so a folder swapped for a link between the check and
   the open is caught. A refused read shows a fixed sentence, never content.
   Verified by `NatterCompositionTests/WorkspaceFileReadTests` (`.security`).
3. **The rule itself**, against a corpus in `RestrictionArgumentsTests`'
   shape: `NatterProtocolTests/ReadScopeTests` (`.security`). It covers the
   private folder and its subtree, `..` escapes, a link out of the workspace
   (file and folder), a link into a private folder, a private folder's path
   leading back into the workspace, prefix siblings (`/ws` vs `/ws-other`,
   `~/.ssh` vs `~/.sshx`), absolute paths, a workspace inside a private
   folder winning, both `/private` spellings, and missing vs forbidden.
4. **The Workspace tab's git read** (`GitWorkspace.read`, natter#223). natter
   runs `git diff` and `git ls-files` itself, and the agent steers what they
   find: it edits files and creates untracked ones, and with a shell it may
   create links (not verified under the sandbox profile, 2026-10-03). Until
   natter#223 the result was shown whole; ADR 0018 item 8 recorded the finding
   on 2026-10-03. Three mechanisms, one rule:
   - *Tracked changes, deletions and renames.* git is told to leave the private
     folders inside the workspace out of every diff, with
     `:(exclude,literal,icase)<folder>` pathspecs built from
     `DenyList.insideWorkspace`, including both halves of the no-HEAD
     fallback, so the hunks are never produced. The parsed entries are then
     checked once more with `DenyList.covers`; an entry renamed from a private
     folder is dropped whole.
   - *Untracked files.* Names come from `ls-files -z`, so they are exact. One
     under a private folder is dropped before anything opens it and does not
     count toward the 50-file read limit. Every other file is opened through
     `WorkspaceFile.read` (item 2), which follows links: a link to a private
     file, or out of the workspace, is listed as binary with no lines.
     `Data(contentsOf:)`, used until then, followed it and showed the target:
     verified 2026-10-03, the links test run against the old reader shows
     `PRIVATE-KEY` (a link to a file in the private folder) and `PRIVATE-SSH` (a
     link to a file in a private folder outside the workspace) as added lines.
   - *The folders travel with the workspace.* `AppModel.bindEngine` hands both
     to `WorkspaceChanges.setDirectory(_:privateFolders:)`, from the same
     config and at the same moment as `show_file`'s; a change of either drops
     what was read and reads again, and a read still in flight is discarded.
   Verified by `NatterCompositionTests/WorkspacePrivateFoldersTests`
   (`.security`, against a real repository in a temp folder, asserting on
   everything the tab would show and not only on paths): tracked, staged and
   deleted files, a folder deleted outright, untracked files and the refresh
   fingerprint, links in and out of the workspace, the read limit, a prefix
   sibling, a workspace inside a private folder, both rename directions, a
   glob-character and an accented folder (with the files a glob would wrongly
   hide), a `~` against a given home (and a link into it), a private path that
   is one file, a private folder that is itself a repository, a subfolder
   workspace, no HEAD (each half of the fallback has an entry only its own
   pathspec keeps out), case drift (only on a case-insensitive volume), an
   agreement test (the tab shows exactly the changed paths `DenyList` does not
   cover), the parsed-entry check on hand-built entries, `WorkspaceChanges`
   re-reading on a folders-only change, and `AppModel` binding and rebinding the
   folders with the page's own payload checked. `ReadScopeTests` asks `DenyList`
   itself the same questions as `resolve`, including a workspace written as a
   link to its folder.

   *Omitted, not listed by name (decided 2026-10-03).* A name is itself
   something the user put a folder out of reach to keep. A listing would need
   a status of its own in the `diff` template's closed set (NatterCanvas, a
   boundary the page's sandbox relies on) and a second, unfiltered git run,
   which also prints both sides of a rename. Omitting needs neither, and a
   change under a private folder then does not move the refresh fingerprint,
   so it neither re-reads nor opens the window, which is right when there is
   nothing to show. The agent's own Glob can see names, so listing one would
   have been acceptable; this is the more conservative of two acceptable
   choices, and its cost is below.

Mutation-checked on 2026-10-03 (natter#205), each reverted. These mutations
each failed the named tests:

- containment off: the `..`, link-out, prefix-sibling, absolute and
  end-to-end tests;
- the resolved path not deny-checked: the link into a private folder, the
  re-check, and end-to-end;
- the requested path not deny-checked: the private path leading back;
- deny paths not resolved: the link into a private folder, the re-check, and
  end-to-end;
- a prefix match instead of a component match: prefix siblings and the
  agreement test;
- the regular-file check off: the folder case;
- a distinct message for a missing file: end-to-end;
- the VoiceSession check off: end-to-end;
- `restrictionArguments` ignoring the workspace: the agreement test and two
  `RestrictionArgumentsTests`;
- the app skipping `resolve`: the private path leading back;
- the app skipping the re-check: the swapped-folder test.

*Mutation-checked on 2026-10-03 (natter#223), item 4 and `DenyList`, each
reverted.* Thirty mutations on the final tests: twenty-nine fail at least one
test, and the thirtieth is the old-suite check in the fifth bullet. Two earlier
passes left survivors, each a layer covering for another, and the tests were
changed until each was caught: dropping the pathspec from the no-HEAD fallback
(the test had only plain names, which the parsed-entry check drops), dropping
`literal` (a non-literal `pri[v]ate` still matches the literal folder and only
the file called `private`, so the test needed such a file), and dropping the
workspace's other spelling from `DenyList` (it takes a real link in the
workspace's ancestry, which `ReadScopeTests` now has). Tests are
`WorkspacePrivateFoldersTests` unless named.

- Pathspec exclusions off, parsed-entry check on: 7 fail (the fingerprint, the
  glob and accent folders, case drift, both renames, no HEAD, the agreement
  test). The plain-named tracked and deleted tests stay green, because the
  parsed-entry check covers them. Both off: 17 fail, every tracked-channel
  test, and the untracked ones stay green.
- The parsed-entry check off alone: only its own test, on hand-built entries,
  fails. By design: git's pathspec already keeps out everything an end-to-end
  test can build, so the check is a second line proven on its own. The same
  for dropping a rename's old name from it.
- No pathspec on the HEAD diff only: 6 fail. On the no-HEAD fallback: 1, and 1
  each for its unstaged and its staged half alone (each half has an entry only
  its own pathspec keeps out). The pathspec without `icase`: case drift. Without
  `literal`: the glob and accent test.
- Untracked names under a private folder not dropped: 7 fail. Counted toward the
  50-file read limit before they are dropped: 1. `Data(contentsOf:)` for
  untracked files again: the links test (the target's line shows) and the `~`
  test's link.
- `home` ignored by `GitWorkspace.read` for the deny list, or not passed to the
  untracked read: the `~` test. Against the suite as it stood before that test,
  the first of these passed every test, which is why the test exists.
- `setDirectory` ignoring a change of folders alone: 2 (`WorkspaceChanges` and
  `AppModel`). `refreshNow` reading with no folders: 2. `AppModel` binding none
  to the tab: 1. `hidesPrivateFolders` always false: 1. `AppModel` binding none
  for `show_file`, in lines this change edited: `AppModelShowFileTests`' refusal
  test.
- `DenyList`, in `ReadScope.swift`: a prefix match instead of a whole-component
  match, 13 tests across `NatterProtocolTests`, `NatterCompositionTests` and
  `NatterAgentTests`; no resolved spellings, 7; `insideWorkspace` from the first
  workspace spelling only, 2; the short route taken for every name, 6; the short
  route ignoring a covered workspace, 1; a relative name with no workspace not
  covered, 1; no other spelling in `candidates`, 1; `..` taken for a plain
  component, 1; no `.` for a covered workspace, 1.

## Where this does not hold

- **The agent's Read tool is not confined to the workspace; natter's display
  read is.** That is narrower than the agent, not wider, and is what ADR
  0018 item 8 asked for.
- **natter may refuse what the agent's Read allows.** `resolve` checks the
  resolved path against the deny list too, so a workspace that reaches a
  private folder through a symlink (say `~/proj` linking into `~/Documents`)
  is refused for display. Whether the CLI's own Read follows links before
  matching its deny rules was not verified (2026-10-03). Stricter is the safe
  direction.
- **Size and type are not part of this property.** A file over 256 KiB, or
  one that is not UTF-8 text, is readable under the rule but shown as a fixed
  sentence (`WorkspaceFile`), a display choice, not a security one.
- **`O_NOFOLLOW` and the descriptor re-check overlap.** Removing
  `O_NOFOLLOW` alone fails no test, because the re-check refuses the same
  case. It stays as a cheap first line.
- **A remote client** (natter#36) is not covered: the app reads from the
  workspace it shares with the server, as ADR 0019 item 8 says.

*Added 2026-10-03 (natter#223), for the Workspace tab (item 4):*

- **Omitted, not listed.** The tab cannot say that a private file changed.
  ADR 0017's "shows all uncommitted changes" is amended to say so, and with a
  private folder inside the workspace an empty tab reads "Nothing outside its
  private folders differs from the last commit." (view code, not rendered or
  launched, 2026-10-03). Listing the name with a fixed status stays open, as
  a question for the owner.
- **A rename across a private folder's edge is not paired.** git pairs only
  what its pathspec leaves in, so the public side shows as an ordinary new
  file (rename out: the file as it is now, readable where it is) or an
  ordinary deletion (rename in: what HEAD holds at the public path), and the
  private side not at all (`WorkspacePrivateFoldersTests`, Apple Git 2.54,
  2026-10-03). That the agent could read the blob HEAD holds, through git, was
  not verified.
- **`UnifiedDiff` can misname a file whose path git quotes.** For a deleted,
  binary or pure-rename entry it falls back to the `diff --git` line, and git
  quotes a name with a non-ASCII byte: a file deleted under `Données/` arrived
  as `FileDiff(path: "\"a/Donn\303\251es/...\" \"b/...\"", .deleted)` with its
  removed line, when the pathspec was disabled (2026-10-03). That is why git
  does the matching and the parsed-entry check is only a second line: it
  cannot see such an entry. Not fixed here (DiffViewKit); the Workspace list
  shows such a file under the same misnamed path.
- **Case.** `DenyList.covers` compares names by case-sensitive component. On a
  case-insensitive volume `resolve` still gets case right for a file that
  exists, because `realpath` writes the on-disk case (verified 2026-10-03);
  a name has no such help. The tracked diff's `icase` pathspec covers git
  recording one case and the disk another (`caseDrift`, which runs only on a
  case-insensitive volume). On a case-sensitive volume `icase` also leaves out
  a sibling that differs only by case: stricter than the agent's rule.
- **A workspace that reaches a private folder through a link shows nothing.**
  `~/proj` linking into `~/Documents/proj` gives `insideWorkspace == ["."]`,
  the wholesale refusal `resolve` already gives `show_file` there, so the tab
  is empty. Stricter than the agent's own Read may be (the CLI's handling of
  links was not verified, 2026-10-03). Whether "workspace wins" should extend
  to the resolved spelling, for both, is a question for the owner.
- **The page keeps its last document until the next read renders over it.**
  The tab's state is dropped at once when the folders change and a progress
  indicator shows, but `DiffCanvasPanel` keeps the document it was last given
  until the read that change starts replaces it, a fraction of a second later.
  Not tested (view code).
- **A refusal that is not by name is listed.** An untracked link out of the
  workspace or into a private folder, a dangling link, a FIFO or a directory (a
  nested repository) is listed as binary with no lines, which is what an
  unreadable untracked file always was. Only its own name shows, never its
  target's.
- **A name check follows no link, and does not need to for what git hands
  over:** git lists an untracked link as the entry itself, refuses a path
  beyond one (`fatal: pathspec 'linkdir/key.txt' is beyond a symbolic link`),
  and diffs a tracked link as its target's path text (verified 2026-10-03,
  Apple Git 2.54). The link's target path is therefore visible in a diff; its
  contents are not.
- **Committed content is also in `.git`.** This item covers natter's reads.
  Whether the agent's own Bash can read a committed private file through
  `git show` was not verified (2026-10-03); if it can, a private folder is not a
  boundary for tracked files against the agent, whatever natter shows.

## Added 2026-10-06 (natter#233): the archive is a fifth place natter holds what it read

An archived `show_file` panel is persisted (ADR 0019 item 5, "As decided
2026-10-06"): `CanvasArchiveStore` writes natter's own read of the file, as text,
to `Natter/display-archive/<conversation id>.json`, and brings it back after a
relaunch. A copy of a workspace file that outlives the file's readability is
the widening this card exists to prevent, so the same deny list is asked again
on the way back in:

- **On the way back.** `ArchivedCanvasPanel.persistenceProblem`
  (`NatterPersistence/CanvasArchive.swift`) asks `ReadScope.DenyList.covers`
  about the panel's path against the conversation's workspace and private
  folders AS THEY ARE NOW (`AppModel.bindEngine` passes the same pair
  `show_file` and the Workspace tab use). A panel read under another workspace
  is dropped too, since a relative path means nothing against another folder.
  The rule is one function, used before a write and after a read, so the two
  cannot drift.
- **The copy leaves the disk.** `CanvasPanels.attach` rewrites a file that held
  a failing panel without it, at once, so the text is not left behind.
- **What is never written.** A refused, binary or too-large read is a fixed
  notice naming a path; it carries no content and a refused one would write
  down a name the user kept out of reach, so only `code` panels with file text
  are kept. The `diff` template is never kept.
- **Where it sits.** `~/Library` is a default private folder, so the agent's
  Read is denied the archive unless the user removed that entry, and
  `conversations.json` beside it already holds every transcript.
- **Accepted:** the kept text is a snapshot that outlives edits to, and
  deletion of, the file.

Verified by `NatterPersistenceTests/CanvasArchiveFileReadsTests`,
`NatterCompositionTests/CanvasPanelArchiveFileReadTests` and
`AppModelCanvasArchiveFileReadTests` (all `.security`), 2026-10-06 by test run
(local), natter#233. Mutation-checked the same day, each reverted: the deny
list not asked, the workspace not compared, a notice-only panel kept, the diff
template kept, `bindEngine` passing no private folders, and `attach` not
rewriting the file; the PR body has the table. The card's `enforced_in` stays
`ReadScope.resolve`; this item's enforcer is
`CanvasArchive.swift#persistenceProblem`, which the checker's one-path field
cannot also name.
