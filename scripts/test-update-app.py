#!/usr/bin/env python3
"""Tests for scripts/lib/update_report.py — the parsing half of
scripts/update-app.sh (issue #127 §5).

This exists because the two things update-app.sh can get wrong are both silent.
A landed-changes report that drops a PR looks exactly like a correct one, and
"behind" mistaken for "diverged" (or the reverse) either refuses an update that
was fine or fast-forwards over history that was not. Neither shows up as an
error; both show up a week later as "I thought that fix was in".

The fixtures are real subjects and real numbers off this repository's
first-parent history, read on 2026-09-18, so a change in how the dev loop names
its branches breaks a test rather than quietly shortening a report.

No repository is built and no command is run: update_report.py takes git's
OUTPUT as its input precisely so this file can pass strings in. The two
subprocess cases at the end are the exception, and they guard the one thing a
pure function cannot — that update-app.sh's `--help` line range still covers
its header, which is a line number in a `sed` command and therefore rots.

Python stdlib only. Exit 0 when everything passes, 1 otherwise.

    python3 scripts/test-update-app.py [-v]
"""

import json
import os
import plistlib
import subprocess
import sys
import tempfile
import unittest

# Importing update_report would otherwise leave a scripts/lib/__pycache__ behind
# on every run, and .gitignore has no rule for one — the other scripts here are
# standalone and never import a sibling, so this is the first time it could
# happen. Cheaper to not write the cache than to add an ignore rule for it.
sys.dont_write_bytecode = True

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "scripts", "lib"))

import update_report  # noqa: E402  (after the sys.path insert, deliberately)


# Real subjects from `git log --first-parent main`, 2026-09-18.
MERGE_WITH_ISSUE = ("f396a1a|Merge pull request #120 from "
                    "hevi-public/claude/issue-113-land-the-layout-loop-harness-and-give-8cd6e3")
MERGE_NO_ISSUE = ("6d62112|Merge pull request #130 from "
                  "hevi-public/refactor/rearchitecture-2026-09")
BARE_COMMIT = "781597e|README: how to build, run, and rebuild the app"


class ClassifyTests(unittest.TestCase):
    """The three commit shapes on main."""

    def test_dev_loop_merge_yields_pr_and_issue(self):
        pr, issue = update_report.classify(MERGE_WITH_ISSUE.split("|", 1)[1])
        self.assertEqual((pr, issue), (120, 113))

    def test_merge_from_a_non_issue_branch_yields_only_the_pr(self):
        pr, issue = update_report.classify(MERGE_NO_ISSUE.split("|", 1)[1])
        self.assertEqual(pr, 130)
        self.assertIsNone(issue)

    def test_bare_first_parent_commit_yields_neither(self):
        pr, issue = update_report.classify(BARE_COMMIT.split("|", 1)[1])
        self.assertIsNone(pr)
        self.assertIsNone(issue)

    def test_an_unanticipated_branch_name_still_yields_its_pr(self):
        # The PR number is what a human can go and read, so it must survive a
        # branch naming convention nobody has invented yet.
        pr, issue = update_report.classify(
            "Merge pull request #201 from someone-else/wip/2026-10-experiment")
        self.assertEqual(pr, 201)
        self.assertIsNone(issue)

    def test_a_subject_that_merely_mentions_a_pull_request_is_not_a_merge(self):
        pr, _ = update_report.classify("Revert the merge pull request #120 from main")
        self.assertIsNone(pr)


class ParseLogTests(unittest.TestCase):

    def test_all_three_shapes_in_one_walk(self):
        commits = update_report.parse_log(
            "\n".join([BARE_COMMIT, MERGE_WITH_ISSUE, MERGE_NO_ISSUE]))
        self.assertEqual([c["sha"] for c in commits], ["781597e", "f396a1a", "6d62112"])
        self.assertEqual([c["pr"] for c in commits], [None, 120, 130])
        self.assertEqual([c["issue"] for c in commits], [None, 113, None])

    def test_blank_lines_are_ignored(self):
        self.assertEqual(update_report.parse_log("\n\n  \n"), [])

    def test_a_pipe_inside_a_subject_does_not_truncate_it(self):
        # partition, not split: the subject is the rest of the line.
        commits = update_report.parse_log("abc1234|Fix the a|b parsing")
        self.assertEqual(commits[0]["subject"], "Fix the a|b parsing")


class ReportTests(unittest.TestCase):

    def test_an_empty_range_says_so_rather_than_printing_a_header(self):
        self.assertEqual(update_report.format_report([], "6d62112"),
                         "nothing has landed since 6d62112.\n")

    def test_every_commit_gets_a_row_and_the_issues_are_summarised(self):
        commits = update_report.parse_log(
            "\n".join([MERGE_WITH_ISSUE, MERGE_NO_ISSUE, BARE_COMMIT]))
        report = update_report.format_report(commits, "b63d919")
        self.assertIn("3 changes landed since b63d919 (2 PRs):", report)
        self.assertIn("f396a1a", report)
        self.assertIn("#120", report)
        self.assertIn("#113", report)
        self.assertIn("#130", report)
        self.assertIn("781597e", report)
        # The bare commit has neither, and says so rather than being dropped.
        self.assertEqual(len([line for line in report.splitlines()
                              if line.startswith("  ")]), 4)  # header + 3 rows
        self.assertTrue(report.rstrip().endswith("issues: #113"))

    def test_one_commit_is_singular(self):
        report = update_report.format_report(
            update_report.parse_log(MERGE_NO_ISSUE), "f396a1a")
        self.assertIn("1 change landed since f396a1a (1 PR):", report)

    def test_a_commit_with_no_pr_and_no_issue_still_appears(self):
        report = update_report.format_report(update_report.parse_log(BARE_COMMIT), "aaa1111")
        self.assertIn("781597e", report)
        self.assertIn("README: how to build", report)
        self.assertNotIn("issues:", report)

    def test_gh_enrichment_replaces_the_merge_subject_with_the_pr_title(self):
        commits = update_report.parse_log(MERGE_NO_ISSUE)
        report = update_report.format_report(
            commits, "f396a1a",
            {"130": {"title": "Re-architect Natter along the client/server seam",
                     "issues": [87, 113]}})
        self.assertIn("Re-architect Natter along the client/server seam", report)
        self.assertNotIn("Merge pull request", report)
        # gh knows every issue a PR closed; a branch name only ever knew one.
        self.assertIn("issues: #87, #113", report)

    def test_enrichment_that_says_nothing_leaves_the_branch_answer_alone(self):
        commits = update_report.parse_log(MERGE_WITH_ISSUE)
        report = update_report.format_report(commits, "b63d919", {"120": {}})
        self.assertIn("#113", report)


class EnrichLoadingTests(unittest.TestCase):
    """gh's output arrives as JSONL; every failure degrades to no enrichment."""

    def _write(self, text):
        handle = tempfile.NamedTemporaryFile("w", suffix=".jsonl", delete=False)
        handle.write(text)
        handle.close()
        self.addCleanup(os.unlink, handle.name)
        return handle.name

    def test_reads_one_object_per_line(self):
        path = self._write(json.dumps({
            "number": 120, "title": "Land the layout loop harness",
            "closingIssuesReferences": [{"number": 113}]}) + "\n")
        self.assertEqual(update_report.load_enrich(path),
                         {"120": {"title": "Land the layout loop harness", "issues": [113]}})

    def test_a_truncated_line_is_skipped_not_fatal(self):
        path = self._write('{"number": 1, "title": "ok"}\n{"number": 2, "tit\n\n')
        self.assertEqual(update_report.load_enrich(path), {"1": {"title": "ok", "issues": []}})

    def test_a_missing_file_is_no_enrichment(self):
        self.assertEqual(update_report.load_enrich("/nonexistent/enrich.jsonl"), {})


class FastForwardTests(unittest.TestCase):
    """`git rev-list --left-right --count <branch>...<upstream>`: left is ahead."""

    def test_identical_branches_are_current(self):
        self.assertEqual(update_report.ff_verdict("0\t0"), ("current", 0, 0))

    def test_only_the_remote_moved_is_behind_and_can_fast_forward(self):
        self.assertEqual(update_report.ff_verdict("0\t7"), ("behind", 0, 7))

    def test_local_commits_refuse_the_update(self):
        # The script never pushes, so this stops rather than resolving.
        verdict, ahead, behind = update_report.ff_verdict("2\t0")
        self.assertEqual(verdict, "ahead")
        self.assertEqual((ahead, behind), (2, 0))

    def test_diverged_refuses_the_update(self):
        # #127 requirement 2: "this script must never resolve anything".
        verdict, ahead, behind = update_report.ff_verdict("3\t4")
        self.assertEqual(verdict, "diverged")
        self.assertEqual((ahead, behind), (3, 4))

    def test_the_two_numbers_are_not_interchangeable(self):
        self.assertNotEqual(update_report.ff_verdict("1\t0")[0],
                            update_report.ff_verdict("0\t1")[0])

    def test_unparseable_counts_raise_rather_than_guess(self):
        with self.assertRaises(ValueError):
            update_report.ff_verdict("")


class StampTests(unittest.TestCase):

    def _plist(self, contents):
        path = tempfile.mktemp(suffix=".plist")
        with open(path, "wb") as handle:
            plistlib.dump(contents, handle)
        self.addCleanup(lambda: os.path.exists(path) and os.unlink(path))
        return path

    def test_a_stamped_bundle_reads_back_every_key(self):
        path = self._plist({
            "CFBundleName": "Natter",
            "NatterBuildCommit": "6d62112abc0000000000000000000000000000aa",
            "NatterBuildDirty": False,
            "NatterBuildBranch": "main",
            "NatterBuildConfig": "debug",
            "NatterBuildDate": "2026-09-18T18:20:11Z"})
        stamp = update_report.read_stamp(path)
        self.assertEqual(stamp["branch"], "main")
        self.assertEqual(stamp["config"], "debug")
        self.assertFalse(stamp["dirty"])
        self.assertIn("6d62112", update_report.format_stamp(stamp))
        self.assertIn("built 2026-09-18T18:20:11Z", update_report.format_stamp(stamp))

    def test_a_bundle_built_before_127_has_no_stamp(self):
        # Every bundle on disk today is one of these. The only honest answer is
        # "I can't say what is in it", which is None rather than a blank commit.
        path = self._plist({"CFBundleName": "Natter", "CFBundleVersion": "1"})
        self.assertIsNone(update_report.read_stamp(path))
        self.assertEqual(update_report.format_stamp(None), "no build stamp")

    def test_a_missing_plist_is_not_an_exception(self):
        self.assertIsNone(update_report.read_stamp("/nonexistent/Info.plist"))

    def test_a_corrupt_plist_is_not_an_exception(self):
        path = tempfile.mktemp(suffix=".plist")
        with open(path, "w", encoding="utf-8") as handle:
            handle.write("this is not a plist")
        self.addCleanup(os.unlink, path)
        self.assertIsNone(update_report.read_stamp(path))

    def test_a_dirty_build_is_shouted_not_abbreviated(self):
        # A bundle built from a tree with local edits is one whose commit does
        # not describe it, which makes the whole report approximate.
        path = self._plist({
            "NatterBuildCommit": "abc1234def", "NatterBuildDirty": True,
            "NatterBuildBranch": "claude/issue-127-one-script",
            "NatterBuildConfig": "debug", "NatterBuildDate": "2026-09-18T18:20:11Z"})
        line = update_report.format_stamp(update_report.read_stamp(path))
        self.assertIn("BUILT FROM A DIRTY TREE", line)
        self.assertIn("claude/issue-127-one-script", line)


class ConversationTests(unittest.TestCase):
    """What the confirmation names before it quits a live session."""

    def _store(self, records):
        path = tempfile.mktemp(suffix=".json")
        with open(path, "w", encoding="utf-8") as handle:
            json.dump(records, handle)
        self.addCleanup(os.unlink, path)
        return path

    def test_picks_the_most_recently_updated(self):
        path = self._store([
            {"title": "Older", "updatedAt": "2026-09-17T10:00:00Z", "claudeSessionID": "a"},
            {"title": "Refactor the waker", "updatedAt": "2026-09-18T12:00:00Z",
             "claudeSessionID": "b"}])
        self.assertEqual(update_report.newest_conversation(path)["title"], "Refactor the waker")

    def test_a_conversation_with_no_claude_session_says_so(self):
        path = self._store([{"title": "Fresh", "updatedAt": "2026-09-18T12:00:00Z",
                             "claudeSessionID": None}])
        self.assertEqual(update_report.newest_conversation(path)["session"], "")

    def test_missing_empty_and_corrupt_stores_all_soft_fail(self):
        self.assertIsNone(update_report.newest_conversation("/nonexistent/conversations.json"))
        self.assertIsNone(update_report.newest_conversation(self._store([])))
        path = tempfile.mktemp(suffix=".json")
        with open(path, "w", encoding="utf-8") as handle:
            handle.write("{ truncated")
        self.addCleanup(os.unlink, path)
        self.assertIsNone(update_report.newest_conversation(path))


class RelativeAgeTests(unittest.TestCase):

    def test_phrases(self):
        now = 1_000_000
        self.assertEqual(update_report.relative_age(now - 10, now), "just now")
        self.assertEqual(update_report.relative_age(now - 240, now), "4 min ago")
        self.assertEqual(update_report.relative_age(now - 7200, now), "2h ago")
        self.assertEqual(update_report.relative_age(now - 3 * 86400, now), "3 days ago")

    def test_a_clock_that_went_backwards_does_not_print_a_negative_age(self):
        self.assertEqual(update_report.relative_age(1_000_100, 1_000_000), "just now")


class ScriptSurfaceTests(unittest.TestCase):
    """The two things about update-app.sh that a pure function cannot check.

    Both run the script, but neither touches git, the network or a bundle:
    --help and an unknown argument are answered during argument parsing, before
    any preflight.
    """

    SCRIPT = os.path.join(ROOT, "scripts", "update-app.sh")

    def test_help_prints_the_header_and_stops_at_the_code(self):
        # The `sed -n '2,NNp'` range is a line number in a comment, so it rots
        # every time the header grows. This is the test that catches it.
        result = subprocess.run([self.SCRIPT, "--help"], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0)
        self.assertIn("Usage: scripts/update-app.sh", result.stdout)
        self.assertIn("Exit:", result.stdout)
        self.assertIn("--branch", result.stdout)
        self.assertNotIn("set -uo pipefail", result.stdout)
        self.assertNotIn("#!/bin/bash", result.stdout)
        self.assertNotIn("# ", result.stdout)  # the comment markers are stripped

    def test_an_unknown_argument_exits_2(self):
        # 2 is "the script itself could not run" in this repo's exit contract
        # (docs/DEV-LOOP.md); 1 would read as "your app is stale".
        result = subprocess.run([self.SCRIPT, "--nonsense"], capture_output=True, text=True)
        self.assertEqual(result.returncode, 2)
        self.assertIn("unknown argument", result.stderr)


def main():
    runner = unittest.TextTestRunner(verbosity=2 if "-v" in sys.argv else 1)
    suite = unittest.defaultTestLoader.loadTestsFromModule(sys.modules[__name__])
    result = runner.run(suite)
    if result.wasSuccessful():
        print("update-app OK: %d checks over the report parser, the fast-forward "
              "verdict, the build stamp and the script's argument surface" % result.testsRun)
        return 0
    return 1


if __name__ == "__main__":
    sys.exit(main())
