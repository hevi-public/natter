#!/bin/bash
# Invariant-card cross-reference check (docs/invariants/README.md's own
# "Mechanical check" section; plan §3 PR 8.4; verification design §4.2).
#
# Three rules, all mechanical:
#   1. Every `INV-<id>:` pointer comment in Sources/ has a card
#      (docs/invariants/INV-<id>-*.md or INV-<id>.md).
#   2. Every card's `enforced_in` names a file that exists and a symbol
#      declared in it. Two forms (2026-09-28, natter#210):
#        - `Module/File.swift#symbol` — resolved under Sources/, symbol is a
#          func/var/let/case declared in the file.
#        - `scripts/<path>#name` — resolved under the repo root, for a
#          property a repo script enforces rather than a Swift symbol
#          (ADR 0018's architecture-gate rule is the first case). `name` must
#          be a `def name` (.py) or `name()` (.sh) actually declared in the
#          file, so a rename or a deleted function fails the same way a
#          missing Swift symbol does — never a free-floating comment marker,
#          which could go stale with nothing to catch it.
#   3. Every card's `verified_by` names a test that exists — unless
#      `status: asserted`, whose `verified_by` must instead read `none — ...`
#      (the gap stated rather than implied). Two forms:
#        - `TestTarget/Suite/test` — exists under Tests/.
#        - `scripts/<path>#name` — a `def name` test function/method actually
#          declared in that script (e.g. a script-enforced property's
#          self-test in scripts/test-quality-checks.py).
#
# Python stdlib only, same reason as scripts/check-architecture.py: no
# dependency beyond the toolchain already required to build.
#
# Usage: scripts/check-invariant-refs.sh
# Exit:  0 = every card and every reference cross-checks; 1 = otherwise.

set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

python3 - "$ROOT" <<'PY'
import glob
import os
import re
import sys

ROOT = sys.argv[1]
INVARIANTS_DIR = os.path.join(ROOT, "docs", "invariants")
SOURCES_DIR = os.path.join(ROOT, "Sources")
TESTS_DIR = os.path.join(ROOT, "Tests")

problems = []


def read(path):
    with open(path, encoding="utf-8") as handle:
        return handle.read()


def all_swift_files(base):
    for dirpath, _dirs, files in os.walk(base):
        for name in files:
            if name.endswith(".swift"):
                yield os.path.join(dirpath, name)


# ---------------------------------------------------------------- 1. cards exist
# `// INV-<id>: ...` — the colon anchors the id so a later filename mention
# on the same line (`see docs/invariants/INV-H4-apply-order.md`) is not
# itself read as a second, longer id.
POINTER = re.compile(r"INV-([A-Za-z0-9][A-Za-z0-9-]*):")
referenced_ids = {}   # id -> first (file, line) it was found at
for path in all_swift_files(SOURCES_DIR):
    text = read(path)
    for lineno, line in enumerate(text.splitlines(), start=1):
        m = POINTER.search(line)
        if m:
            referenced_ids.setdefault(m.group(1), (os.path.relpath(path, ROOT), lineno))

card_paths = sorted(glob.glob(os.path.join(INVARIANTS_DIR, "INV-*.md")))


def card_id_for(path):
    name = os.path.basename(path)[:-3]           # strip .md
    assert name.startswith("INV-")
    return name[len("INV-"):]


# A reference "H4" is satisfied by a card file whose id IS "H4" or STARTS
# WITH "H4-" (docs/invariants/README.md's `INV-<ID>-<slug>.md`, where a long
# id like `S46-anchor-unconditional` carries its own slug and has no
# further suffix).
card_ids = [card_id_for(p) for p in card_paths]
for ref_id, (rel_path, lineno) in sorted(referenced_ids.items()):
    if not any(cid == ref_id or cid.startswith(ref_id + "-") for cid in card_ids):
        problems.append(
            f"{rel_path}:{lineno}: references INV-{ref_id}, but no "
            f"docs/invariants/INV-{ref_id}[-*].md card exists")

# ------------------------------------------------------- 2/3. card cross-checks
FRONTMATTER = re.compile(r"^---\n(.*?)\n---\n", re.DOTALL)


def parse_frontmatter(text):
    m = FRONTMATTER.match(text)
    if not m:
        return {}
    fields = {}
    for line in m.group(1).splitlines():
        if ":" not in line:
            continue
        key, _, value = line.partition(":")
        fields[key.strip()] = value.strip()
    return fields


def symbol_base_name(symbol):
    # "apply(_:via:)" -> "apply"; "ApprovalResponse.allow" -> "allow";
    # "start(synthesizer:...)" -> "start"; "turns" -> "turns".
    name = symbol.split(".")[-1]
    name = name.split("(")[0]
    return name


def file_declares(path, name):
    text = read(path)
    return re.search(r"\b(?:func|var|let|case)\s+" + re.escape(name) + r"\b", text) is not None


def script_declares(path, name):
    # The script form (2026-09-28, natter#210): `name` must be an actual
    # declaration the script's own interpreter would need to keep working,
    # not a comment marker — a Python `def name` or a shell `name() {`. This
    # is deliberately narrower than file_declares(): a script has no
    # `var`/`let`/`case` vocabulary, and "declares" here means "defines".
    text = read(path)
    if path.endswith(".py"):
        return re.search(r"\bdef\s+" + re.escape(name) + r"\s*\(", text) is not None
    if path.endswith(".sh"):
        return re.search(r"^\s*" + re.escape(name) + r"\s*\(\)", text, re.MULTILINE) is not None
    # Any other script type: fall back to the same def/func vocabulary a
    # reasonable script might use, rather than refusing the form outright.
    return re.search(r"\b(?:def|function)\s+" + re.escape(name) + r"\b", text) is not None


def find_test_file(target):
    d = os.path.join(TESTS_DIR, target)
    if not os.path.isdir(d):
        return None
    return d


for path in card_paths:
    rel = os.path.relpath(path, ROOT)
    fields = parse_frontmatter(read(path))
    card_id = fields.get("id", card_id_for(path))
    status = fields.get("status", "")
    enforced_in = fields.get("enforced_in", "")
    verified_by = fields.get("verified_by", "")

    if not enforced_in:
        problems.append(f"{rel}: missing enforced_in")
    elif "#" not in enforced_in:
        problems.append(
            f"{rel}: enforced_in '{enforced_in}' is not Module/File.swift#symbol "
            f"or scripts/<path>#name")
    elif enforced_in.startswith("scripts/"):
        # The script form (2026-09-28, natter#210): resolved under the repo
        # root, not Sources/ — for a property a repo script enforces.
        file_part, symbol = enforced_in.split("#", 1)
        src_path = os.path.join(ROOT, file_part)
        if not os.path.isfile(src_path):
            problems.append(f"{rel}: enforced_in file not found: {file_part}")
        else:
            name = symbol_base_name(symbol)
            if not script_declares(src_path, name):
                problems.append(
                    f"{rel}: enforced_in name '{symbol}' (looked for '{name}') "
                    f"not declared in {file_part}")
    else:
        file_part, symbol = enforced_in.split("#", 1)
        src_path = os.path.join(SOURCES_DIR, file_part)
        if not os.path.isfile(src_path):
            problems.append(f"{rel}: enforced_in file not found: Sources/{file_part}")
        else:
            name = symbol_base_name(symbol)
            if not file_declares(src_path, name):
                problems.append(
                    f"{rel}: enforced_in symbol '{symbol}' (looked for '{name}') "
                    f"not found in Sources/{file_part}")

    if status == "enforced" and verified_by.startswith("none"):
        problems.append(f"{rel}: status: enforced but verified_by: none — needs a real test")
    if not verified_by:
        problems.append(f"{rel}: missing verified_by")
    elif verified_by.startswith("none"):
        pass
    elif verified_by.startswith("scripts/") and "#" in verified_by:
        # The script form (2026-09-28, natter#210): a card enforced by a
        # repo script is honestly verified by that script's own self-test,
        # e.g. scripts/test-quality-checks.py#someTestMethod — resolved
        # under the repo root, checked with the same "def name" vocabulary
        # as enforced_in's script form.
        file_part, symbol = verified_by.split("#", 1)
        src_path = os.path.join(ROOT, file_part)
        if not os.path.isfile(src_path):
            problems.append(f"{rel}: verified_by file not found: {file_part}")
        else:
            name = symbol_base_name(symbol)
            if not script_declares(src_path, name):
                problems.append(
                    f"{rel}: verified_by name '{symbol}' (looked for '{name}') "
                    f"not declared in {file_part}")
    else:
        parts = verified_by.split("/")
        if len(parts) < 2:
            problems.append(
                f"{rel}: verified_by '{verified_by}' is not TestTarget/Suite/test "
                f"(or a display-name sentence, or scripts/<path>#name)")
        else:
            target, test_name = parts[0], parts[-1]
            test_dir = find_test_file(target)
            if test_dir is None:
                problems.append(f"{rel}: verified_by target 'Tests/{target}' does not exist")
            else:
                found = False
                for dirpath, _dirs, files in os.walk(test_dir):
                    for name in files:
                        if not name.endswith(".swift"):
                            continue
                        text = read(os.path.join(dirpath, name))
                        if re.search(r"\bfunc\s+" + re.escape(test_name) + r"\b", text):
                            found = True
                            break
                    if found:
                        break
                if not found:
                    problems.append(
                        f"{rel}: verified_by test '{test_name}' not found under Tests/{target}")

if problems:
    for problem in problems:
        print(f"INVARIANT: {problem}")
    print(f"check-invariant-refs: {len(problems)} problem(s)")
    sys.exit(1)

print(f"invariant refs OK: {len(referenced_ids)} INV-* references, {len(card_paths)} cards, all cross-checked")
sys.exit(0)
PY
