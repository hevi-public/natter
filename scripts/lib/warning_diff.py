#!/usr/bin/env python3
"""The part of scripts/check-warnings.sh that decides (natter#268).

check-warnings.sh builds a base and a head and asks whether head has a compiler
warning that base does not. Everything it can get wrong without looking wrong
is in this file, so that scripts/test-check-warnings.py can drive it with log
lines instead of two builds:

  - Which lines of a `swift build` log are warnings. A diagnostic prints as a
    headline, then a source excerpt that repeats the message, then notes; only
    the headline counts. Three headline shapes carry no file:line:col of their
    own and are read specially: SwiftPM's "found N file(s) which are
    unhandled" (the files are on the lines after it), a warning inside a macro
    expansion (the real file is on the note after it), and a bare `warning:`.
    A headline that fits none of them is still kept, whole, rather than
    dropped: an unrecognised shape must make a comparison noisy, never blind.
  - What makes two warnings the same one. The key is (file relative to the
    checkout, diagnostic text, diagnostic group); line and column are kept for
    display only. The absolute path of the checkout, the package name SwiftPM
    quotes (it is the checkout's directory name), terminal colour and the
    OSC-8 hyperlink around a group name are all removed first.
  - Whether a saved log may stand in for a build of base: the header
    check-warnings.sh writes ahead of the raw output says which commit, which
    compiler and which checkout directories it came from, and a log that does
    not match is refused.

Warnings are compared as a SET of keys. Printing the same warning twice is
ordinary in this package (each of NatterApp's four is printed twice in one
clean build, measured 2026-10-11; why is not established), which rules out
counting lines. What a set cannot see is listed in check-warnings.sh's header.

Python stdlib only; nothing here shells out. Exit 0 when there is no new
warning, 1 when there is, 2 when the answer cannot be given (a log that is not
one, an unreadable file, a crash in this file), matching the repo's exit
contract (docs/DEV-LOOP.md).
"""

import argparse
import os
import re
import sys
import traceback
from collections import OrderedDict, namedtuple

sys.dont_write_bytecode = True

# ------------------------------------------------------------------ the log

# SwiftPM prints colour and OSC-8 hyperlinks into a redirected log (measured
# 2026-10-11, Swift 6.4); check-warnings.sh asks for none, and a log saved from
# a terminal may still carry them. OSC 8 ends with ESC \ or BEL.
ESCAPES = re.compile(r"\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b\[[0-?]*[ -/]*[@-~]")
NEWLINES = re.compile(r"\r\n|\n|\r")

# A source excerpt line starts with its line number ("657 | ..."), so a digit at
# column 0 is never a headline. A headline starts at column 0 with a path, with
# `macro expansion`, with `warning:` or with the tool that printed it.
EXCERPT = re.compile(r"^\d+ \|")
LOCATED = re.compile(r"^(?P<path>[/<].*?):(?P<line>\d+)(?::(?P<col>\d+))?: warning: (?P<msg>.*)$")
MACRO = re.compile(r"^macro expansion \S+:\d+:\d+: warning: (?P<msg>.*)$")
ORIGIN = re.compile(r"^\s*`- (?P<path>/.*?):(?P<line>\d+):(?P<col>\d+): note: expanded code originates here")
BARE = re.compile(r"^(?:(?P<tool>[^\s:]+): )?warning: (?P<msg>.*)$")
UNHANDLED = re.compile(r"^'[^']*': found \d+ file\(s\) which are unhandled; (?P<rest>.*)$")
PACKAGE_PREFIX = re.compile(r"^'[^']*': ")
UNHANDLED_FILE = re.compile(r"^\s+(?P<path>/\S.*)$")
GROUP = re.compile(r"^(?P<text>.*?)(?: \[#(?P<group>[A-Za-z0-9_]+)\])?$")

# How far past a macro-expansion headline to look for the note naming the file.
ORIGIN_REACH = 6

HEADER_MAGIC = "check-warnings-log"
HEADER_VERSION = "1"
HEADER_END = "---"


class Diag(namedtuple("Diag", "file text group line col")):
    """One warning. `key` is what makes it the same warning in another build;
    `line` and `col` (0 when there are none) only say where to look."""

    @property
    def key(self):
        return (self.file, self.text, self.group)


def strip_escapes(text):
    return ESCAPES.sub("", text)


def root_variants(roots):
    """Every spelling of the checkout directories the log may use: as given,
    with symlinks resolved, and without the /private macOS puts in front of
    /tmp and /var. Longest first, so a root inside another is not half-removed."""
    spellings = set()
    for root in roots:
        root = (root or "").rstrip("/")
        if not root.startswith("/"):
            continue
        for spelling in (root, os.path.realpath(root)):
            spellings.add(spelling)
            if spelling.startswith("/private/"):
                spellings.add(spelling[len("/private"):])
    return sorted(spellings, key=len, reverse=True)


def relative(path, roots):
    for root in roots:
        if path.startswith(root + "/"):
            return path[len(root) + 1:]
    return path


def clean_text(text, roots):
    for root in roots:
        text = text.replace(root + "/", "")
    return " ".join(text.split())


def split_group(msg, roots):
    match = GROUP.match(msg)
    return clean_text(match.group("text"), roots), match.group("group") or ""


def macro_origin(lines, start, roots):
    """The file a macro-expansion warning is really in: the note on one of the
    lines after it. None when there is no such note."""
    for line in lines[start:start + ORIGIN_REACH]:
        match = ORIGIN.match(line)
        if match:
            return relative(match.group("path"), roots), int(match.group("line")), int(match.group("col"))
    return None


def unhandled_files(lines, start, roots):
    """The indented paths listed under an "unhandled files" warning."""
    files = []
    for line in lines[start:]:
        match = UNHANDLED_FILE.match(line)
        if not match:
            break
        files.append(relative(match.group("path").strip(), roots))
    return files


def parse(text, roots=()):
    """Every warning in a build log, as Diag values in log order (repeats kept)."""
    roots = root_variants(roots)
    lines = NEWLINES.split(strip_escapes(text))
    found = []
    for index, line in enumerate(lines):
        if not line or line[0].isspace() or EXCERPT.match(line):
            continue
        found.extend(read_headline(line, lines, index + 1, roots))
    return found


def read_headline(line, lines, after, roots):
    macro = MACRO.match(line)
    if macro:
        text, group = split_group(macro.group("msg"), roots)
        file, row, col = macro_origin(lines, after, roots) or ("(macro expansion)", 0, 0)
        return [Diag(file, text, group, row, col)]
    located = LOCATED.match(line)
    if located:
        text, group = split_group(located.group("msg"), roots)
        return [Diag(relative(located.group("path"), roots), text, group,
                     int(located.group("line")), int(located.group("col") or 0))]
    bare = BARE.match(line)
    if bare:
        return read_bare(bare, lines, after, roots)
    if "warning:" in line:
        return [Diag("", clean_text(line, roots), "", 0, 0)]
    return []


def read_bare(bare, lines, after, roots):
    msg = bare.group("msg")
    unhandled = UNHANDLED.match(msg)
    if unhandled:
        # One warning per file. The count and the package name (the checkout's
        # directory name) change with the list and the directory, so they are
        # left out of the text. A list that cannot be read still leaves one
        # warning behind, with no file, rather than none.
        text = clean_text("found file(s) which are unhandled; " + unhandled.group("rest"), roots)
        return [Diag(file, text, "", 0, 0) for file in unhandled_files(lines, after, roots) or [""]]
    text, group = split_group(PACKAGE_PREFIX.sub("", msg), roots)
    tool = bare.group("tool")
    if tool and tool.startswith("/"):
        # `/path/to/foo.o: warning: ...`, a warning about a file with no line.
        return [Diag(relative(tool, roots), text, group, 0, 0)]
    return [Diag("", f"{tool}: {text}" if tool else text, group, 0, 0)]


# ---------------------------------------------------------------- comparing

def by_key(diags):
    grouped = OrderedDict()
    for diag in diags:
        grouped.setdefault(diag.key, []).append(diag)
    return grouped


def compare(base, head):
    """(new, gone): warnings of head whose key base lacks, and the reverse.
    Each is a list of (key, [Diag...]) sorted by key."""
    base_by, head_by = by_key(base), by_key(head)
    new = [(key, head_by[key]) for key in sorted(head_by) if key not in base_by]
    gone = [(key, base_by[key]) for key in sorted(base_by) if key not in head_by]
    return new, gone


def where(file, diags, limit=4):
    """`file:line:col`, then the other places in that file as `line:col`. Line
    numbers are display only; this is the only place they are used."""
    if not file:
        return "(no file)"
    spots = []
    for diag in diags:
        spot = f"{diag.line}:{diag.col}"
        if diag.line and spot not in spots:
            spots.append(spot)
    shown = ", ".join(spots[:limit]) + (f" and {len(spots) - limit} more" if len(spots) > limit else "")
    return f"{file}:{shown}" if shown else file


def describe(key, diags):
    file, text, group = key
    suffix = f" [#{group}]" if group else ""
    return [f"  {where(file, diags)}", f"      warning: {text}{suffix}"]


def format_report(base_name, head_name, base, head):
    """(report text, whether head has a warning base lacks)."""
    new, gone = compare(base, head)
    lines = [f"check-warnings: base {base_name}: {len(by_key(base))} distinct warning(s) ({len(base)} printed)",
             f"check-warnings: head {head_name}: {len(by_key(head))} distinct warning(s) ({len(head)} printed)"]
    if new:
        lines += ["", f"NEW in head, not in base ({len(new)}):"]
        for key, diags in new:
            lines += describe(key, diags)
    if gone:
        lines += ["", f"GONE from head, for information ({len(gone)}):"]
        for key, diags in gone:
            lines += describe(key, diags)
    verdict = (f"FAIL: {len(new)} warning(s) in {head_name} that {base_name} does not have" if new
               else f"OK: no warning in {head_name} that {base_name} does not have")
    return "\n".join(lines + ["", f"check-warnings: {verdict}"]) + "\n", bool(new)


# ------------------------------------------------------------------ headers

def format_header(commit, swift, root, scratch):
    """The lines written ahead of the raw output of a build, so that a saved
    log says what it is a log of."""
    fields = [("commit", commit), ("swift", swift), ("root", root), ("scratch", scratch)]
    body = "".join(f"{name}: {' '.join(str(value).split())}\n" for name, value in fields)
    return f"{HEADER_MAGIC}: {HEADER_VERSION}\n{body}{HEADER_END}\n"


def split_log(text):
    """(header dict, raw output); the header is None when there is none."""
    lines = text.split("\n")
    if not lines[0].startswith(HEADER_MAGIC + ":"):
        return None, text
    header = {"version": lines[0].split(":", 1)[1].strip()}
    for index, line in enumerate(lines[1:], start=1):
        if line == HEADER_END:
            return header, "\n".join(lines[index + 1:])
        name, _, value = line.partition(":")
        header[name.strip()] = value.strip()
    return None, text


def problems_with(header, commit, swift):
    """Why a saved log cannot stand in for a build of `commit` with this
    compiler. Empty when it can."""
    if header is None:
        return ["it has no check-warnings header, so nothing says which commit or compiler it is "
                "a log of (make one with --save-logs)"]
    found = []
    if header.get("version") != HEADER_VERSION:
        found.append(f"it is log format {header.get('version')}, this script reads {HEADER_VERSION}")
    if header.get("commit") != commit:
        found.append(f"it is a log of commit {header.get('commit')}, but base is {commit}")
    if header.get("swift") != " ".join(swift.split()):
        found.append(f"it was built with '{header.get('swift')}', this machine builds with "
                     f"'{' '.join(swift.split())}'; two compilers disagree about warnings, so the "
                     f"difference would be noise")
    return found


# ---------------------------------------------------------------------- CLI

def read_log(path):
    with open(path, encoding="utf-8", errors="replace") as handle:
        return handle.read()


def load(path):
    """(commit, [Diag...]) of a saved log; SystemExit(2) if it is not one."""
    header, body = split_log(read_log(path))
    if header is None:
        print(f"check-warnings: {path} is not a check-warnings log", file=sys.stderr)
        raise SystemExit(2)
    return header.get("commit", "?")[:7], parse(body, [header.get("root"), header.get("scratch")])


def cmd_header(args):
    sys.stdout.write(format_header(args.commit, args.swift, args.root, args.scratch))
    return 0


def cmd_verify(args):
    header, _ = split_log(read_log(args.log))
    found = problems_with(header, args.commit, args.swift)
    for problem in found:
        print(f"check-warnings: {args.log}: {problem}", file=sys.stderr)
    return 2 if found else 0


def cmd_compare(args):
    base_name, base = load(args.base_log)
    head_name, head = load(args.head_log)
    report, failed = format_report(base_name, head_name, base, head)
    sys.stdout.write(report)
    return 1 if failed else 0


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(dest="command", required=True)

    header = sub.add_parser("header", help="print the header for a log")
    for flag in ("--commit", "--swift", "--root", "--scratch"):
        header.add_argument(flag, required=True)
    header.set_defaults(run=cmd_header)

    verify = sub.add_parser("verify", help="refuse a saved log that is not a log of this commit")
    verify.add_argument("log")
    verify.add_argument("--commit", required=True)
    verify.add_argument("--swift", required=True)
    verify.set_defaults(run=cmd_verify)

    compare_cmd = sub.add_parser("compare", help="report what head has that base lacks")
    compare_cmd.add_argument("base_log")
    compare_cmd.add_argument("head_log")
    compare_cmd.set_defaults(run=cmd_compare)

    args = parser.parse_args(argv)
    try:
        return args.run(args)
    except OSError as error:
        print(f"check-warnings: {error}", file=sys.stderr)
        return 2
    except Exception:
        # Python exits 1 on an uncaught exception, which the exit contract reads
        # as "head has a new warning". A crash here is "could not run".
        traceback.print_exc()
        return 2


if __name__ == "__main__":
    sys.exit(main())
