#!/usr/bin/env python3
"""Tests for the quality workflow's own logic: scripts/lib/swift_source.py,
scripts/lib/pr_checks.py, scripts/lib/quality_delta.py, and (since
2026-09-28, natter#210) `forbidden_pair_violations` in
scripts/check-architecture.py — the architecture gate's rule 9
(ADR 0018 / natter#202), and the `verified_by` for
docs/invariants/INV-DISPLAY-no-approval-reach.md.

The checks guard security properties (CONVENTIONS §6–7), and they can fail
quietly in both directions. A checker that misreads a table passes a PR that
should have failed, which looks exactly like a PR that was fine. A checker
that mistakes a string for a tag fails PRs for nothing, until someone learns
to ignore it. So each rule is pinned here by the case that would break it.
Most of the Swift fixtures copy the shapes the real test files use
(checked 2026-09-22), such as a security `@Suite` that follows a plain one
in the same file, as in SessionServerRoutingTests.swift.

Needs lizard for the measurement cases (`pip install lizard`). Exit 0 when
everything passes, 1 otherwise.

    python3 scripts/test-quality-checks.py [-v]
"""

import importlib.util
import os
import sys
import unittest

sys.dont_write_bytecode = True
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "scripts", "lib"))

import pr_checks  # noqa: E402
import quality_delta as qd  # noqa: E402
import swift_source  # noqa: E402


def _load_script_module(name, relative_path):
    # check-architecture.py is a hyphenated script, not a package under
    # scripts/lib, so it cannot be `import`ed by name — load it from its
    # path instead. Its module top level is side-effect-free (constants and
    # compiled regexes only; `dump_package()`/`main()` are never called at
    # import time), so this is safe to do at test-collection time.
    spec = importlib.util.spec_from_file_location(name, os.path.join(ROOT, relative_path))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


check_architecture = _load_script_module("check_architecture", "scripts/check-architecture.py")


def read(relative):
    with open(os.path.join(ROOT, relative), encoding="utf-8") as handle:
        return handle.read()


# ---------------------------------------------------------------- Swift

TWO_SUITES = '''
import Testing

struct RoutingTests {
    @Test("an utterance reaches the agent once")
    func once() { #expect(true) }
}

@Suite(.tags(.security))
struct SpokenDecisionTests {
    let corpus = ["yes", "no"]

    @Test("a spoken yes from the audio holder settles the ask")
    func holder() async throws {
        let text = "}} not a brace {{"
        #expect(text.count > 0)
    }

    @Test("a client cannot claim a resolution nobody gave", arguments: [
        "one", "two",
    ])
    func claim(_ value: String) { #expect(!value.isEmpty) }
}
'''

TAGGED = '''
struct QueueTests {
    @Test("time alone never answers an ask", .tags(.security))
    func time() { #expect(true) }

    @Test("mentions .security only in its name")
    func named() { #expect(true) }

    // @Test(.tags(.security)) in a comment is not a test
    @Test("an interpolation with a nested string \\(f("}")) stays masked",
          .tags(.security),
          arguments: [1, 2, 3])
    func nested(_ n: Int) { #expect(n > 0) }
}
'''


class SwiftSourceTests(unittest.TestCase):
    def test_mask_blanks_strings_and_comments_but_keeps_offsets(self):
        src = 'let a = ".security {" // .security }\nlet b = 1 /* { */ + 2'
        masked = swift_source.mask(src)
        self.assertEqual(len(masked), len(src))
        self.assertNotIn(".security", masked)
        self.assertNotIn("{", masked)
        self.assertEqual(masked.count("\n"), 1)

    def test_mask_survives_an_interpolation_that_holds_a_string(self):
        src = 'let s = "a \\(f("}")) b"; func g() { }'
        masked = swift_source.mask(src)
        self.assertEqual(masked.count("{"), 1)
        self.assertEqual(masked.count("}"), 1)

    def test_mask_handles_raw_and_multiline_strings(self):
        src = 'let r = #"a "quoted" { and \\(x)"#\nlet m = """\n}\n"""\nfunc f() {}'
        masked = swift_source.mask(src)
        self.assertEqual(masked.count("{"), 1)
        self.assertEqual(masked.count("}"), 1)

    def test_a_security_suite_after_a_plain_one_tags_only_its_own_tests(self):
        tests = {t.name: t for t in swift_source.swift_tests("T.swift", TWO_SUITES)}
        self.assertFalse(tests["once"].security)
        self.assertTrue(tests["holder"].security)
        self.assertTrue(tests["claim"].security)

    def test_a_brace_inside_a_string_does_not_end_the_test(self):
        tests = {t.name: t for t in swift_source.swift_tests("T.swift", TWO_SUITES)}
        self.assertIn("#expect(text.count > 0)", tests["holder"].text)

    def test_inline_arguments_are_part_of_the_test_text(self):
        tests = {t.name: t for t in swift_source.swift_tests("T.swift", TWO_SUITES)}
        self.assertIn('"one", "two"', tests["claim"].text)

    def test_the_tag_counts_only_as_code(self):
        tests = {t.name: t for t in swift_source.swift_tests("T.swift", TAGGED)}
        self.assertEqual(set(tests), {"time", "named", "nested"})
        self.assertTrue(tests["time"].security)
        self.assertFalse(tests["named"].security)
        self.assertTrue(tests["nested"].security)

    def test_display_names_and_lines(self):
        tests = {t.name: t for t in swift_source.swift_tests("T.swift", TAGGED)}
        self.assertEqual(tests["time"].display, "time alone never answers an ask")
        self.assertEqual(tests["time"].line, 3)


# ------------------------------------------------------------- PR body

TABLE_HEAD = ("| function | file | NLOC before→after | CCN before→after | verdict | "
              "reason (if WORSE) |\n|---|---|---|---|---|---|\n")
WORSE_MAIN = dict(function="main", file="scripts/check-architecture.py",
                  nloc=[91, 97], ccn=[40, 41], verdict="WORSE")


def body_with_quality(rows):
    return "@hevi-public\n\n## Why\n\nx\n\n## Quality deltas\n\n" + TABLE_HEAD + rows + "\n## Docs\n"


class WorseRowTests(unittest.TestCase):
    def test_a_named_row_with_a_reason_explains_it(self):
        body = body_with_quality(
            "| `main` | scripts/check-architecture.py | 91→97 | 40→41 | WORSE | one more rule |\n")
        self.assertEqual(pr_checks.unexplained_worse([WORSE_MAIN], body), [])

    def test_the_basename_is_enough_for_the_file(self):
        body = body_with_quality("| main | check-architecture.py | | | WORSE | a reason |\n")
        self.assertEqual(pr_checks.unexplained_worse([WORSE_MAIN], body), [])

    def test_an_empty_or_dash_reason_does_not(self):
        for reason in ("", "—", "-"):
            body = body_with_quality(
                f"| `main` | scripts/check-architecture.py | 91→97 | 40→41 | WORSE | {reason} |\n")
            self.assertEqual(len(pr_checks.unexplained_worse([WORSE_MAIN], body)), 1, reason)

    def test_the_report_table_pasted_without_a_reason_column_does_not(self):
        body = body_with_quality("| `main` | scripts/check-architecture.py | 91→97 | 40→41 | WORSE |\n")
        self.assertEqual(len(pr_checks.unexplained_worse([WORSE_MAIN], body)), 1)

    def test_a_row_for_another_function_or_file_does_not(self):
        body = body_with_quality(
            "| `mainly` | scripts/check-architecture.py | | | WORSE | reason |\n"
            "| `main` | scripts/other.py | | | WORSE | reason |\n")
        self.assertEqual(len(pr_checks.unexplained_worse([WORSE_MAIN], body)), 1)

    def test_a_reason_inside_an_html_comment_does_not(self):
        # Multi-line, as the template's own comments are: a one-line comment
        # would not parse as a table row even unstripped, and prove nothing.
        body = body_with_quality(
            "<!--\n| `main` | scripts/check-architecture.py | | | WORSE | reason |\n-->\n")
        self.assertEqual(len(pr_checks.unexplained_worse([WORSE_MAIN], body)), 1)

    def test_no_section_at_all_is_one_problem(self):
        self.assertEqual(len(pr_checks.unexplained_worse([WORSE_MAIN], "## Why\n")), 1)

    def test_no_worse_rows_needs_nothing(self):
        self.assertEqual(pr_checks.unexplained_worse([], ""), [])

    def test_the_untouched_template_explains_nothing(self):
        template = read(".github/PULL_REQUEST_TEMPLATE.md")
        self.assertEqual(len(pr_checks.unexplained_worse([WORSE_MAIN], template)), 1)


def test(name, security=True, text="body", path="Tests/X/T.swift", display=""):
    return swift_source.SwiftTest(path=path, name=name, display=display, line=1,
                                  security=security, text=text)


class SecurityTestRuleTests(unittest.TestCase):
    def test_changed_removed_untagged_and_added_are_told_apart(self):
        base = [test("kept"), test("edited"), test("gone"), test("demoted"), test("plain", False)]
        head = [test("kept"), test("edited", text="weaker"), test("demoted", False),
                test("plain", False), test("fresh")]
        changes = pr_checks.security_changes(base, head)
        self.assertEqual([t.name for t in changes["changed"]], ["edited"])
        self.assertEqual([t.name for t in changes["removed"]], ["gone"])
        self.assertEqual([t.name for t in changes["untagged"]], ["demoted"])
        self.assertEqual([t.name for t in changes["added"]], ["fresh"])

    def test_a_non_security_test_changing_is_not_a_security_change(self):
        changes = pr_checks.security_changes([test("plain", False)],
                                             [test("plain", False, text="new")])
        self.assertEqual(sum(len(v) for v in changes.values()), 0)

    def test_every_affected_test_must_be_named(self):
        changes = pr_checks.security_changes([test("edited"), test("gone")],
                                             [test("edited", text="weaker")])
        body = "## Security tests\n\n`edited`: the corpus moved to a fixture.\n"
        problems = pr_checks.unexplained_security(changes, [], body)
        self.assertEqual(len(problems), 1)
        self.assertIn("gone", problems[0])

    def test_a_named_section_passes(self):
        changes = pr_checks.security_changes([test("edited")], [test("edited", text="x")])
        body = "## Security tests\n\n- `edited`: split into two cases, same corpus.\n"
        self.assertEqual(pr_checks.unexplained_security(changes, [], body), [])

    def test_a_change_beside_security_tests_still_needs_the_section(self):
        empty = pr_checks.security_changes([], [])
        adjacent = ["Tests/NatterApprovalsTests/Fixtures/narration-cases.json"]
        self.assertEqual(len(pr_checks.unexplained_security(empty, adjacent, "## Why\n")), 1)
        body = "## Security tests\n\nNo security test changed; the fixture gained two rows.\n"
        self.assertEqual(pr_checks.unexplained_security(empty, adjacent, body), [])

    def test_a_fixture_is_adjacent_only_when_a_security_file_loads_it(self):
        holder = "Tests/A/NarrationTests.swift"
        files = {holder: 'let rows = try Fixtures.json("narration-cases.json", in: .module)'}
        touched = {"Tests/A/Fixtures/narration-cases.json", "Tests/A/Fixtures/other.json",
                   holder, "Tests/A/Plain.swift"}
        adjacent = pr_checks.security_adjacent_files(touched, files, files, {holder})
        self.assertEqual(adjacent, ["Tests/A/Fixtures/narration-cases.json", holder])


class ChecklistTests(unittest.TestCase):
    def answered(self, skip=()):
        rows = "".join(f"| {n} | no | evidence {n} |\n" for n in range(1, 14) if n not in skip)
        return ("<details>\n<summary><h2>Security checklist</h2> (required …)</summary>\n\n"
                "| # | Answer | Evidence |\n|---|---|---|\n" + rows + "\n</details>\n")

    def test_not_required_needs_nothing(self):
        self.assertEqual(pr_checks.unanswered_checklist("", []), [])

    def test_thirteen_answers_with_evidence_pass(self):
        self.assertEqual(pr_checks.unanswered_checklist(self.answered(), ["touches x"]), [])

    def test_a_missing_or_evidence_less_row_is_named(self):
        body = self.answered(skip=(4,)).replace("| 9 | no | evidence 9 |", "| 9 | no | |")
        problems = pr_checks.unanswered_checklist(body, ["touches x"])
        self.assertEqual(len(problems), 1)
        self.assertIn("4, 9", problems[0])

    def test_the_untouched_template_answers_nothing(self):
        template = read(".github/PULL_REQUEST_TEMPLATE.md")
        problems = pr_checks.unanswered_checklist(template, ["touches x"])
        self.assertEqual(len(problems), 1)
        self.assertIn("1, 2, 3", problems[0])

    def test_paths_block_and_directory_entries(self):
        doc = "text\n```paths\n# phrasing\nSources/A/B.swift\nSources/C/\n```\nmore\n"
        paths = pr_checks.checklist_paths(doc)
        self.assertEqual(paths, ["Sources/A/B.swift", "Sources/C/"])
        hits = pr_checks.on_approval_path({"Sources/A/B.swift", "Sources/C/D.swift",
                                           "Sources/A/Other.swift"}, paths)
        self.assertEqual(hits, ["Sources/A/B.swift", "Sources/C/D.swift"])

    def test_the_real_checklist_lists_only_paths_that_exist(self):
        paths = pr_checks.checklist_paths(read("docs/SECURITY-REVIEW-CHECKLIST.md"))
        self.assertTrue(paths)
        for path in paths:
            self.assertTrue(os.path.exists(os.path.join(ROOT, path)), path)


# ---------------------------------------------------------- measurement

class MeasurementTests(unittest.TestCase):
    def test_verdicts(self):
        self.assertEqual(qd.verdict((10, 3), (12, 3)), "WORSE")
        self.assertEqual(qd.verdict((10, 3), (8, 4)), "WORSE")  # a trade is still said
        self.assertEqual(qd.verdict((10, 3), (8, 3)), "better")
        self.assertIsNone(qd.verdict((10, 3), (10, 3)))

    def test_function_rows_find_new_removed_and_worse(self):
        old = "def a(x):\n    return x\n\ndef gone():\n    return 1\n"
        new = ("def a(x):\n    if x:\n        return 1\n    return x\n\n"
               "def fresh():\n    return 2\n")
        rows = {(r["function"], r["verdict"]) for r in qd.function_rows("s.py", old, new)}
        self.assertEqual(rows, {("a", "WORSE"), ("fresh", "new"), ("gone", "removed")})

    def test_prose_log_sites_count_calls_not_declarations_or_comments(self):
        src = ('enum E { case log(String) }\n'
               'private func log(_ line: String) {}\n'
               'func f() { log("stt x"); effects.append(.log("mic OPEN")) }\n'
               '/// produces `.log(String)` actions\n'
               'let s = "log(not a call)"\n')
        self.assertEqual(qd.prose_log_sites({"A.swift": src}), 2)

    def test_typed_event_kinds_leave_out_raw(self):
        src = 'public static let allKindNames = ["raw", "engine.start", "engine.stop"]'
        path = "Sources/NatterTrace/RecordedEvent.swift"
        self.assertEqual(qd.typed_event_kinds({path: src}), 2)


# --------------------------------------------- architecture gate: forbidden pairs

class ForbiddenPairTests(unittest.TestCase):
    """check-architecture.py's rule 9 (natter#210, ADR 0018): a module listed
    in modules.json's "forbidden" map must never reach a banned module,
    directly or transitively, in either the actual or the declared graph.
    This is the negative self-test docs/invariants/README.md's 2026-09-28
    note calls for, and INV-DISPLAY-no-approval-reach.md's `verified_by`."""

    def violations(self, forbidden, actual_edges, allowed_edges=None):
        return check_architecture.forbidden_pair_violations(
            forbidden, actual_edges, allowed_edges if allowed_edges is not None else actual_edges)

    def test_direct_forbidden_edge_fires(self):
        forbidden = {"NatterDisplay": ["NatterApprovals"]}
        edges = {"NatterDisplay": ["NatterApprovals"], "NatterApprovals": []}
        self.assertEqual(len(self.violations(forbidden, edges)), 1)

    def test_transitive_forbidden_edge_fires(self):
        # Display -> X -> Approvals: no direct edge, but rule 9 must still
        # fire on the transitive reach — the case an ordinary "is it in my
        # dependency list" check would miss.
        forbidden = {"NatterDisplay": ["NatterApprovals"]}
        edges = {
            "NatterDisplay": ["X"],
            "X": ["NatterApprovals"],
            "NatterApprovals": [],
        }
        violations = self.violations(forbidden, edges)
        self.assertEqual(len(violations), 1)
        self.assertIn("transitively", violations[0])

    def test_reverse_direction_fires_independently(self):
        # The pair is declared both ways in modules.json; each direction is
        # its own check, so Approvals -> Display must fire even when
        # Display -> Approvals does not exist at all.
        forbidden = {"NatterApprovals": ["NatterDisplay"]}
        edges = {
            "NatterApprovals": ["Y"],
            "Y": ["NatterDisplay"],
            "NatterDisplay": [],
        }
        violations = self.violations(forbidden, edges)
        self.assertEqual(len(violations), 1)

    def test_no_violation_without_a_forbidden_reach(self):
        forbidden = {"NatterDisplay": ["NatterApprovals"]}
        edges = {
            "NatterDisplay": ["NatterProtocol"],
            "NatterProtocol": ["NatterSupport"],
            "NatterSupport": [],
            "NatterApprovals": [],
        }
        self.assertEqual(self.violations(forbidden, edges), [])

    def test_fires_through_declared_allowed_graph_even_if_actual_graph_is_clean(self):
        # modules.json's own "allowed" section is checked too (rule 9's
        # second branch): a forbidden pair that "allowed" would otherwise
        # permit reaching fails even though no real target currently builds
        # that edge.
        forbidden = {"NatterDisplay": ["NatterApprovals"]}
        actual_edges = {"NatterDisplay": [], "NatterApprovals": []}
        allowed_edges = {
            "NatterDisplay": ["Z"],
            "Z": ["NatterApprovals"],
            "NatterApprovals": [],
        }
        violations = self.violations(forbidden, actual_edges, allowed_edges)
        self.assertEqual(len(violations), 1)
        self.assertIn("\"allowed\"", violations[0])

    def test_real_modules_json_forbidden_pair_is_clean_today(self):
        # The actual repo state: NatterDisplay/NatterApprovals must not
        # reach each other in either graph, right now.
        import json
        with open(os.path.join(ROOT, "architecture", "modules.json"), encoding="utf-8") as handle:
            rules = json.load(handle)
        allowed = rules["allowed"]
        forbidden = rules.get("forbidden", {})
        self.assertTrue(forbidden, "modules.json should still declare a forbidden pair")
        allowed_edges = {k: list(v) for k, v in allowed.items()}
        self.assertEqual(self.violations(forbidden, allowed_edges, allowed_edges), [])

    def test_real_modules_json_forbids_display_and_canvas_both_ways(self):
        # 2026-10-03 (ADR 0019 item 7, natter#206 phase A): NatterCanvas
        # joined NatterDisplay in the pair with NatterApprovals. A pair that
        # quietly drops out of "forbidden" is never checked at all, so the
        # declaration itself is pinned here, in both directions, alongside
        # the real graph being clean. INV-DISPLAY-no-approval-reach's
        # `verified_by`.
        import json
        with open(os.path.join(ROOT, "architecture", "modules.json"), encoding="utf-8") as handle:
            rules = json.load(handle)
        forbidden = rules.get("forbidden", {})
        for leaf in ("NatterDisplay", "NatterCanvas"):
            self.assertIn("NatterApprovals", forbidden.get(leaf, []), leaf)
            self.assertIn(leaf, forbidden.get("NatterApprovals", []), leaf)
        allowed_edges = {k: list(v) for k, v in rules["allowed"].items()}
        self.assertEqual(self.violations(forbidden, allowed_edges, allowed_edges), [])


if __name__ == "__main__":
    unittest.main()
