"""The quality-delta report (ADR 0007, verification design §3.3): what a
change did to the code it touched, measured, base → head. A report, never a
verdict — it always exits 0. `scripts/check-pr-body.py` is what turns one
fact in it (a WORSE row with no stated reason) into a failure.

    python3 scripts/lib/quality_delta.py [--json] [base] [head]
    (scripts/quality-delta.sh is the entry point; base defaults to
    origin/main, head to HEAD, and base is replaced by its merge base
    with head so only this branch's own changes are measured)

Measures per function with lizard (`pip install lizard`; CI pins 1.24.0).
lizard cannot see Swift computed properties, including SwiftUI `var body`
(natter#162), so the report also says, per touched Swift file, how many lines
no measured function covers. Decided 2026-09-22 to report that rather than
work around it.

Files measured: Swift under Sources/ and Python under scripts/, except the
scripts' own tests (scripts/test-*.py). Tests are left out on purpose — a
test growing longer is how coverage grows, and a WORSE row there would ask
for a reason nobody needs; security tests have a check of their own. A file
the change adds or deletes is one summary line, not a row per function.
"""

import json
import os
import re
import subprocess
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import swift_source  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))


# ---------------------------------------------------------------------- git

def git(*args):
    return subprocess.run(
        ["git", *args], cwd=ROOT, check=True, capture_output=True, text=True).stdout


def merge_base(base, head):
    return git("merge-base", base, head).strip()


def changed_files(base, head):
    """[(status, old_path, new_path)] between two commits, renames paired."""
    rows = []
    for line in git("diff", "--name-status", "-M", base, head).splitlines():
        parts = line.split("\t")
        status = parts[0][0]
        if status == "R":
            rows.append(("R", parts[1], parts[2]))
        elif status == "A":
            rows.append(("A", None, parts[1]))
        elif status == "D":
            rows.append(("D", parts[1], None))
        else:
            rows.append((status, parts[1], parts[1]))
    return rows


def read(ref, path):
    """A file's text at `ref`, or None if it does not exist there."""
    if path is None:
        return None
    result = subprocess.run(
        ["git", "show", f"{ref}:{path}"], cwd=ROOT, capture_output=True, text=True)
    return result.stdout if result.returncode == 0 else None


def read_tree(ref, prefix, suffix):
    """{path: text} for every file under `prefix` ending in `suffix` at `ref`."""
    paths = [p for p in git("ls-tree", "-r", "--name-only", ref, "--", prefix).splitlines()
             if p.endswith(suffix)]
    if not paths:
        return {}
    batch = subprocess.run(
        ["git", "cat-file", "--batch"], cwd=ROOT, check=True, capture_output=True,
        input="".join(f"{ref}:{p}\n" for p in paths).encode())
    out, files, pos = batch.stdout, {}, 0
    for path in paths:
        header_end = out.index(b"\n", pos)
        size = int(out[pos:header_end].split()[2])
        body = out[header_end + 1:header_end + 1 + size]
        files[path] = body.decode("utf-8", errors="replace")
        pos = header_end + 1 + size + 1
    return files


def diff_size(base, head):
    added = removed = 0
    for line in git("diff", "--numstat", base, head).splitlines():
        a, r, _ = line.split("\t", 2)
        if a != "-":
            added += int(a)
            removed += int(r)
    return added, removed


# ---------------------------------------------------------------- measuring

MEASURED = (("Sources/", ".swift"), ("scripts/", ".py"))


def is_measured(path):
    if path is None or os.path.basename(path).startswith("test-"):
        return False
    return any(path.startswith(prefix) and path.endswith(suffix) for prefix, suffix in MEASURED)


def functions(path, text):
    """{key: (name, line, nloc, ccn)} for one file's text; key disambiguates
    overloads by signature and then by order of appearance."""
    import lizard  # imported here so the pure helpers work without it
    if text is None:
        return {}, 0, 0
    result = lizard.analyze_file.analyze_source_code(path, text)
    seen, out = {}, {}
    for fn in result.function_list:
        base_key = fn.long_name
        seen[base_key] = seen.get(base_key, 0) + 1
        key = base_key if seen[base_key] == 1 else f"{base_key}#{seen[base_key]}"
        out[key] = (fn.name, fn.start_line, fn.nloc, fn.cyclomatic_complexity)
    inside = sum(fn.nloc for fn in result.function_list)
    return out, result.nloc, inside


def verdict(before, after):
    """better / WORSE / None (unchanged) from two (nloc, ccn) pairs. WORSE if
    either grew, even while the other shrank: the rule is "never worse
    without saying so", and a trade is a thing to say."""
    grew = after[0] > before[0] or after[1] > before[1]
    shrank = after[0] < before[0] or after[1] < before[1]
    if grew:
        return "WORSE"
    if shrank:
        return "better"
    return None


def function_rows(path, old_text, new_text):
    before, _, _ = functions(path, old_text)
    after, _, _ = functions(path, new_text)
    rows = []
    for key, (name, line, nloc, ccn) in after.items():
        if key not in before:
            rows.append(dict(function=name, file=path, line=line, nloc=[None, nloc],
                             ccn=[None, ccn], verdict="new"))
            continue
        _, _, old_nloc, old_ccn = before[key]
        v = verdict((old_nloc, old_ccn), (nloc, ccn))
        if v:
            rows.append(dict(function=name, file=path, line=line, nloc=[old_nloc, nloc],
                             ccn=[old_ccn, ccn], verdict=v))
    for key, (name, line, nloc, ccn) in before.items():
        if key not in after:
            rows.append(dict(function=name, file=path, line=None, nloc=[nloc, None],
                             ccn=[ccn, None], verdict="removed"))
    return rows


# ------------------------------------------------------------ ratchet counts

KIND_NAMES = re.compile(r"allKindNames\s*=\s*\[([^\]]*)\]")
PROSE_CALL = re.compile(r"(?<![\w.])log\(|\.log\(")
PROSE_DECL = re.compile(r"\b(?:func|case)\s+log\(")


def typed_event_kinds(sources):
    text = sources.get("Sources/NatterTrace/RecordedEvent.swift", "")
    match = KIND_NAMES.search(text)
    if not match:
        return None
    names = re.findall(r'"([^"]+)"', match.group(1))
    return len([n for n in names if n != "raw"])


def prose_log_sites(sources):
    """Places a prose line is produced: `log(…)` calls and `.log(…)` effects,
    outside comments and strings, not counting the declarations themselves.
    A proxy for the `.raw` debt (natter#163) — report-only, owner 2026-09-22."""
    total = 0
    for text in sources.values():
        masked = swift_source.mask(text)
        total += len(PROSE_CALL.findall(masked)) - len(PROSE_DECL.findall(masked))
    return total


def legacy_v5(ref):
    text = read(ref, "architecture/modules.json")
    return len(json.loads(text)["legacyV5"]) if text else None


def security_tests(tests_tree):
    found = []
    for path, text in sorted(tests_tree.items()):
        found.extend(t for t in swift_source.swift_tests(path, text) if t.security)
    return found


def ratchet(ref):
    sources = read_tree(ref, "Sources", ".swift")
    tests = read_tree(ref, "Tests", ".swift")
    return dict(
        typed_event_kinds=typed_event_kinds(sources),
        prose_log_sites=prose_log_sites(sources),
        legacy_v5=legacy_v5(ref),
        security_tests=len(security_tests(tests)),
    )


# ------------------------------------------------------------------- report

def whole_file(path, text):
    """Summary of a file added or deleted outright."""
    fns, _, _ = functions(path, text)
    largest = max(fns.values(), key=lambda f: f[3], default=None)
    return dict(file=path, functions=len(fns), lines=len(text.splitlines()),
                max_ccn=largest[3] if largest else 0, max_function=largest[0] if largest else None)


def unmeasured_lines(path, old_text, new_text):
    """Lines lizard puts in no function, before and after (natter#162)."""
    counts = []
    for text in (old_text, new_text):
        if text is None:
            counts.append(None)
            continue
        _, nloc, inside = functions(path, text)
        counts.append(nloc - inside)
    if not any(counts):
        return None
    return dict(file=path, lines=counts)


def modules_without_test_changes(touched, head):
    """Modules whose Sources/ changed while their own test target did not.
    Modules with no test target of their own are left out."""
    code = sorted({p.split("/")[1] for p in touched
                   if p.startswith("Sources/") and p.endswith(".swift")})
    targets = {p.split("/")[1] for p in
               git("ls-tree", "-r", "--name-only", head, "--", "Tests").splitlines()}
    return [m for m in code if f"{m}Tests" in targets
            and not any(p.startswith(f"Tests/{m}Tests/") for p in touched)]


def measure(base, head):
    base = merge_base(base, head)
    files = changed_files(base, head)
    report = dict(base=base, head=git("rev-parse", head).strip(), rows=[], lengths=[],
                  unmeasured=[], added_files=[], deleted_files=[])
    for _, old, new in files:
        if not (is_measured(old) or is_measured(new)):
            continue
        old_text, new_text = read(base, old), read(head, new)
        if old_text is None:
            report["added_files"].append(whole_file(new, new_text))
            continue
        if new_text is None:
            report["deleted_files"].append(whole_file(old, old_text))
            continue
        report["rows"].extend(function_rows(new, old_text, new_text))
        report["lengths"].append(dict(file=new, lines=[len(old_text.splitlines()),
                                                       len(new_text.splitlines())]))
        if new.endswith(".swift"):
            unmeasured = unmeasured_lines(new, old_text, new_text)
            if unmeasured:
                report["unmeasured"].append(unmeasured)
    touched = {p for _, o, n in files for p in (o, n) if p}
    order = {"WORSE": 0, "new": 1, "better": 2, "removed": 3}
    report["rows"].sort(key=lambda r: (order[r["verdict"]], r["file"], r["line"] or 0))
    report["diff"] = diff_size(base, head)
    report["modules_without_test_changes"] = modules_without_test_changes(touched, head)
    report["ratchet"] = dict(base=ratchet(base), head=ratchet(head))
    return report


def arrow(pair):
    a, b = pair
    if a is None:
        return f"—→{b}"
    if b is None:
        return f"{a}→—"
    return f"{a}→{b}"


def trend(a, b, lower_is_better=True):
    if a is None or b is None or a == b:
        return "same" if a == b else "n/a"
    return "better" if (b < a) == lower_is_better else "worse"


def render(report):
    out = [f"### Quality delta `{report['base'][:7]}` → `{report['head'][:7]}`", ""]
    rows = report["rows"]
    if rows:
        out += ["| function | file | NLOC before→after | CCN before→after | verdict |",
                "|---|---|---|---|---|"]
        for r in rows:
            where = f"{r['file']}:{r['line']}" if r["line"] else r["file"]
            out.append(f"| `{r['function']}` | {where} | {arrow(r['nloc'])} | "
                       f"{arrow(r['ccn'])} | {r['verdict']} |")
    else:
        out.append("No function in an existing measured file changed "
                   "(Swift under Sources/, Python under scripts/).")
    worse = [r for r in rows if r["verdict"] == "WORSE"]
    if worse:
        out += ["", f"**{len(worse)} WORSE row(s).** Each needs a reason in the PR body's "
                "`## Quality deltas` table, on a row naming the function and its file "
                "(CONVENTIONS §3; checked by `scripts/check-pr-body.py`)."]
    for label, key in (("New files", "added_files"), ("Deleted files", "deleted_files")):
        if report[key]:
            out += ["", f"{label}: " + "; ".join(
                f"{f['file']} ({f['lines']} lines, {f['functions']} functions"
                + (f", most complex `{f['max_function']}` CCN {f['max_ccn']}" if f["max_function"] else "")
                + ")" for f in report[key])]
    if report["unmeasured"]:
        out += ["", "Lines lizard does not attribute to any function — computed properties, "
                "SwiftUI `body`s, declarations (natter#162); changes there show in no row above:"]
        out += [f"- {u['file']}: {arrow(u['lines'])}" for u in report["unmeasured"]]
    if report["lengths"]:
        out += ["", "File lengths: " + ", ".join(
            f"{os.path.basename(l['file'])} {arrow(l['lines'])}" for l in report["lengths"])]
    added, removed = report["diff"]
    out += ["", f"Diff: +{added}/−{removed} lines."]
    if report["modules_without_test_changes"]:
        out.append("Modules with code changes but no change under their test target: "
                   + ", ".join(report["modules_without_test_changes"]) + ".")
    b, h = report["ratchet"]["base"], report["ratchet"]["head"]
    out += ["", "| ratchet (whole tree) | before→after | |", "|---|---|---|",
            f"| typed event kinds (natter#163) | {b['typed_event_kinds']}→{h['typed_event_kinds']} "
            f"| {trend(b['typed_event_kinds'], h['typed_event_kinds'], lower_is_better=False)} |",
            f"| prose log sites, `.raw` debt (natter#163) | {b['prose_log_sites']}→{h['prose_log_sites']} "
            f"| {trend(b['prose_log_sites'], h['prose_log_sites'])} |",
            f"| Swift 5 targets | {b['legacy_v5']}→{h['legacy_v5']} "
            f"| {trend(b['legacy_v5'], h['legacy_v5'])} |",
            f"| `.security` tests | {b['security_tests']}→{h['security_tests']} "
            f"| {trend(b['security_tests'], h['security_tests'], lower_is_better=False)} |"]
    out += ["", "_Facts, not failures (ADR 0007). Measured with lizard; Tests/ is not measured._"]
    return "\n".join(out)


def main(argv):
    as_json = "--json" in argv
    args = [a for a in argv if a != "--json"]
    base = args[0] if len(args) > 0 else "origin/main"
    head = args[1] if len(args) > 1 else "HEAD"
    report = measure(base, head)
    print(json.dumps(report, indent=2) if as_json else render(report))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
