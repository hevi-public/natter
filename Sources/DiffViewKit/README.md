# DiffViewKit

> Verified against source: 2026-09-27, commit b009cdf, by Claude (ADR 0017, natter#190)

## Purpose

This is the diff under NatterApp's Changes window. `LineDiff.lines(old:new:)` turns two texts into unified-diff rows (`DiffLine`: context, removed or added, with old and new line numbers). `DiffView` renders a list of `DiffHunk`s in a monospaced font with a two-column gutter.

The matching is the standard library's `CollectionDifference`, so the package still has no external dependency, which natter#190 asked to keep a deliberate decision. What this module adds is the walk from removals and insertions into rows. Within a changed run it puts every removal before every addition, the way `diff -u` does. It also follows an editor's line rule: a trailing newline ends the last line rather than starting an empty one, and empty text has no lines.

It is a plain library rather than a `Natter*` one for `TranscriptViewKit`'s reasons. It is pure SwiftUI and never sees a wire type, because the app maps `FileEdit` onto `DiffHunk` itself. It is a separate target, rather than files inside the NatterApp executable, so that the walk can be tested.

*Added 2026-09-28 (ADR 0017's amendment):* `UnifiedDiff.parse` reads `git diff` output into `FileDiff`s. Each carries its path, a status (modified, added, deleted, renamed, untracked or binary) and hunks numbered from their `@@` headers. It also unquotes git's C-style paths. This is what the Changes window's Workspace tab renders.

## Public surface

`FileDiff` (with `Status`), `UnifiedDiff.parse(_:)`, `DiffLine` (with `Kind`), `LineDiff.lines(old:new:)`, `[DiffLine].addedCount` and `.removedCount`, `DiffHunk`, and `DiffView`. `DiffRow` (the flat row list the view renders) is internal and visible to tests through `@testable`.

## What it must never depend on

Anything. It is a leaf (`architecture/modules.json`: `"DiffViewKit": []`).

## Events it emits

None.

## Tests that cover it

`Tests/DiffViewKitTests`:

- `LineDiffRowsTests` covers the walk: line numbering, removals grouped before additions, the whole-file-write shape, and the trailing-newline and blank-line rules.
- `UnifiedDiffParseTests` covers the `@@` line numbering, the five file statuses, quoted paths and count-less ranges.
- `DiffRowIdentityTests` checks that every rendered row of every hunk has its own id. A per-hunk `ForEach` keyed by line offset once gave every hunk the same ids, and the lazy stack then showed only the first hunk. That bug was found by rendering, 2026-09-27.

## Open hazards

None carded. The view's layout (top-left anchoring, row tints spanning the widest line) was checked by rendering, not by a test.
