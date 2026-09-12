#!/usr/bin/env python3
"""Architecture check — the dependency graph, the Swift 6 ratchet, and the
test-target rules, read off `swift package dump-package` and compared with
architecture/modules.json (plan §1.2, verification design §3.1).

Runs before `swift build` in the gate because it takes about a second and a
wrong edge should fail before a three-minute build does. Python stdlib only.

Exit 0 with a one-line summary when every rule holds; otherwise prints one
line per violation and exits 1.
"""

import fnmatch
import json
import os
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
        f"{edge_count} edges all allowed, no cycles, {len(legacy_v5)} legacy Swift 5 targets remain")
    return 0


if __name__ == "__main__":
    sys.exit(main())
