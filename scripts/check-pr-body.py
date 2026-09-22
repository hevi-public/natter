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
    problems, notes = [], []

    # 1. WORSE rows.
    worse = [r for r in report["rows"] if r["verdict"] == "WORSE"]
    problems += pr_checks.unexplained_worse(worse, body)
    notes.append(f"{len(worse)} WORSE row(s)")

    # 2. Security tests.
    base_tree = qd.read_tree(base, "Tests", ".swift")
    head_tree = qd.read_tree(head, "Tests", ".swift")
    base_tests, head_tests = all_tests(base_tree), all_tests(head_tree)
    changes = pr_checks.security_changes(base_tests, head_tests)
    holders = {t.path for t in base_tests + head_tests if t.security}
    adjacent = pr_checks.security_adjacent_files(touched, base_tree, head_tree, holders)
    problems += pr_checks.unexplained_security(changes, adjacent, body)
    counts = (sum(t.security for t in base_tests), sum(t.security for t in head_tests))
    notes.append(f"security tests {counts[0]}→{counts[1]}: "
                 + ", ".join(f"{len(v)} {k}" for k, v in changes.items()))

    # 3. Security checklist. The path list is the union of base's and head's,
    #    so a PR cannot drop a path to escape the checklist (and editing the
    #    list is itself on the list), while a path it adds applies at once.
    if args.checklist:
        with open(args.checklist, encoding="utf-8") as handle:
            base_paths = head_paths = pr_checks.checklist_paths(handle.read())
    else:
        base_paths = pr_checks.checklist_paths(qd.read(base, CHECKLIST))
        head_paths = pr_checks.checklist_paths(qd.read(head, CHECKLIST))
    if base_paths is None and head_paths is None:
        problems.append(f"{CHECKLIST} has no ```paths block, so the approval path is unknown")
    paths = sorted(set(base_paths or []) | set(head_paths or []))
    listed = set(qd.git("ls-tree", "-r", "--name-only", head).splitlines())
    for path in [] if args.checklist else head_paths or []:
        if not (path in listed or (path.endswith("/") and any(p.startswith(path) for p in listed))):
            problems.append(f"{CHECKLIST} lists {path}, which does not exist at head; "
                            f"update the list in this PR")
    reasons = []
    hits = pr_checks.on_approval_path(touched, paths)
    if hits:
        reasons.append("touches " + ", ".join(hits))
    touched_tests = sum((changes[k] for k in changes), [])
    if touched_tests:
        reasons.append(f"{len(touched_tests)} `.security` test(s) added, changed, removed or untagged")
    problems += pr_checks.unanswered_checklist(body, reasons)
    notes.append("security checklist " + ("required" if reasons else "not required"))

    print(f"check-pr-body {base[:7]}..{head[:7]}: " + "; ".join(notes))
    for problem in problems:
        print(f"PR BODY: {problem}")
    if problems:
        print(f"check-pr-body: {len(problems)} problem(s) — edit the PR description; "
              f"the check re-runs on edit")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
