"""Just enough Swift reading for the quality checks: where the strings and
comments are, where a brace block ends, and which swift-testing tests carry
the `.security` tag.

Not a parser. It exists because the two questions the checks ask of test
files — "which tests are security tests?" and "did this one's text change?" —
need the extent of each test function and of each `@Suite` type, and a
`.security` inside a string or a comment must not count. lizard finds
functions but not types, and knows nothing about attributes.

Python stdlib only.
"""

import re
from dataclasses import dataclass


def mask(src):
    """`src` with the contents of every comment and string literal replaced by
    spaces (newlines kept), so offsets and line numbers still line up. String
    interpolations are masked with their string; a brace inside one never
    counts."""
    out = list(src)
    n = len(src)

    def blank(start, end):
        for k in range(start, min(end, n)):
            if out[k] != "\n":
                out[k] = " "

    def skip_string(i):
        # i is at the opening `#*"`. Returns the index just past the literal.
        hashes = 0
        while src.startswith("#", i + hashes):
            hashes += 1
        j = i + hashes
        multiline = src.startswith('"""', j)
        j += 3 if multiline else 1
        closer = ('"""' if multiline else '"') + "#" * hashes
        escape = "\\" + "#" * hashes
        while j < n:
            if src.startswith(escape, j):
                k = j + len(escape)
                if src.startswith("(", k):
                    j = skip_code(k + 1, ")")
                else:
                    j = k + 1
                continue
            if src.startswith(closer, j):
                return j + len(closer)
            if not multiline and src[j] == "\n":
                return j  # unterminated: stop at the line end
            j += 1
        return n

    def skip_code(i, closer):
        # Code until the `closer` that balances; returns the index past it.
        depth = 0
        opener = {")": "(", "}": "{"}.get(closer)
        while i < n:
            c = src[i]
            if src.startswith("//", i):
                end = src.find("\n", i)
                end = n if end < 0 else end
                blank(i, end)
                i = end
            elif src.startswith("/*", i):
                end = skip_block_comment(i)
                blank(i, end)
                i = end
            elif c == '"' or (c == "#" and re.match(r'#+"', src[i:i + 8])):
                end = skip_string(i)
                blank(i, end)
                i = end
            elif c == opener:
                depth += 1
                i += 1
            elif c == closer:
                if depth == 0:
                    return i + 1
                depth -= 1
                i += 1
            else:
                i += 1
        return n

    def skip_block_comment(i):
        depth, j = 0, i
        while j < n:
            if src.startswith("/*", j):
                depth += 1
                j += 2
            elif src.startswith("*/", j):
                depth -= 1
                j += 2
                if depth == 0:
                    return j
            else:
                j += 1
        return n

    skip_code(0, None)
    return "".join(out)


def matching(masked, open_index):
    """Index of the bracket that closes the one at `open_index`, in masked text."""
    pairs = {"(": ")", "{": "}", "[": "]"}
    opener = masked[open_index]
    closer = pairs[opener]
    depth = 0
    for k in range(open_index, len(masked)):
        if masked[k] == opener:
            depth += 1
        elif masked[k] == closer:
            depth -= 1
            if depth == 0:
                return k
    return len(masked) - 1


def line_of(src, index):
    return src.count("\n", 0, index) + 1


def attribute_args(masked, at):
    """(start, end) of the parenthesised argument list right after an
    attribute name ending at `at`, or None when there is none."""
    k = at
    while k < len(masked) and masked[k] in " \t":
        k += 1
    if k < len(masked) and masked[k] == "(":
        return k, matching(masked, k)
    return None


SECURITY = re.compile(r"\.security\b")
TYPE_DECL = re.compile(r"\b(?:struct|class|enum|actor|extension)\s+(\w+)")
FUNC_DECL = re.compile(r"\bfunc\s+(\w+)")
DISPLAY_NAME = re.compile(r'"((?:[^"\\]|\\.)*)"')


@dataclass(frozen=True)
class SwiftTest:
    """One `@Test` function: where it is, whether it is a security test, and
    its full text from `@Test` to its closing brace (arguments included, so a
    shrunk inline corpus is a changed test)."""
    path: str
    name: str          # the Swift function name
    display: str       # the display-name string, or "" when there is none
    line: int
    security: bool
    text: str

    @property
    def key(self):
        return (self.path, self.name, self.display)

    @property
    def label(self):
        return f'{self.name} ("{self.display}")' if self.display else self.name


def security_suite_ranges(src, masked):
    """(start, end) offsets of every type body whose `@Suite(...)` carries
    `.security`."""
    ranges = []
    for match in re.finditer(r"@Suite\b", masked):
        args = attribute_args(masked, match.end())
        if not args or not SECURITY.search(masked[args[0]:args[1] + 1]):
            continue
        decl = TYPE_DECL.search(masked, args[1])
        if not decl:
            continue
        brace = masked.find("{", decl.end())
        if brace >= 0:
            ranges.append((brace, matching(masked, brace)))
    return ranges


def swift_tests(path, src):
    """Every `@Test` function in one file."""
    masked = mask(src)
    suites = security_suite_ranges(src, masked)
    tests = []
    for match in re.finditer(r"@Test\b", masked):
        args = attribute_args(masked, match.end())
        after = args[1] + 1 if args else match.end()
        func = FUNC_DECL.search(masked, after)
        if not func:
            continue
        paren = masked.find("(", func.end())
        brace = masked.find("{", matching(masked, paren) if paren >= 0 else func.end())
        if brace < 0:
            continue
        end = matching(masked, brace)
        tagged = bool(args and SECURITY.search(masked[args[0]:args[1] + 1]))
        in_suite = any(start < match.start() < stop for start, stop in suites)
        display = ""
        if args:
            name_match = DISPLAY_NAME.search(src, args[0], args[1] + 1)
            # Only a leading string literal is a display name.
            if name_match and not masked[args[0] + 1:name_match.start()].strip():
                display = name_match.group(1)
        tests.append(SwiftTest(
            path=path, name=func.group(1), display=display,
            line=line_of(src, match.start()), security=tagged or in_suite,
            text="\n".join(l.rstrip() for l in src[match.start():end + 1].splitlines())))
    return tests
