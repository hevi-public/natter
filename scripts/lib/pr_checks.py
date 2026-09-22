"""The PR-body checks behind scripts/check-pr-body.py: what a PR's description
must say, given what its diff did. Pure functions over strings and
already-computed facts, so scripts/test-quality-checks.py can drive them
without a repository.

Three rules, decided by the owner on 2026-09-22. Each one turns a
CONVENTIONS rule that used to depend on a reviewer noticing into a check:

1. Every WORSE row in the quality-delta report is named, with a reason, in the
   body's `## Quality deltas` table (CONVENTIONS §3). Before this it only
   defaulted a reviewer to QUESTION (ADR 0007, amended 2026-09-22).
2. A changed, removed or untagged `.security` test is named in a
   `## Security tests` section, and a change to any file that holds one needs
   the section too (CONVENTIONS §6).
3. A diff touching the approval path answers all 13 questions of
   docs/SECURITY-REVIEW-CHECKLIST.md (CONVENTIONS §7). The path list is read
   from that document's `paths` block, so it exists in one place.

A check can only prove a reason was written down, not that it is a good one;
judging it stays with the reviewer and the owner.
"""

import os
import re

COMMENT = re.compile(r"<!--.*?-->", re.S)
MD_HEADING = re.compile(r"^\s{0,3}#{1,6}\s+(.+?)\s*#*\s*$")
HTML_HEADING = re.compile(r"<h[1-6][^>]*>(.*?)</h[1-6]>", re.I)
PLACEHOLDER = {"", "-", "—", "–"}


def strip_comments(body):
    return COMMENT.sub("", body or "")


def sections(body):
    """{lowercased heading: text under it} for markdown `#` headings and
    `<hN>` headings (the template's security checklist sits in a
    `<summary><h2>…</h2>` so that it can fold)."""
    found, current, lines = {}, None, []
    for line in strip_comments(body).splitlines():
        match = MD_HEADING.match(line) or HTML_HEADING.search(line)
        if match:
            if current is not None:
                found[current] = "\n".join(lines)
            current, lines = re.sub(r"<[^>]+>", "", match.group(1)).strip().lower(), []
        elif current is not None:
            lines.append(line)
    if current is not None:
        found[current] = "\n".join(lines)
    return found


def table_rows(text):
    """Cell lists of every markdown table row, separator rows skipped."""
    rows = []
    for line in text.splitlines():
        line = line.strip()
        if not line.startswith("|"):
            continue
        cells = [c.strip() for c in line.strip("|").split("|")]
        if all(re.fullmatch(r":?-{3,}:?", c) for c in cells if c):
            continue
        rows.append(cells)
    return rows


def mentions(cell_text, word):
    plain = cell_text.replace("`", "")
    return re.search(rf"(?<![\w.]){re.escape(word)}(?!\w)", plain) is not None


# ------------------------------------------------------------- 1. WORSE rows

def unexplained_worse(worse_rows, body):
    """Problems for WORSE rows the body's `## Quality deltas` table does not
    name with a non-empty last cell. A row names one when some cell mentions
    the function and some cell mentions the file (path or basename)."""
    if not worse_rows:
        return []
    section = sections(body).get("quality deltas")
    if section is None:
        return [f"{len(worse_rows)} WORSE row(s) in the quality delta and no "
                f"`## Quality deltas` section in the PR body (CONVENTIONS §3)"]
    rows = table_rows(section)
    problems = []
    for worse in worse_rows:
        name, path = worse["function"], worse["file"]
        explained = any(
            any(mentions(c, name) for c in row)
            and any(path in c or mentions(c, os.path.basename(path)) for c in row)
            and row[-1] not in PLACEHOLDER and row[-1].upper() != "WORSE"
            for row in rows)
        if not explained:
            problems.append(
                f"WORSE `{name}` ({path}, NLOC {worse['nloc'][0]}→{worse['nloc'][1]}, "
                f"CCN {worse['ccn'][0]}→{worse['ccn'][1]}) has no reason in the "
                f"`## Quality deltas` table: add a row naming the function and file, "
                f"with the reason in the last column")
    return problems


# ---------------------------------------------------------- 2. security tests

def security_changes(base_tests, head_tests):
    """Compare every @Test at base and head (swift_source.SwiftTest lists).
    Returns dict(changed, removed, untagged, added), each a list of tests,
    keyed on (path, function name, display name)."""
    base = {t.key: t for t in base_tests}
    head = {t.key: t for t in head_tests}
    changed, removed, untagged, added = [], [], [], []
    for key, old in base.items():
        if not old.security:
            continue
        new = head.get(key)
        if new is None:
            removed.append(old)
        elif not new.security:
            untagged.append(old)
        elif new.text != old.text:
            changed.append(old)
    for key, new in head.items():
        if new.security and (key not in base or not base[key].security):
            added.append(new)
    return dict(changed=changed, removed=removed, untagged=untagged, added=added)


def security_adjacent_files(touched, base_files, head_files, security_paths):
    """Touched files that hold a security test (at base or head), or that are
    fixtures such a file loads by name. `*_files` map path → text for Tests/."""
    holders = set(security_paths)
    loaded = set()
    for path in holders:
        for text in (base_files.get(path), head_files.get(path)):
            if text:
                loaded.update(re.findall(r'"([\w./-]+\.(?:json|log|txt|jsonl))"', text))
    adjacent = []
    for path in sorted(touched):
        if path in holders:
            adjacent.append(path)
        elif "/Fixtures/" in path and any(path.endswith(name) for name in loaded):
            adjacent.append(path)
    return adjacent


def unexplained_security(changes, adjacent, body):
    affected = changes["changed"] + changes["removed"] + changes["untagged"]
    if not affected and not adjacent:
        return []
    section = sections(body).get("security tests")
    if section is None or not section.strip():
        what = ", ".join(sorted({t.path for t in affected} | set(adjacent)))
        return [f"the diff changes security tests or files that hold them ({what}) and the "
                f"PR body has no `## Security tests` section saying what changed and why "
                f"(CONVENTIONS §6)"]
    problems = []
    for kind in ("changed", "removed", "untagged"):
        for test in changes[kind]:
            if not (mentions(section, test.name)
                    or (test.display and test.display in section)):
                problems.append(
                    f"security test `{test.name}` ({test.path}:{test.line}) was {kind} and "
                    f"`## Security tests` does not name it with the reason")
    return problems


# ---------------------------------------------------- 3. security checklist

PATHS_BLOCK = re.compile(r"^```paths[ \t]*\n(.*?)^```", re.S | re.M)


def checklist_paths(checklist_doc):
    match = PATHS_BLOCK.search(checklist_doc or "")
    if not match:
        return None
    return [line.strip() for line in match.group(1).splitlines()
            if line.strip() and not line.strip().startswith("#")]


def on_approval_path(touched, paths):
    hits = []
    for path in sorted(touched):
        if any(path == p or (p.endswith("/") and path.startswith(p)) for p in paths):
            hits.append(path)
    return hits


def unanswered_checklist(body, reasons):
    """`reasons`: why the checklist applies (paths hit, security tests
    touched). Every one of the 13 rows needs an answer and evidence."""
    if not reasons:
        return []
    section = sections(body).get("security checklist")
    why = "; ".join(reasons)
    if section is None:
        return [f"the security checklist applies ({why}) and the PR body has no answered "
                f"`Security checklist` table (CONVENTIONS §7, docs/SECURITY-REVIEW-CHECKLIST.md)"]
    answered = set()
    for row in table_rows(section):
        if len(row) >= 3 and row[0].isdigit():
            if row[1] not in PLACEHOLDER and row[2] not in PLACEHOLDER:
                answered.add(int(row[0]))
    missing = [n for n in range(1, 14) if n not in answered]
    if missing:
        return [f"the security checklist applies ({why}) and question(s) "
                f"{', '.join(map(str, missing))} have no answer with evidence"]
    return []
