#!/usr/bin/env python3
"""Fails a PR whose description does not say what its diff requires it to
say: a reason for each WORSE quality-delta row, a `## Security tests`
statement when a security test changes, and the 13 answered checklist
questions when the approval path is touched. The rules and their reasons are
in scripts/lib/pr_checks.py.

    python3 scripts/check-pr-body.py --body FILE [--base REF] [--head REF]

Run by the quality workflow on every PR event, including an edit of the
description, so a failure is fixed by editing the text. Run it locally
against a draft description before opening the PR. Needs lizard for the
WORSE rows (`pip install lizard`). Exit 0 when every applicable rule is
met, 1 otherwise, 2 on a usage error.
"""

import argparse
import os
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "lib"))

import pr_checks  # noqa: E402
import quality_delta as qd  # noqa: E402
import swift_source  # noqa: E402

CHECKLIST = "docs/SECURITY-REVIEW-CHECKLIST.md"


def all_tests(tree):
    tests = []
    for path, text in sorted(tree.items()):
        tests.extend(swift_source.swift_tests(path, text))
    return tests


def check_worse(report, body):
    worse = [r for r in report["rows"] if r["verdict"] == "WORSE"]
    return pr_checks.unexplained_worse(worse, body), f"{len(worse)} WORSE row(s)"


def check_security_tests(base, head, touched, body):
    base_tree = qd.read_tree(base, "Tests", ".swift")
    head_tree = qd.read_tree(head, "Tests", ".swift")
    base_tests, head_tests = all_tests(base_tree), all_tests(head_tree)
    changes = pr_checks.security_changes(base_tests, head_tests)
    holders = {t.path for t in base_tests + head_tests if t.security}
    adjacent = pr_checks.security_adjacent_files(touched, base_tree, head_tree, holders)
    before, after = (sum(t.security for t in tests) for tests in (base_tests, head_tests))
    note = f"security tests {before}→{after}: " + ", ".join(
        f"{len(v)} {k}" for k, v in changes.items())
    return pr_checks.unexplained_security(changes, adjacent, body), note, changes


def approval_paths(base, head, override):
    """The union of base's and head's lists, so a PR cannot drop a path to
    escape the checklist (and editing the list is itself on the list),
    while a path it adds applies at once. Returns (paths, problems)."""
    if override:
        with open(override, encoding="utf-8") as handle:
            return pr_checks.checklist_paths(handle.read()) or [], []
    base_paths = pr_checks.checklist_paths(qd.read(base, CHECKLIST))
    head_paths = pr_checks.checklist_paths(qd.read(head, CHECKLIST))
    if base_paths is None and head_paths is None:
        return [], [f"{CHECKLIST} has no ```paths block, so the approval path is unknown"]
    listed = set(qd.git("ls-tree", "-r", "--name-only", head).splitlines())
    problems = [f"{CHECKLIST} lists {path}, which does not exist at head; update the list in "
                f"this PR" for path in head_paths or []
                if path not in listed and not (path.endswith("/")
                                               and any(p.startswith(path) for p in listed))]
    return sorted(set(base_paths or []) | set(head_paths or [])), problems


def check_checklist(paths, touched, changes, body):
    reasons = []
    hits = pr_checks.on_approval_path(touched, paths)
    if hits:
        reasons.append("touches " + ", ".join(hits))
    touched_tests = sum(changes.values(), [])
    if touched_tests:
        reasons.append(f"{len(touched_tests)} `.security` test(s) added, changed, removed "
                       f"or untagged")
    note = "security checklist " + ("required" if reasons else "not required")
    return pr_checks.unanswered_checklist(body, reasons), note


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--body", required=True, help="file holding the PR description")
    parser.add_argument("--base", default="origin/main")
    parser.add_argument("--head", default="HEAD")
    parser.add_argument("--checklist", help="read the approval-path list from this file "
                        "instead of base and head (for replaying a PR that predates the list)")
    args = parser.parse_args()
    with open(args.body, encoding="utf-8") as handle:
        body = handle.read()

    report = qd.measure(args.base, args.head)
    base, head = report["base"], report["head"]
    touched = {p for _, old, new in qd.changed_files(base, head) for p in (old, new) if p}

    worse_problems, worse_note = check_worse(report, body)
    security_problems, security_note, changes = check_security_tests(base, head, touched, body)
    paths, path_problems = approval_paths(base, head, args.checklist)
    checklist_problems, checklist_note = check_checklist(paths, touched, changes, body)
    problems = worse_problems + security_problems + path_problems + checklist_problems

    print(f"check-pr-body {base[:7]}..{head[:7]}: "
          f"{worse_note}; {security_note}; {checklist_note}")
    for problem in problems:
        print(f"PR BODY: {problem}")
    if problems:
        print(f"check-pr-body: {len(problems)} problem(s) — edit the PR description; "
              f"the check re-runs on edit")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
