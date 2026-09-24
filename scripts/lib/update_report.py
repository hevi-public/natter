#!/usr/bin/env python3
"""The parts of scripts/update-app.sh that can lie quietly (issue #127 §5).

Three things in an "update the app and tell me what changed" script can be
wrong without anyone noticing, and all three are parsing:

  - The landed-changes report. A commit that classifies wrong silently drops a
    PR or an issue from the list, and the list is the entire reason #127 is
    worth writing rather than aliasing three commands ("you were on 93f318e,
    now on 1d15b03; #48, #103 and #113 landed"). A short report looks exactly
    like a correct one.
  - The fast-forward verdict. #127 requirement 2 says the script must never
    resolve anything, so "behind" and "diverged" have to be told apart — and
    the difference is two integers in an order that is easy to swap.
  - The build stamp. make-app.sh writes NatterBuild* into the bundle's copy of
    Info.plist; a misread here reports the wrong commit as installed, which is
    the #87 failure the script exists to prevent.

So they live here, in Python, rather than in the shell: this repository already
runs python3 for scripts/check-architecture.py, scripts/gen-module-graph.py and
scripts/permission_driver.py, and CI already invokes the first of those — so a
unittest beside them (scripts/test-update-app.py) costs no new machinery, which
a bash test framework would. Chosen by Hevi, 2026-09-18: "Should we use Python?
We already use it, and it's testable."

Python stdlib only. No third-party imports, no venv: this runs before anything
is built and must work on a fresh clone.

NOTHING HERE SHELLS OUT TO GIT. Every function takes the command's OUTPUT as
input — `git log --first-parent`'s lines, `git rev-list --left-right --count`'s
two numbers — so the test asserts on real strings instead of building throwaway
repositories. update-app.sh owns the imperative half: git, make-app.sh, pgrep,
open, and the question it puts to the owner before quitting a live session.

Exit 0 when the answer exists, 1 when it honestly does not (no stamp, no
conversation list); usage errors exit 2, matching the repo's exit contract.
"""

import argparse
import json
import os
import plistlib
import re
import sys
import time

# The five keys make-app.sh writes into dist/.next/Natter.app/Contents/Info.plist
# immediately before codesign (the seal covers Info.plist, so the write has to
# precede signing and then survives by definition).
STAMP_COMMIT = "NatterBuildCommit"
STAMP_DIRTY = "NatterBuildDirty"
STAMP_BRANCH = "NatterBuildBranch"
STAMP_CONFIG = "NatterBuildConfig"
STAMP_DATE = "NatterBuildDate"

# Three commit shapes appear on this repository's first-parent history, all
# three read off `git log --first-parent main` on 2026-09-18:
#
#   "Merge pull request #120 from hevi-public/claude/issue-113-land-the-…"
#       a dev-loop branch — PR and issue both readable
#   "Merge pull request #130 from hevi-public/refactor/rearchitecture-2026-09"
#       a hand-made branch — PR only; the tip 6d62112 is one of these
#   "README: how to build, run, and rebuild the app"
#       a bare first-parent commit (781597e) — neither
#
# The branch half matches anything on purpose rather than a slug pattern: a
# branch name nobody anticipated must still yield its PR number, because the PR
# number is the thing a human can go and read.
MERGE_RE = re.compile(r"^Merge pull request #(\d+) from [^/\s]+/(\S+)\s*$")
ISSUE_BRANCH_RE = re.compile(r"^claude/issue-(\d+)-")


def classify(subject):
    """(pr, issue) for one commit subject; either may be None."""
    match = MERGE_RE.match(subject)
    if not match:
        return None, None
    pr = int(match.group(1))
    branch = ISSUE_BRANCH_RE.match(match.group(2))
    return pr, (int(branch.group(1)) if branch else None)


def parse_log(text):
    """`git log --first-parent --reverse --format=%h|%s` into commit dicts.

    Split once: a commit subject may contain a pipe, and truncating one at the
    first `|` would quietly corrupt the report rather than fail it.
    """
    commits = []
    for line in text.splitlines():
        line = line.rstrip("\n")
        if not line.strip():
            continue
        sha, _, subject = line.partition("|")
        pr, issue = classify(subject)
        commits.append({"sha": sha.strip(), "subject": subject.strip(),
                        "pr": pr, "issue": issue})
    return commits


def format_report(commits, from_label, enrich=None):
    """The "what landed" block, oldest first.

    `enrich` is an optional {"130": {"title": ..., "issues": [113]}} map,
    built by load_enrich from whatever `gh pr view` produced — when gh happens
    to be installed and authenticated. It is enrichment and nothing more: THE REPORT MUST NEVER
    FAIL THE UPDATE (#127 §3), so a numbers-only report is a complete one and
    an absent map changes only the prose in the last column.

    gh's closingIssuesReferences beats the branch name where both exist — a
    branch only ever knew the one issue it was named after, while a PR can
    close several.
    """
    enrich = enrich or {}
    if not commits:
        return "nothing has landed since %s.\n" % from_label

    rows = []
    issues = []
    prs = 0
    for commit in commits:
        pr = commit["pr"]
        text = commit["subject"]
        commit_issues = [commit["issue"]] if commit["issue"] else []
        if pr is not None:
            prs += 1
            extra = enrich.get(str(pr)) or {}
            if extra.get("title"):
                text = extra["title"]
            if extra.get("issues"):
                commit_issues = [int(n) for n in extra["issues"]]
        issues.extend(commit_issues)
        rows.append("  %-9s %-7s %-9s %s" % (
            commit["sha"],
            "#%d" % pr if pr is not None else "-",
            ",".join("#%d" % n for n in commit_issues) if commit_issues else "-",
            text))

    # "changes", not "commits": these are first-parent entries, so one row is
    # one merged branch. `git status`'s "behind by 67 commits" counts every
    # commit inside those branches, and printing both numbers as "commits" two
    # lines apart reads as a contradiction.
    plural = "" if len(commits) == 1 else "s"
    pr_plural = "" if prs == 1 else "s"
    out = ["%d change%s landed since %s (%d PR%s):" % (
        len(commits), plural, from_label, prs, pr_plural)]
    out.append("  %-9s %-7s %-9s %s" % ("commit", "PR", "issue", "what"))
    out.extend(rows)
    if issues:
        seen = []
        for number in issues:
            if number not in seen:
                seen.append(number)
        out.append("issues: " + ", ".join("#%d" % n for n in seen))
    return "\n".join(out) + "\n"


def ff_verdict(counts_text):
    """(verdict, ahead, behind) from `git rev-list --left-right --count A...B`.

    git prints "<left>\t<right>": left is what A has and B does not, right is
    the reverse. Called with A=the local branch and B=its upstream, so left is
    "ahead" and right is "behind" — the order this repository's update flow
    depends on, and the one worth a test rather than a comment.

    `diverged` and `ahead` both mean the script stops: it never resolves
    anything and it never pushes.
    """
    parts = counts_text.split()
    if len(parts) < 2:
        raise ValueError("expected two counts, got %r" % counts_text)
    ahead, behind = int(parts[0]), int(parts[1])
    if ahead and behind:
        verdict = "diverged"
    elif ahead:
        verdict = "ahead"
    elif behind:
        verdict = "behind"
    else:
        verdict = "current"
    return verdict, ahead, behind


def read_stamp(plist_path):
    """The NatterBuild* keys from a bundle's Info.plist, or None.

    None covers "no bundle", "no plist", "unreadable plist" and "a bundle built
    before #127 existed" alike, because the caller says the same thing about
    all four: it cannot tell you what is installed. plistlib rather than
    PlistBuddy so this stays a pure function of a file.
    """
    try:
        with open(plist_path, "rb") as handle:
            plist = plistlib.load(handle)
    except (OSError, ValueError):
        return None
    if STAMP_COMMIT not in plist:
        return None
    return {
        "commit": str(plist.get(STAMP_COMMIT, "")),
        "dirty": bool(plist.get(STAMP_DIRTY, False)),
        "branch": str(plist.get(STAMP_BRANCH, "")),
        "config": str(plist.get(STAMP_CONFIG, "")),
        "date": str(plist.get(STAMP_DATE, "")),
    }


def format_stamp(stamp):
    """One line naming the installed build, for `update-app.sh` status.

    The dirty flag is shouted rather than abbreviated: a bundle built from a
    tree with local edits is one whose commit does not describe it, which makes
    every other line of the report approximately true at best.
    """
    if stamp is None:
        return "no build stamp"
    flags = [stamp["branch"] or "unknown branch", stamp["config"] or "unknown config"]
    if stamp["dirty"]:
        flags.append("BUILT FROM A DIRTY TREE")
    built = ("  built " + stamp["date"]) if stamp["date"] else ""
    return "%s  (%s)%s" % (stamp["commit"][:7] or "unknown", ", ".join(flags), built)


def newest_conversation(path):
    """The conversation Natter will reopen after a quit, or None.

    AppModel selects the newest `updatedAt` at launch and the on-screen
    selection is NOT persisted (Sources/NatterAppModel/AppModel.swift since
    ADR 0016, NatterApp/ before; verified 2026-09-18) — so this is what WILL come back, and the confirmation must not
    claim to know what was actually on screen. JSONFileStore pins `.iso8601`,
    so a lexicographic max over the strings is the chronological one.

    Soft-fails on every path — missing file, corrupt JSON, empty list. A
    missing title must never block an update.
    """
    try:
        with open(path, "r", encoding="utf-8") as handle:
            data = json.load(handle)
    except (OSError, ValueError):
        return None
    if not isinstance(data, list) or not data:
        return None
    try:
        newest = max(data, key=lambda c: c.get("updatedAt") or "")
    except (AttributeError, TypeError):
        return None
    return {
        "title": newest.get("title") or "",
        "updatedAt": newest.get("updatedAt") or "",
        "session": newest.get("claudeSessionID") or "",
    }


def relative_age(then_epoch, now_epoch=None):
    """"just now" / "12 min ago" / "2h ago" / "3 days ago".

    Used for both process start times and conversation timestamps so the
    confirmation reads in one voice.
    """
    now = time.time() if now_epoch is None else now_epoch
    delta = max(0, int(now) - int(then_epoch))
    if delta < 90:
        return "just now"
    if delta < 5400:
        return "%d min ago" % (delta // 60)
    if delta < 172800:
        return "%dh ago" % (delta // 3600)
    return "%d days ago" % (delta // 86400)


def load_enrich(path):
    """A {"130": {"title": ..., "issues": [113]}} map from a JSONL file.

    Each line is one `gh pr view <n> --json number,title,closingIssuesReferences`
    object, appended by update-app.sh. That shape was chosen so the shell never
    has to construct JSON: it redirects gh's own output and stops. Every failure
    — no file, a truncated line, a rate-limited gh that wrote nothing — degrades
    to "no enrichment", because the report must never fail the update.
    """
    result = {}
    try:
        with open(path, "r", encoding="utf-8") as handle:
            lines = handle.readlines()
    except OSError:
        return result
    for line in lines:
        line = line.strip()
        if not line:
            continue
        try:
            obj = json.loads(line)
        except ValueError:
            continue
        number = obj.get("number")
        if number is None:
            continue
        closes = obj.get("closingIssuesReferences") or []
        result[str(number)] = {
            "title": obj.get("title") or "",
            "issues": [r.get("number") for r in closes if isinstance(r, dict) and r.get("number")],
        }
    return result


# --------------------------------------------------------------------- CLI
# One subcommand per question update-app.sh needs answered. Everything that
# needs git runs in the shell and arrives here on stdin.


def main(argv=None):
    parser = argparse.ArgumentParser(
        prog="update_report.py",
        description="parsing and formatting for scripts/update-app.sh (#127)")
    sub = parser.add_subparsers(dest="command", required=True)

    report = sub.add_parser("report", help="format `git log --first-parent` from stdin")
    report.add_argument("--from", dest="from_label", required=True,
                        help="what the range starts at, as it should read in the header")
    report.add_argument("--enrich", help="optional JSONL of `gh pr view --json number,title,closingIssuesReferences`")

    sub.add_parser("prs", help="PR numbers in `git log --first-parent` on stdin")

    sub.add_parser("verdict", help="fast-forward verdict from rev-list counts on stdin")

    stamp = sub.add_parser("stamp", help="read the build stamp out of a bundle")
    stamp.add_argument("--plist", required=True)
    stamp.add_argument("--key", help="print one raw value (commit, dirty, branch, config, date)")
    stamp.add_argument("--tsv", action="store_true",
                       help="commit, dirty, branch, config, date on one tab-separated line")

    convo = sub.add_parser("conversation", help="the conversation a relaunch reopens")
    convo.add_argument("--file", help="defaults to NATTER_CONVERSATIONS_FILE or Application Support")

    age = sub.add_parser("age", help="a human phrase for an epoch second")
    age.add_argument("--since", type=float, required=True)

    args = parser.parse_args(argv)

    if args.command == "report":
        enrich = load_enrich(args.enrich) if args.enrich else None
        sys.stdout.write(format_report(parse_log(sys.stdin.read()), args.from_label, enrich))
        return 0

    if args.command == "prs":
        for commit in parse_log(sys.stdin.read()):
            if commit["pr"] is not None:
                print(commit["pr"])
        return 0

    if args.command == "verdict":
        try:
            verdict, ahead, behind = ff_verdict(sys.stdin.read())
        except ValueError as error:
            sys.stderr.write("update_report: %s\n" % error)
            return 2
        print("%s %d %d" % (verdict, ahead, behind))
        return 0

    if args.command == "stamp":
        stamp_values = read_stamp(args.plist)
        if stamp_values is None:
            return 1
        if args.tsv:
            print("\t".join([
                stamp_values["commit"],
                "true" if stamp_values["dirty"] else "false",
                stamp_values["branch"],
                stamp_values["config"],
                stamp_values["date"]]))
            return 0
        if args.key:
            if args.key not in stamp_values:
                sys.stderr.write("update_report: no such stamp key: %s\n" % args.key)
                return 2
            value = stamp_values[args.key]
            print("true" if value is True else ("false" if value is False else value))
            return 0
        print(format_stamp(stamp_values))
        return 0

    if args.command == "conversation":
        path = args.file or os.environ.get("NATTER_CONVERSATIONS_FILE") or os.path.expanduser(
            "~/Library/Application Support/Natter/conversations.json")
        found = newest_conversation(path)
        if found is None:
            return 1
        print("%s\t%s\t%s" % (found["title"], found["updatedAt"], found["session"]))
        return 0

    if args.command == "age":
        print(relative_age(args.since))
        return 0

    return 2


if __name__ == "__main__":
    sys.exit(main())
