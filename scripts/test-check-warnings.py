#!/usr/bin/env python3
"""Tests for scripts/lib/warning_diff.py — the deciding half of
scripts/check-warnings.sh (natter#268).

This exists because the two ways check-warnings.sh can be wrong are both
silent. A warning key that is too strict reports every warning in a moved or
re-checked-out tree as new, until nobody reads the list (noise). A key that is
too loose, or a parser that misses a headline, reports a PR with a new warning
as clean (a false pass), which is the failure the script was written to end:
natter#268 was a warning in a `.treatAllWarnings(as: .error)` target that
three green builds did not show. Neither direction shows up as an error.

The fixtures are real lines. The warning blocks, the macro-expansion block, the
SwiftPM "unhandled files" lines and the colour escapes were read out of one
clean `swift build --build-tests` of 32901b8 (Swift 6.4, swiftlang-6.4.0.34.1,
Xcode 27.0, macOS 27.0.1), captured 2026-10-11. The `ConceptIcon` diagnostic is
what a scratch package with NatterStyle's settings (Swift 6 language mode,
`.treatAllWarnings(as: .error)`) printed for the init that natter#268 was
about, same day. Three fixtures are NOT from a log and say so where they are
defined: a two-file "unhandled" list, a warning of a shape the parser has no
rule for, and a header with another commit.

No build runs and no command is run: parse(), compare() and format_report()
take log TEXT, so this file passes strings in. The subprocess cases at the end
are the exception, and they only reach the script's argument, revision and
saved-log checks, which all answer before the first build starts. Some of them
run a copy of the script in a throwaway git repository, because the shapes of
history they need (a main that moved on after a branch was cut, a root with no
common ancestor) are not in a shallow CI checkout.

Python stdlib only. Exit 0 when everything passes, 1 otherwise.

    python3 scripts/test-check-warnings.py [-v]
"""

import contextlib
import io
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

# The same reason as scripts/test-update-app.py: importing warning_diff would
# leave a scripts/lib/__pycache__ behind that .gitignore has no rule for.
sys.dont_write_bytecode = True

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "scripts", "lib"))

import warning_diff as wd  # noqa: E402  (after the sys.path insert, deliberately)


# Two checkouts of the same tree. The first is where the fixtures were captured;
# the second is the shape of a temporary one the script builds in, which macOS
# reaches through /var as well as through /private/var.
CHECKOUT_A = "/Users/hevi/Projects/claude_code/speech_test/.claude/worktrees/agent-ae9fa0dce3cdd2241"
CHECKOUT_B = "/private/var/folders/9x/t3k0m1xs5j7d2w8q0000gn/T/natter-check-warnings.Zk3Qm2/base/natter"


def variable_never_mutated(root, line=44, col=13):
    """A located warning with a group, its excerpt and the group's footer."""
    return f"""{root}/Tests/NatterProtocolTests/ProjectionDisplayRequestTests.swift:{line}:{col}: warning: variable 'without' was never mutated; consider changing to 'let' constant [#VariableNeverMutated]
42 |     func outsideState() {{
43 |         var with = Projection()
44 |         var without = Projection()
   |             `- warning: variable 'without' was never mutated; consider changing to 'let' constant [#VariableNeverMutated]
45 |         with.apply(envelope(1, display(nil)))

[#VariableNeverMutated]: <https://docs.swift.org/compiler/documentation/diagnostics/variable-never-mutated>
"""


def trailing_closure(root, line=347, col=65):
    """A located warning with no group, as the compiler prints several."""
    return f"""{root}/Tests/NatterApprovalsTests/NarrationTests.swift:{line}:{col}: warning: trailing closure in this context is confusable with the body of the statement; pass as a parenthesized argument to silence this warning
345 |         // phrase is checked too because `riskSuffix` appends to it, and
347 |         for line in [ask.spokenAnnouncement] + Self.phrases.map {{ ask.spokenAnnouncement(object: $0) }} {{
    |                                                                 `- warning: trailing closure in this context is confusable with the body of the statement; pass as a parenthesized argument to silence this warning
"""


def macro_expansion(root, line=90):
    """The macro-expansion shape: the headline names no file."""
    return f"""macro expansion #require:1:22: warning: no calls to throwing functions occur within 'try' expression [#UnnecessaryEffectMarker]
`- {root}/Tests/NatterDisplayTests/PresentationPanelStepTests.swift:{line}:73: note: expanded code originates here
 88 |         let server = DisplayMCPServer {{ _ in .error("unused") }}
 90 |         let response = try #require(try await server.handle(line: line))
    |                            `- note: in expansion of macro 'require' here
    +--- macro expansion #require --------------------------------------
    |1 | Testing.__checkValue(try await server.handle(line: line),expression: .__fromSyntaxNode("try await server.handle(line: line)"),comments: [],isRequired: true,sourceLocation: Testing.SourceLocation.__here()).__required()
    |  |                      `- warning: no calls to throwing functions occur within 'try' expression [#UnnecessaryEffectMarker]
    +-------------------------------------------------------------------
"""


def unhandled(package, *files):
    """SwiftPM's package-level warning. `package` is the quoted name, which is
    the checkout's directory name. A single file is the only shape in the real
    log (20 of them); a list of several is an ASSUMED extension of it, one
    indented path per line."""
    head = (f"warning: '{package}': found {len(files)} file(s) which are unhandled; "
            f"explicitly declare them as resources or exclude from the target\n")
    return head + "".join(f"    {path}\n" for path in files)


CONCEPT_ICON = (
    "{root}/Sources/NatterStyle/SwiftUI/NatterStyleModifier.swift:{line}:13: warning: call to main "
    "actor-isolated initializer 'init(_:)' in a synchronous nonisolated context [#ActorIsolatedCall]\n"
    " 77 |             Text(titleKey)\n"
    " 78 |         }} icon: {{\n"
    " 79 |             ConceptIcon(concept)\n"
    "    |             `- warning: call to main actor-isolated initializer 'init(_:)' in a synchronous "
    "nonisolated context [#ActorIsolatedCall]\n"
    "\n"
    "[#ActorIsolatedCall]: <https://docs.swift.org/compiler/documentation/diagnostics/actor-isolated-call>\n")


def concept_icon(root, line=79):
    return CONCEPT_ICON.format(root=root, line=line)


# A headline from the real log, with the terminal's colour and the OSC-8
# hyperlink around the group name exactly as SwiftPM printed them into a
# redirected file.
COLOURED = (f"{CHECKOUT_A}/Tests/NatterProtocolTests/ProjectionDisplayRequestTests.swift:44:13: "
            "\x1b[1;33mwarning: \x1b[1;39mvariable 'without' was never mutated; consider changing to "
            "'let' constant\x1b[0;0m [#\x1b]8;;https://docs.swift.org/compiler/documentation/"
            "diagnostics/variable-never-mutated\x1b\\VariableNeverMutated\x1b]8;;\x1b\\]\n")


def keys(text, *roots):
    return {d.key for d in wd.parse(text, roots)}


class KeyTests(unittest.TestCase):
    """What makes two warnings the same one."""

    def test_the_same_warning_from_two_checkouts_is_one_key(self):
        in_a = variable_never_mutated(CHECKOUT_A)
        in_b = variable_never_mutated(CHECKOUT_B)
        self.assertEqual(keys(in_a, CHECKOUT_A), keys(in_b, CHECKOUT_B))
        self.assertEqual(
            keys(in_a, CHECKOUT_A),
            {("Tests/NatterProtocolTests/ProjectionDisplayRequestTests.swift",
              "variable 'without' was never mutated; consider changing to 'let' constant",
              "VariableNeverMutated")})

    def test_the_checkout_may_be_spelled_without_the_private_prefix(self):
        # /var/folders and /private/var/folders are one directory; a tool may
        # print either, and the script only ever tells the helper one of them.
        spelled = variable_never_mutated(CHECKOUT_B.replace("/private", "", 1))
        self.assertEqual(keys(spelled, CHECKOUT_B), keys(variable_never_mutated(CHECKOUT_A), CHECKOUT_A))

    def test_a_path_outside_every_root_stays_absolute(self):
        sdk = "/Applications/Xcode.app/SDKs/MacOSX27.0.sdk/Headers/JSValue.h"
        text = f"{sdk}:659:1: warning: something in a header [#ClangDeclarationImport]\n"
        self.assertEqual(keys(text, CHECKOUT_A), {(sdk, "something in a header", "ClangDeclarationImport")})

    def test_moved_line_and_column_numbers_do_not_change_the_key(self):
        before = variable_never_mutated(CHECKOUT_A, line=44, col=13)
        after = variable_never_mutated(CHECKOUT_A, line=61, col=9)
        self.assertEqual(keys(before, CHECKOUT_A), keys(after, CHECKOUT_A))

    def test_line_numbers_are_still_kept_for_display(self):
        [diag] = wd.parse(variable_never_mutated(CHECKOUT_A, line=61, col=9), [CHECKOUT_A])
        self.assertEqual((diag.line, diag.col), (61, 9))

    def test_a_different_diagnostic_text_is_a_different_warning(self):
        other = variable_never_mutated(CHECKOUT_A).replace("'without'", "'with'")
        self.assertNotEqual(keys(other, CHECKOUT_A), keys(variable_never_mutated(CHECKOUT_A), CHECKOUT_A))

    def test_the_same_text_in_another_file_is_a_different_warning(self):
        other = variable_never_mutated(CHECKOUT_A).replace("ProjectionDisplayRequestTests", "OtherTests", 1)
        self.assertNotEqual(keys(other, CHECKOUT_A), keys(variable_never_mutated(CHECKOUT_A), CHECKOUT_A))

    def test_the_group_is_part_of_the_key_and_may_be_absent(self):
        [grouped] = wd.parse(variable_never_mutated(CHECKOUT_A), [CHECKOUT_A])
        [ungrouped] = wd.parse(trailing_closure(CHECKOUT_A), [CHECKOUT_A])
        self.assertEqual(grouped.group, "VariableNeverMutated")
        self.assertEqual(ungrouped.group, "")
        self.assertNotIn("[#", grouped.text)
        regrouped = variable_never_mutated(CHECKOUT_A).replace("[#VariableNeverMutated]", "[#NoUsage]", 2)
        self.assertNotEqual(keys(regrouped, CHECKOUT_A), keys(variable_never_mutated(CHECKOUT_A), CHECKOUT_A))


class WhatIsAWarningTests(unittest.TestCase):
    """Which lines of a log count, and which are the same diagnostic again."""

    def test_the_excerpt_annotation_and_the_footer_are_not_second_warnings(self):
        # One diagnostic prints its message three times: the headline, the
        # annotation under the excerpt, and the group's footer. Counting more
        # than the headline would make the printed total three times too big.
        self.assertEqual(len(wd.parse(variable_never_mutated(CHECKOUT_A), [CHECKOUT_A])), 1)

    def test_notes_and_progress_lines_are_not_warnings(self):
        text = ("[1206 / 1380] NatterComposition\n"
                f"{CHECKOUT_A}/Sources/NatterApp/EventLoopWaker.swift:35:16: note: static property declared here\n"
                "Build complete! (136.60 secs)\n")
        self.assertEqual(wd.parse(text, [CHECKOUT_A]), [])

    def test_a_code_line_that_mentions_warning_is_not_a_warning(self):
        text = '657 | /// emits a warning: the value is unused\n 12 | // x.swift:1:2: warning: not real\n'
        self.assertEqual(wd.parse(text, []), [])

    def test_a_macro_expansion_warning_is_filed_under_the_file_it_expands_in(self):
        [diag] = wd.parse(macro_expansion(CHECKOUT_A), [CHECKOUT_A])
        self.assertEqual(diag.file, "Tests/NatterDisplayTests/PresentationPanelStepTests.swift")
        self.assertEqual((diag.line, diag.col), (90, 73))
        self.assertEqual(diag.group, "UnnecessaryEffectMarker")

    def test_a_new_macro_warning_in_another_file_is_not_hidden_by_an_old_one(self):
        # Without the re-filing every `#require` in every test file reads
        # "macro expansion #require:1:22" and the second one is invisible.
        elsewhere = macro_expansion(CHECKOUT_A).replace("PresentationPanelStepTests", "SomeOtherTests", 1)
        new, _ = wd.compare(wd.parse(macro_expansion(CHECKOUT_A), [CHECKOUT_A]),
                            wd.parse(macro_expansion(CHECKOUT_A) + elsewhere, [CHECKOUT_A]))
        self.assertEqual([key[0] for key, _ in new], ["Tests/NatterDisplayTests/SomeOtherTests.swift"])

    def test_a_macro_warning_with_no_origin_note_is_kept_not_dropped(self):
        headline = macro_expansion(CHECKOUT_A).splitlines()[0]
        [diag] = wd.parse(headline + "\n", [])
        self.assertEqual(diag.file, "(macro expansion)")

    def test_colour_and_hyperlink_escapes_are_removed(self):
        self.assertEqual(keys(COLOURED, CHECKOUT_A), keys(variable_never_mutated(CHECKOUT_A), CHECKOUT_A))

    def test_the_hyperlink_may_end_in_bel_instead_of_esc_backslash(self):
        bel = COLOURED.replace("\x1b\\", "\x07")
        self.assertEqual(keys(bel, CHECKOUT_A), keys(variable_never_mutated(CHECKOUT_A), CHECKOUT_A))

    def test_a_warning_about_a_file_with_no_line_keeps_the_file(self):
        # NOT from this log: the linker-style shape, a path and no line.
        text = f"{CHECKOUT_A}/.build/debug/foo.o: warning: object file was built for a newer macOS version\n"
        [diag] = wd.parse(text, [CHECKOUT_A])
        self.assertEqual((diag.file, diag.line), (".build/debug/foo.o", 0))
        self.assertEqual(diag.text, "object file was built for a newer macOS version")

    def test_a_location_with_a_line_and_no_column_is_read(self):
        # NOT from this log: the compiler's `<unknown>:0:` for a warning with no
        # source location.
        [diag] = wd.parse("<unknown>:0: warning: module was not compiled with library evolution\n", [])
        self.assertEqual((diag.file, diag.line, diag.col), ("<unknown>", 0, 0))

    def test_a_headline_of_a_shape_with_no_rule_is_kept_whole_rather_than_dropped(self):
        # NOT from a log, and invented to match no rule: the point is that an
        # unrecognised shape makes a comparison noisy, never blind.
        [diag] = wd.parse(f"[12 / 34] warning: something odd under {CHECKOUT_A}/Sources/A.swift\n", [CHECKOUT_A])
        self.assertEqual(diag.file, "")
        self.assertEqual(diag.text, "[12 / 34] warning: something odd under Sources/A.swift")

    def test_a_bare_warning_with_a_tool_prefix_keeps_the_tool(self):
        [diag] = wd.parse("ld: warning: ignoring duplicate libraries: '-lc++'\n", [])
        self.assertEqual(diag.text, "ld: ignoring duplicate libraries: '-lc++'")


class UnhandledFilesTests(unittest.TestCase):
    """SwiftPM's package-level warning, whose text changes with the checkout's
    directory name and whose list changes whenever a README is added."""

    def test_each_listed_file_is_its_own_warning(self):
        text = unhandled("agent-ae9fa0dce3cdd2241", f"{CHECKOUT_A}/Sources/NatterApp/README.md")
        [diag] = wd.parse(text, [CHECKOUT_A])
        self.assertEqual(diag.file, "Sources/NatterApp/README.md")
        self.assertEqual(diag.group, "")
        self.assertNotIn("agent-ae9fa0dce3cdd2241", diag.text)
        self.assertNotIn("1 file", diag.text)

    def test_the_quoted_package_name_is_the_directory_name_and_does_not_matter(self):
        in_a = unhandled("agent-ae9fa0dce3cdd2241", f"{CHECKOUT_A}/Sources/NatterApp/README.md")
        in_b = unhandled("natter", f"{CHECKOUT_B}/Sources/NatterApp/README.md")
        self.assertEqual(keys(in_a, CHECKOUT_A), keys(in_b, CHECKOUT_B))

    def test_a_new_readme_is_exactly_one_new_warning(self):
        # The case natter#268 names: the list under the warning changes. Joining
        # the files into one key would make every earlier README look new too.
        base = (unhandled("natter", f"{CHECKOUT_B}/Sources/NatterApp/README.md")
                + unhandled("natter", f"{CHECKOUT_B}/Sources/NatterAudio/README.md"))
        head = (unhandled("natter", f"{CHECKOUT_A}/Sources/NatterApp/README.md")
                + unhandled("natter", f"{CHECKOUT_A}/Sources/NatterAudio/README.md",
                            f"{CHECKOUT_A}/Sources/NatterAudio/NOTES.md")
                + unhandled("natter", f"{CHECKOUT_A}/Sources/NatterNew/README.md"))
        new, gone = wd.compare(wd.parse(base, [CHECKOUT_B]), wd.parse(head, [CHECKOUT_A]))
        self.assertEqual([key[0] for key, _ in new], ["Sources/NatterAudio/NOTES.md", "Sources/NatterNew/README.md"])
        self.assertEqual(gone, [])

    def test_excluding_a_readme_makes_its_warning_gone_not_new(self):
        base = unhandled("natter", f"{CHECKOUT_B}/Sources/NatterApp/README.md",
                         f"{CHECKOUT_B}/Sources/NatterApp/NOTES.md")
        head = unhandled("natter", f"{CHECKOUT_A}/Sources/NatterApp/NOTES.md")
        new, gone = wd.compare(wd.parse(base, [CHECKOUT_B]), wd.parse(head, [CHECKOUT_A]))
        self.assertEqual(new, [])
        self.assertEqual([key[0] for key, _ in gone], ["Sources/NatterApp/README.md"])

    def test_a_list_that_cannot_be_read_still_leaves_one_warning(self):
        # A warning that names files but lists none must not vanish.
        text = ("warning: 'natter': found 2 file(s) which are unhandled; explicitly declare them as "
                "resources or exclude from the target\n")
        [diag] = wd.parse(text, [])
        self.assertEqual(diag.file, "")
        self.assertIn("unhandled", diag.text)

    def test_the_list_ends_where_the_indented_paths_end(self):
        text = (unhandled("natter", f"{CHECKOUT_A}/Sources/A/README.md")
                + variable_never_mutated(CHECKOUT_A))
        self.assertEqual(len(wd.parse(text, [CHECKOUT_A])), 2)

    def test_another_bare_package_warning_loses_only_the_package_name(self):
        text = "warning: 'agent-ae9fa0dce3cdd2241': dependency 'foo' is not used by any target\n"
        [diag] = wd.parse(text, [])
        self.assertEqual((diag.file, diag.text), ("", "dependency 'foo' is not used by any target"))


class CompareTests(unittest.TestCase):

    def parse(self, text, root=CHECKOUT_A):
        return wd.parse(text, [root])

    def test_a_genuinely_new_warning_is_new(self):
        base = self.parse(variable_never_mutated(CHECKOUT_B), CHECKOUT_B)
        head = self.parse(variable_never_mutated(CHECKOUT_A) + concept_icon(CHECKOUT_A))
        new, gone = wd.compare(base, head)
        self.assertEqual([(key[0], key[2]) for key, _ in new],
                         [("Sources/NatterStyle/SwiftUI/NatterStyleModifier.swift", "ActorIsolatedCall")])
        self.assertEqual(gone, [])

    def test_a_warning_that_went_away_is_gone(self):
        base = self.parse(variable_never_mutated(CHECKOUT_B) + trailing_closure(CHECKOUT_B), CHECKOUT_B)
        head = self.parse(trailing_closure(CHECKOUT_A))
        new, gone = wd.compare(base, head)
        self.assertEqual(new, [])
        self.assertEqual([key[2] for key, _ in gone], ["VariableNeverMutated"])

    def test_an_unrelated_edit_that_only_moves_lines_is_clean(self):
        base = self.parse(variable_never_mutated(CHECKOUT_B, 44, 13)
                          + trailing_closure(CHECKOUT_B, 347, 65), CHECKOUT_B)
        head = self.parse(variable_never_mutated(CHECKOUT_A, 58, 13)
                          + trailing_closure(CHECKOUT_A, 361, 65))
        self.assertEqual(wd.compare(base, head), ([], []))

    def test_the_same_warning_printed_twice_is_one_warning(self):
        # Each of NatterApp's four warnings is printed twice in one clean build
        # (measured 2026-10-11). Counting lines would call a build that merely
        # printed one twice a regression.
        once = self.parse(trailing_closure(CHECKOUT_A))
        twice = self.parse(trailing_closure(CHECKOUT_A) * 2)
        self.assertEqual(len(twice), 2)
        self.assertEqual(wd.compare(once, twice), ([], []))

    def test_two_identical_warnings_in_one_file_are_one_key_and_a_third_is_missed(self):
        # The documented blind spot, pinned so that closing it is a decision
        # and not an accident. Un-isolating ConceptIcon.init warns at both of
        # its call sites in NatterStyleModifier.swift (lines 79 and 87), and
        # the script reports one warning. Adding a THIRD identical one to a
        # file that already has two is not reported at all.
        two = self.parse(concept_icon(CHECKOUT_A, 79) + concept_icon(CHECKOUT_A, 87))
        self.assertEqual(len(wd.by_key(two)), 1)
        three = self.parse(concept_icon(CHECKOUT_A, 79) + concept_icon(CHECKOUT_A, 87) + concept_icon(CHECKOUT_A, 95))
        self.assertEqual(wd.compare(two, three), ([], []))

    def test_a_warning_whose_text_changed_is_new_and_the_old_one_gone(self):
        base = self.parse(variable_never_mutated(CHECKOUT_B), CHECKOUT_B)
        head = self.parse(variable_never_mutated(CHECKOUT_A).replace("'without'", "'renamed'"))
        new, gone = wd.compare(base, head)
        self.assertEqual((len(new), len(gone)), (1, 1))


class ReportTests(unittest.TestCase):

    def logs(self, base_text, head_text):
        return (wd.format_header("a" * 40, "Apple Swift version 6.4", CHECKOUT_B, "/scratch/b") + base_text,
                wd.format_header("b" * 40, "Apple Swift version 6.4", CHECKOUT_A, "/scratch/a") + head_text)

    def run_compare(self, base_log, head_log):
        paths = []
        for text in (base_log, head_log):
            handle = tempfile.NamedTemporaryFile("w", suffix=".log", delete=False)
            handle.write(text)
            handle.close()
            self.addCleanup(os.unlink, handle.name)
            paths.append(handle.name)
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            try:
                status = wd.main(["compare", *paths])
            except SystemExit as stop:
                status = stop.code
        return status, out.getvalue(), err.getvalue()

    def test_no_new_warning_exits_0_and_says_what_went_away(self):
        status, out, _ = self.run_compare(*self.logs(
            variable_never_mutated(CHECKOUT_B) + trailing_closure(CHECKOUT_B), trailing_closure(CHECKOUT_A)))
        self.assertEqual(status, 0)
        self.assertIn("GONE from head, for information (1):", out)
        self.assertIn("check-warnings: OK:", out)
        self.assertNotIn("NEW in head", out)

    def test_a_new_warning_exits_1_names_it_and_ends_on_the_verdict(self):
        status, out, _ = self.run_compare(*self.logs(
            trailing_closure(CHECKOUT_B),
            trailing_closure(CHECKOUT_A) + concept_icon(CHECKOUT_A, 79) + concept_icon(CHECKOUT_A, 87)))
        self.assertEqual(status, 1)
        self.assertIn("NEW in head, not in base (1):", out)
        self.assertIn("Sources/NatterStyle/SwiftUI/NatterStyleModifier.swift:79:13, 87:13", out)
        self.assertIn("warning: call to main actor-isolated initializer 'init(_:)' in a synchronous "
                      "nonisolated context [#ActorIsolatedCall]", out)
        self.assertTrue(out.rstrip().splitlines()[-1].startswith("check-warnings: FAIL: 1 warning(s) in bbbbbbb"))

    def test_a_warning_in_many_places_is_cut_short_and_one_with_no_file_says_so(self):
        many = "".join(trailing_closure(CHECKOUT_A, line=10 * n) for n in range(1, 7))
        linker = "ld: warning: ignoring duplicate libraries: '-lc++'\n"
        _, out, _ = self.run_compare(*self.logs("", many + linker))
        self.assertIn("Tests/NatterApprovalsTests/NarrationTests.swift:10:65, 20:65, 30:65, 40:65 and 2 more", out)
        self.assertIn("(no file)", out)
        self.assertIn("warning: ld: ignoring duplicate libraries: '-lc++'", out)

    def test_the_report_names_both_commits_and_both_totals(self):
        _, out, _ = self.run_compare(*self.logs(trailing_closure(CHECKOUT_B) * 2, trailing_closure(CHECKOUT_A)))
        self.assertIn("base aaaaaaa: 1 distinct warning(s) (2 printed)", out)
        self.assertIn("head bbbbbbb: 1 distinct warning(s) (1 printed)", out)

    def test_a_log_with_no_header_is_not_compared(self):
        status, _, err = self.run_compare(variable_never_mutated(CHECKOUT_A), variable_never_mutated(CHECKOUT_A))
        self.assertEqual(status, 2)
        self.assertIn("is not a check-warnings log", err)

    def test_a_crash_in_the_reader_exits_2_and_not_1(self):
        # Python exits 1 on an uncaught exception, which the exit contract reads
        # as "head has a new warning": a bug here would pass for a finding.
        original = wd.parse
        self.addCleanup(setattr, wd, "parse", original)
        wd.parse = lambda *args, **kwargs: 1 / 0
        status, _, err = self.run_compare(*self.logs(trailing_closure(CHECKOUT_B), trailing_closure(CHECKOUT_A)))
        self.assertEqual(status, 2)
        self.assertIn("ZeroDivisionError", err)

    def test_a_missing_log_exits_2(self):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            status = wd.main(["compare", "/nonexistent/base.log", "/nonexistent/head.log"])
        self.assertEqual(status, 2)

    def test_the_header_gives_the_roots_to_strip(self):
        # A saved log is read later, by a run with other directories: what it
        # was built in has to travel with it.
        log = wd.format_header("a" * 40, "swift", CHECKOUT_B, "/scratch/b") + variable_never_mutated(CHECKOUT_B)
        header, body = wd.split_log(log)
        self.assertEqual(header["root"], CHECKOUT_B)
        self.assertEqual(keys(body, header["root"]), keys(variable_never_mutated(CHECKOUT_A), CHECKOUT_A))


class HeaderTests(unittest.TestCase):
    SWIFT = ("swift-driver version: 1.168.6 Apple Swift version 6.4 (swiftlang-6.4.0.34.1 "
             "clang-2100.3.34.1) Target: arm64-apple-macosx27.0.0")
    COMMIT = "32901b87ade068e15ac629ed1b5028414e313d93"

    def header(self, **override):
        fields = dict(commit=self.COMMIT, swift=self.SWIFT, root=CHECKOUT_A, scratch="/scratch/a")
        fields.update(override)
        return wd.format_header(**fields)

    def test_a_header_reads_back_and_leaves_the_raw_output_whole(self):
        raw = "warning: x\n---\nstill raw output\n"
        header, body = wd.split_log(self.header() + raw)
        self.assertEqual((header["commit"], header["swift"], header["root"], header["scratch"]),
                         (self.COMMIT, self.SWIFT, CHECKOUT_A, "/scratch/a"))
        self.assertEqual(body, raw)

    def test_a_log_for_the_right_commit_and_compiler_is_accepted(self):
        header, _ = wd.split_log(self.header() + "x")
        self.assertEqual(wd.problems_with(header, self.COMMIT, self.SWIFT), [])

    def test_a_log_of_another_commit_is_refused(self):
        # A stale base log hides a warning the real base does not have, which
        # is a false pass, so it must stop the run and not just be noted.
        header, _ = wd.split_log(self.header() + "x")
        [problem] = wd.problems_with(header, "0" * 40, self.SWIFT)
        self.assertIn(self.COMMIT, problem)
        self.assertIn("0" * 40, problem)

    def test_a_log_from_another_compiler_is_refused(self):
        header, _ = wd.split_log(self.header() + "x")
        [problem] = wd.problems_with(header, self.COMMIT, self.SWIFT.replace("6.4", "6.2"))
        self.assertIn("two compilers disagree about warnings", problem)

    def test_a_log_with_no_header_is_refused(self):
        header, body = wd.split_log("warning: x\n")
        self.assertIsNone(header)
        self.assertEqual(body, "warning: x\n")
        [problem] = wd.problems_with(header, self.COMMIT, self.SWIFT)
        self.assertIn("no check-warnings header", problem)

    def test_a_log_in_another_format_version_is_refused(self):
        header, _ = wd.split_log(self.header().replace(": 1\n", ": 2\n", 1) + "x")
        [problem] = wd.problems_with(header, self.COMMIT, self.SWIFT)
        self.assertIn("log format 2", problem)

    def test_a_header_that_never_ends_is_not_a_header(self):
        header, _ = wd.split_log("check-warnings-log: 1\ncommit: abc\n")
        self.assertIsNone(header)

    def test_a_value_with_a_newline_cannot_break_the_header(self):
        header, _ = wd.split_log(wd.format_header(self.COMMIT, "line one\nline two", CHECKOUT_A, "/s") + "x")
        self.assertEqual(header["swift"], "line one line two")


class ScriptTestCase(unittest.TestCase):
    """Helpers for running check-warnings.sh; no cases of its own."""

    SCRIPT = os.path.join(ROOT, "scripts", "check-warnings.sh")

    def run_script(self, *args):
        return subprocess.run([self.SCRIPT, *args], capture_output=True, text=True, timeout=120)

    def assert_cannot_run(self, result, phrase):
        # 2 is "this script could not run" in the repo's exit contract
        # (docs/DEV-LOOP.md); 1 would read as "your change adds a warning".
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn(phrase, result.stderr)

    def write_log_of(self, commit):
        handle = tempfile.NamedTemporaryFile("w", suffix=".log", delete=False)
        handle.write(wd.format_header(commit, "Apple Swift version 6.4", CHECKOUT_A, "/scratch/a") + "x\n")
        handle.close()
        self.addCleanup(os.unlink, handle.name)
        return handle.name


class ScriptSurfaceTests(ScriptTestCase):
    """What check-warnings.sh answers before it builds anything.

    Every case here ends in an argument or preflight check, which is reached
    before the first `git archive` or `swift build`, so none of them builds.
    """

    def test_help_prints_the_whole_header_and_nothing_after_it(self):
        # The header is also the script's documentation, printed by --help; if
        # the printing stopped at a fixed line number it would rot whenever the
        # header grew, so it stops at the first line that is not a comment. The
        # expected text is worked out here, independently, from the file: the
        # comment block after the shebang, with its `# ` markers taken off.
        with open(self.SCRIPT, encoding="utf-8") as handle:
            after_shebang = handle.read().splitlines()[1:]
        header = []
        for line in after_shebang:
            if not line.startswith("#"):
                break
            header.append(line[2:] if line.startswith("# ") else line[1:])
        result = self.run_script("--help")
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "\n".join(header) + "\n")
        self.assertIn("Usage: scripts/check-warnings.sh", result.stdout)
        self.assertIn("WHAT IT CAN MISS", result.stdout)
        self.assertGreater(len(after_shebang), len(header))  # there is code after the header

    def test_an_unknown_argument_exits_2(self):
        self.assert_cannot_run(self.run_script("--nonsense"), "unknown argument")

    def test_no_base_exits_2(self):
        self.assert_cannot_run(self.run_script(), "needs a base")

    def test_a_third_revision_exits_2(self):
        self.assert_cannot_run(self.run_script("HEAD", "HEAD", "HEAD"), "too many arguments")

    def test_a_flag_missing_its_value_exits_2(self):
        self.assert_cannot_run(self.run_script("--base-log"), "--base-log needs a file")
        self.assert_cannot_run(self.run_script("--save-logs"), "--save-logs needs a directory")

    def test_a_base_that_does_not_resolve_exits_2(self):
        self.assert_cannot_run(self.run_script("no-such-revision-268"), "does not resolve")

    def test_a_head_that_does_not_resolve_exits_2(self):
        self.assert_cannot_run(self.run_script("HEAD", "no-such-revision-268"), "does not resolve")

    def test_a_base_log_that_does_not_exist_exits_2(self):
        self.assert_cannot_run(self.run_script("--base-log", "/nonexistent/base.log", "HEAD"),
                               "/nonexistent/base.log")

    def test_a_base_log_of_another_commit_exits_2_without_building(self):
        result = self.run_script("--base-log", self.write_log_of("0" * 40), "HEAD")
        self.assert_cannot_run(result, "base is")
        self.assertNotIn("merge base", result.stdout)  # base is HEAD itself: nothing to substitute


class ScriptHistoryTests(ScriptTestCase):
    """The same script, run in a throwaway repository whose history has the shapes
    the real one has: a main that moved on after a branch was cut, and a root with
    no ancestor in common. Still nothing is built: each case ends in a check that
    comes before the first `git archive`."""

    def make_repo(self):
        repo = tempfile.mkdtemp(prefix="check-warnings-test.")
        self.addCleanup(shutil.rmtree, repo, True)
        os.makedirs(os.path.join(repo, "scripts", "lib"))
        shutil.copy(self.SCRIPT, os.path.join(repo, "scripts"))
        shutil.copy(os.path.join(ROOT, "scripts", "lib", "warning_diff.py"), os.path.join(repo, "scripts", "lib"))

        def git(*args):
            # No signing, no hooks, no identity from the machine's own config.
            done = subprocess.run(
                ["git", "-c", "user.name=test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false",
                 "-c", "core.hooksPath=/dev/null", "-C", repo, *args],
                capture_output=True, text=True, check=True)
            return done.stdout.strip()

        def commit(name):
            with open(os.path.join(repo, name), "w", encoding="utf-8") as handle:
                handle.write(name)
            git("add", "-A")
            git("commit", "-q", "-m", name)
            return git("rev-parse", "HEAD")

        git("init", "-q", "-b", "main")
        return os.path.join(repo, "scripts", "check-warnings.sh"), git, commit

    def test_a_main_that_moved_on_is_replaced_by_the_merge_base(self):
        # The branch is cut at `cut`; main then gets a commit of its own. Compared
        # with main's tip, a warning that commit fixed would be reported as the
        # branch's new one. The saved log below is of main's tip, so if the script
        # used the tip it would accept the log; it must refuse it, naming `cut`.
        script, git, commit = self.make_repo()
        cut = commit("cut")
        git("checkout", "-q", "-b", "feature")
        commit("on the branch")
        git("checkout", "-q", "main")
        tip = commit("main moves on")
        result = subprocess.run([script, "--base-log", self.write_log_of(tip), "main", "feature"],
                                capture_output=True, text=True, timeout=120)
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("is not an ancestor of head, so base is the merge base " + cut[:7], result.stdout)
        self.assertIn(f"but base is {cut}", result.stderr)

    def test_a_base_that_is_already_an_ancestor_is_left_alone(self):
        script, git, commit = self.make_repo()
        cut = commit("cut")
        commit("on the branch")
        result = subprocess.run([script, "--base-log", self.write_log_of("0" * 40), cut, "HEAD"],
                                capture_output=True, text=True, timeout=120)
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertNotIn("merge base", result.stdout)
        self.assertIn(f"but base is {cut}", result.stderr)

    def test_a_root_with_no_common_ancestor_exits_2(self):
        script, git, commit = self.make_repo()
        commit("main")
        empty = git("hash-object", "-w", "-t", "tree", "/dev/null")
        git("branch", "lone", git("commit-tree", empty, "-m", "an unrelated root"))
        result = subprocess.run([script, "main", "lone"], capture_output=True, text=True, timeout=120)
        self.assert_cannot_run(result, "have no common ancestor")

    def test_a_head_with_nothing_of_its_own_exits_2_instead_of_comparing_a_commit_with_itself(self):
        # Uncommitted work on a branch still at main's tip is the usual way to get
        # here, and "no new warnings" for a head that was never built is the false
        # pass this refuses to print.
        script, git, commit = self.make_repo()
        commit("main")
        result = subprocess.run([script, "main"], capture_output=True, text=True, timeout=120)
        self.assert_cannot_run(result, "adds no commit to base")

    def test_a_head_already_in_base_exits_2_too(self):
        script, git, commit = self.make_repo()
        commit("older")
        git("branch", "behind")
        commit("newer")
        result = subprocess.run([script, "main", "behind"], capture_output=True, text=True, timeout=120)
        self.assert_cannot_run(result, "adds no commit to base")


def main():
    runner = unittest.TextTestRunner(verbosity=2 if "-v" in sys.argv else 1)
    suite = unittest.defaultTestLoader.loadTestsFromModule(sys.modules[__name__])
    result = runner.run(suite)
    if result.wasSuccessful():
        print("check-warnings OK: %d checks over the warning key, the log reader, the "
              "comparison, the saved-log header and the script's argument surface" % result.testsRun)
        return 0
    return 1


if __name__ == "__main__":
    sys.exit(main())
