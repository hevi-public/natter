#!/usr/bin/env python3
"""Architecture check — the dependency graph, the Swift 6 ratchet, and the
test-target rules, read off `swift package dump-package` and compared with
architecture/modules.json (plan §1.2, verification design §3.1).

Runs before `swift build` in the gate because it takes about a second and a
wrong edge should fail before a three-minute build does. Python stdlib only.

Since 2026-09-22 it also reads the `import` lines under each target's
directory (rule 7), because the declared edges alone could not see
NatterTestSupport importing NatterAudio without declaring it — an import the
native build had linked since PR 3.1 (2026-09-13) and Swift Build, which links
each test target on its own, failed to link (found 2026-09-22).

Since 2026-09-26 it also pins where a person's approval enters the system
(rule 8, natter#140): the one place a `DecisionInput` is built and the one
production call to `AgentHarness.respond(permission:)` are both in
`SessionServer.swift`, so a second path to the agent's "allow" fails here
instead of relying on a reviewer to notice it.

Since 2026-09-28 it also enforces `modules.json`'s `"forbidden"` pairs
(rule 9, ADR 0018 / natter#202): an edge listed there fails the gate even if
`"allowed"` also lists it, and even if the reach is only TRANSITIVE — two or
three hops through modules that never meant to introduce it. `NatterDisplay`
must never reach `NatterApprovals` (nor the reverse): the display tools are
auto-approved and never touch `can_use_tool` (ADR 0018 decision 5), and "the
display code cannot see the approval queue" is the property the separate MCP
channel exists to make enforceable rather than a matter of care.

Since 2026-09-28 (natter#210) rule 9's own logic lives in the pure function
`forbidden_pair_violations` below, specifically so it can be unit-tested
without a `swift package dump-package` round trip — see
`scripts/test-quality-checks.py`'s `ForbiddenPairTests`, which is also this
rule's honest `verified_by` for `docs/invariants/INV-DISPLAY-no-approval-reach.md`.
Do not inline it back into `main()`; the invariant card's `enforced_in`
points at this symbol by name.

Exit 0 with a one-line summary when every rule holds; otherwise prints one
line per violation and exits 1.
"""

import fnmatch
import json
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RULES_PATH = os.path.join(ROOT, "architecture", "modules.json")
ENV_READ = "ProcessInfo.processInfo.environment"
# Named file by file, never by directory: the rule is "NatterSupport owns the
# environment", and it only stays checkable if each reader is listed. Since
# PR 2.2 also ProcessEnvironment.swift — NatterAgent spawns `claude` and a
# subprocess inherits our environment (PATH decides which claude/node it
# finds), so the read moved into the leaf instead of into the Agent module.
ENV_READ_ALLOWED = {
    os.path.join("Sources", "NatterSupport", "TraceConfig.swift"),
    os.path.join("Sources", "NatterSupport", "ProcessEnvironment.swift"),
}
# Rule 8 (natter#140). A `DecisionInput` is built only after ADR 0010 §3's check
# (audio-lease holder, not captured while speaking, a channel a person uses), and
# the agent is answered only from an `ApprovalResponse`, which only ApprovalQueue
# can make. Both happen in this one file. `(?<!func )` skips the declarations of
# `respond(permission:)`; NatterTestSupport is not production and is skipped.
APPROVAL_GATE_FILE = os.path.join("Sources", "NatterServer", "SessionServer.swift")
APPROVAL_GATE_CALL = re.compile(r"(?<!func )\brespond\(\s*permission:|\bDecisionInput\(")
# `import X`, `@testable import X`, `internal import X`, `import struct X.Y`.
IMPORT = re.compile(
    r"^\s*(?:@\w+(?:\([^)]*\))?\s+)*"
    r"(?:(?:public|package|internal|fileprivate|private)\s+)?"
    r"import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?"
    r"(\w+)")


def dump_package():
    try:
        out = subprocess.run(
            ["swift", "package", "dump-package"],
            cwd=ROOT, check=True, capture_output=True, text=True,
        ).stdout
    except subprocess.CalledProcessError as error:
        sys.stderr.write(error.stderr)
        sys.exit("check-architecture: swift package dump-package failed")
    return json.loads(out)


def dependency_names(target):
    """Every name a target depends on, whichever dump shape carries it."""
    names = []
    for dep in target.get("dependencies", []):
        for kind in ("byName", "target", "product"):
            if kind in dep:
                names.append(dep[kind][0])
                break
    return names


def language_mode(target):
    """'5' / '6' / None, from the target's swiftSettings."""
    for setting in target.get("settings", []):
        kind = setting.get("kind", {})
        if "swiftLanguageMode" in kind:
            return str(kind["swiftLanguageMode"]["_0"])
    return None


def has_unsafe_flags(target):
    return any("unsafeFlags" in s.get("kind", {}) for s in target.get("settings", []))


def reachable(edges, start):
    """Every node reachable from `start` by following `edges`, zero or more
    hops (start itself is not included unless a cycle loops back to it)."""
    seen = set()
    stack = list(edges.get(start, []))
    while stack:
        node = stack.pop()
        if node in seen:
            continue
        seen.add(node)
        stack.extend(edges.get(node, []))
    return seen


def forbidden_pair_violations(forbidden, actual_edges, allowed_edges):
    """Rule 9 (natter#210, ADR 0018): for every `name -> [banned...]` pair in
    `forbidden`, fail if `name` reaches a banned module transitively, either
    in the actual dependency graph or in the declared "allowed" graph (a
    banned edge is a violation whether or not modules.json's own "allowed"
    section would otherwise permit reaching it through some other path).
    Pure function of the three graphs/maps already built by `main()`, so it
    can be driven directly by a test without a `swift package dump-package`
    round trip. Returns a list of problem strings, empty when nothing fires."""
    problems = []
    for name, banned in forbidden.items():
        actual_reach = reachable(actual_edges, name)
        declared_reach = reachable(allowed_edges, name)
        for target in banned:
            if target in actual_reach:
                problems.append(
                    f"{name} reaches {target} transitively in the actual dependency graph; "
                    f"architecture/modules.json's \"forbidden\" list forbids this pair")
            elif target in declared_reach:
                problems.append(
                    f"{name} reaches {target} transitively through \"allowed\" in "
                    f"architecture/modules.json; its own \"forbidden\" list forbids this pair")
    return problems


def find_cycle(edges):
    """Returns a cycle as a list of names, or None. Iterative DFS."""
    WHITE, GREY, BLACK = 0, 1, 2
    color = {name: WHITE for name in edges}
    for start in edges:
        if color[start] != WHITE:
            continue
        stack = [(start, iter(edges[start]))]
        path = [start]
        color[start] = GREY
        while stack:
            node, children = stack[-1]
            advanced = False
            for child in children:
                if child not in edges:
                    continue
                if color[child] == GREY:
                    return path[path.index(child):] + [child]
                if color[child] == WHITE:
                    color[child] = GREY
                    path.append(child)
                    stack.append((child, iter(edges[child])))
                    advanced = True
                    break
            if not advanced:
                color[node] = BLACK
                path.pop()
                stack.pop()
    return None


def target_dir(target):
    """A target's source directory: its `path:`, else SwiftPM's default."""
    if target.get("path"):
        return os.path.join(ROOT, target["path"])
    parent = "Tests" if target["type"] == "test" else "Sources"
    return os.path.join(ROOT, parent, target["name"])


def unreachable_imports(targets, edges):
    """(file:line, target, module) for each import of a package target that
    the importing target does not declare as a DIRECT dependency. Direct since
    2026-09-24 (owner decision on natter#160's question): transitive
    reachability is enough to link, but then modules.json understates what a
    target really uses, and a target breaks when a dependency two hops away
    drops an edge. Rule 1 already holds every declared edge to modules.json,
    so this makes every import a listed edge."""
    hits = []
    for target in targets:
        name = target["name"]
        allowed = set(edges.get(name, [])) | {name}
        for dirpath, dirnames, files in os.walk(target_dir(target)):
            dirnames.sort()
            for file in sorted(files):
                if not file.endswith(".swift"):
                    continue
                path = os.path.join(dirpath, file)
                with open(path, encoding="utf-8") as handle:
                    for number, line in enumerate(handle, 1):
                        match = IMPORT.match(line)
                        if match and match.group(1) in edges and match.group(1) not in allowed:
                            rel = os.path.relpath(path, ROOT)
                            hits.append((f"{rel}:{number}", name, match.group(1)))
    return hits


def env_reads_outside_support():
    """Files under Sources/Natter* that read the process environment, minus
    the one allowed reader."""
    hits = []
    sources = os.path.join(ROOT, "Sources")
    for entry in sorted(os.listdir(sources)):
        if not entry.startswith("Natter"):
            continue
        for dirpath, _, files in os.walk(os.path.join(sources, entry)):
            for name in files:
                if not name.endswith(".swift"):
                    continue
                path = os.path.join(dirpath, name)
                rel = os.path.relpath(path, ROOT)
                if rel in ENV_READ_ALLOWED:
                    continue
                with open(path, encoding="utf-8") as handle:
                    for number, line in enumerate(handle, 1):
                        if ENV_READ in line:
                            hits.append(f"{rel}:{number}")
    return hits


def approval_gate_calls_outside_server():
    """file:line for each `DecisionInput(` or `respond(permission:` call in
    production source outside SessionServer.swift. Comment text is ignored."""
    hits = []
    sources = os.path.join(ROOT, "Sources")
    for entry in sorted(os.listdir(sources)):
        if entry == "NatterTestSupport":
            continue
        for dirpath, _, files in os.walk(os.path.join(sources, entry)):
            for name in files:
                if not name.endswith(".swift"):
                    continue
                path = os.path.join(dirpath, name)
                rel = os.path.relpath(path, ROOT)
                if rel == APPROVAL_GATE_FILE:
                    continue
                with open(path, encoding="utf-8") as handle:
                    for number, line in enumerate(handle, 1):
                        code = line.split("//", 1)[0]
                        if APPROVAL_GATE_CALL.search(code):
                            hits.append(f"{rel}:{number}")
    return hits


def main():
    with open(RULES_PATH, encoding="utf-8") as handle:
        rules = json.load(handle)
    allowed = rules["allowed"]
    swift6_pattern = rules["swift6Required"]
    legacy_v5 = set(rules["legacyV5"])
    test_support = rules["testSupport"]
    unsafe_allowed = set(rules["unsafeFlagsAllowed"])
    test_extra = rules.get("testExtra", {})

    targets = dump_package()["targets"]
    by_name = {t["name"]: t for t in targets}
    problems = []

    # 1. Edges: every actual edge must be allowed. Test targets have their own
    #    rule (3); everything else must be described in modules.json.
    edges = {}
    for target in targets:
        name, deps = target["name"], dependency_names(target)
        edges[name] = deps
        if target["type"] == "test":
            continue
        if name not in allowed:
            problems.append(
                f"{name} is not described in architecture/modules.json; add it under "
                f"\"allowed\" in this PR and say why in the PR body")
            continue
        for dep in deps:
            if dep not in allowed[name]:
                problems.append(
                    f"{name} → {dep} is not in architecture/modules.json; if intended, "
                    f"change the file in this PR and say why in the PR body")
    for name in allowed:
        if name not in by_name:
            problems.append(
                f"{name} is listed under \"allowed\" but is not a target in Package.swift")

    # 2. Cycles (also guards the allowed graph itself, not just the actual one).
    cycle = find_cycle(edges)
    if cycle:
        problems.append("dependency cycle: " + " → ".join(cycle))
    cycle = find_cycle({k: list(v) for k, v in allowed.items()})
    if cycle:
        problems.append("architecture/modules.json \"allowed\" contains a cycle: " + " → ".join(cycle))

    # 3. Swift 6 ratchet. Natter* must be 6; anything v5 (or unset) must be on
    #    the shrinking legacyV5 list; a listed target that no longer exists
    #    must be removed from the list.
    for target in targets:
        name, mode = target["name"], language_mode(target)
        if fnmatch.fnmatch(name, swift6_pattern) and mode != "6":
            problems.append(
                f"{name} matches {swift6_pattern} but its swiftLanguageMode is "
                f"{mode or 'unset'}; Natter* targets must be .v6")
        elif mode != "6" and name not in legacy_v5:
            problems.append(
                f"{name} has swiftLanguageMode {mode or 'unset'} and is not on legacyV5; "
                f"new targets are Swift 6")
    for name in sorted(legacy_v5):
        if name not in by_name:
            problems.append(
                f"legacyV5 names {name}, which no longer exists; remove it from the list")
        elif language_mode(by_name[name]) == "6":
            problems.append(
                f"{name} is Swift 6 now; remove it from legacyV5 so the list keeps shrinking")

    # 4. Test support is for tests only, and <X>Tests tests X.
    for target in targets:
        name, deps = target["name"], dependency_names(target)
        if target["type"] == "test":
            if not name.endswith("Tests"):
                problems.append(f"test target {name} must be named <Module>Tests")
                continue
            subject = name[: -len("Tests")]
            permitted = {subject, test_support} | set(test_extra.get(name, []))
            for dep in deps:
                if dep not in permitted:
                    problems.append(
                        f"{name} → {dep}: a test target may depend only on {subject}, "
                        f"{test_support}, and testExtra[\"{name}\"]")
        elif name != test_support and test_support in deps:
            problems.append(
                f"{name} → {test_support}: no product target may depend on test support")

    # 5. unsafeFlags only where the Info.plist embedding needs them.
    for target in targets:
        if has_unsafe_flags(target) and target["name"] not in unsafe_allowed:
            problems.append(
                f"{target['name']} uses unsafeFlags; only {sorted(unsafe_allowed)} may")

    # 6. Environment reads are confined to NatterSupport/TraceConfig.swift.
    for hit in env_reads_outside_support():
        problems.append(
            f"{hit} reads {ENV_READ}; only Sources/NatterSupport/TraceConfig.swift "
            f"and an executable's main may")

    # 7. Every import of a package target is a declared, direct dependency.
    #    Rule 1 checks only what Package.swift declares; an import it does not
    #    declare is an edge this check would never see.
    for hit, name, module in unreachable_imports(targets, edges):
        problems.append(
            f"{hit} imports {module}, which {name} does not declare as a direct "
            f"dependency; declare {name} → {module} in Package.swift (and "
            f"architecture/modules.json) in this PR and say why in the PR body")

    # 8. A person's approval enters in one place (natter#140): a DecisionInput
    #    is built, and the agent answered, only in SessionServer.swift.
    for hit in approval_gate_calls_outside_server():
        problems.append(
            f"{hit} builds a DecisionInput or calls respond(permission:); only "
            f"{APPROVAL_GATE_FILE} may, behind ADR 0010 §3's check and from an "
            f"ApprovalResponse (natter#140)")

    # 9. Forbidden pairs (natter#202, ADR 0018): fails even on a transitive
    #    reach, and even if "allowed" also lists the edge somewhere along the
    #    path — checked against both the actual graph (built above, which
    #    already includes test targets) and the declared "allowed" graph, the
    #    same two graphs rule 2's cycle check uses. Logic lives in
    #    forbidden_pair_violations so it is unit-testable on its own.
    forbidden = rules.get("forbidden", {})
    allowed_edges = {k: list(v) for k, v in allowed.items()}
    problems.extend(forbidden_pair_violations(forbidden, edges, allowed_edges))

    if problems:
        for problem in problems:
            print(f"ARCHITECTURE: {problem}")
        print(f"check-architecture: {len(problems)} problem(s)")
        return 1

    natter = sum(1 for t in targets if fnmatch.fnmatch(t["name"], swift6_pattern))
    tests = sum(1 for t in targets if t["type"] == "test")
    edge_count = sum(len(d) for d in edges.values())
    print(
        f"architecture OK: {len(targets)} targets ({natter} Natter*, {tests} test), "
        f"{edge_count} edges all allowed, no cycles, every package import declared, "
        f"approvals enter only through SessionServer, "
        f"{len(legacy_v5)} legacy Swift 5 targets remain")
    return 0


if __name__ == "__main__":
    sys.exit(main())
