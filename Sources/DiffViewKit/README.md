# DiffViewKit

> Verified against source: 2026-09-27, commit b009cdf, by Claude (ADR 0017, natter#190); natter#204 notes added 2026-09-28 over cf07dcc by Claude (`present`, ADR 0018 decisions 6–7); natter#214 retirement notes added and restamped 2026-10-03 over 3a7f0e3 by Claude (the SwiftUI view retired for the canvas `diff` template)

## Purpose

This is the diff under NatterApp's Changes window. `LineDiff.lines(old:new:)` turns two texts into unified-diff rows (`DiffLine`: context, removed or added, with old and new line numbers). `DiffView` renders a list of `DiffHunk`s in a monospaced font with a two-column gutter.

The matching is the standard library's `CollectionDifference`, so the package still has no external dependency, which natter#190 asked to keep a deliberate decision. What this module adds is the walk from removals and insertions into rows. Within a changed run it puts every removal before every addition, the way `diff -u` does. It also follows an editor's line rule: a trailing newline ends the last line rather than starting an empty one, and empty text has no lines.

It is a plain library rather than a `Natter*` one for `TranscriptViewKit`'s reasons. It is pure SwiftUI and never sees a wire type, because the app maps `FileEdit` onto `DiffHunk` itself. It is a separate target, rather than files inside the NatterApp executable, so that the walk can be tested.

*Added 2026-09-28 (ADR 0017's amendment):* `UnifiedDiff.parse` reads `git diff` output into `FileDiff`s. Each carries its path, a status (modified, added, deleted, renamed, untracked or binary) and hunks numbered from their `@@` headers. It also unquotes git's C-style paths. This is what the Changes window's Workspace tab renders.

*Added 2026-09-28 (natter#204):* `DiffView(hunks:highlight:)` takes an
optional range of NEW-file line numbers — a `present` step's lines. The rows
it covers get an extra tint and a leading bar, and the first of them is
scrolled into view on appear and whenever the range changes (`.task(id:)`,
anchored at the leading edge so a wide file is not scrolled sideways). A
removed row has no new-file number, so it takes the highlight of the next
numbered row in its hunk: a unified diff lists a change's removals right
before the additions that replace them, so a replaced block highlights
whole, and removed rows between two highlighted rows are highlighted. A
range that covers no row lights nothing and scrolls nowhere — not an error.
Both rules are pure: `DiffRow.highlighted(_:newLines:)` and
`DiffRow.firstHighlighted(_:newLines:)`.

*Retired 2026-10-03 (natter#214, ADR 0019 item 5):* `DiffView`, its row
view and `DiffRow` are deleted. The Display window renders diffs with the
canvas `diff` template (`NatterCanvas`'s `templates/diff/`), and #204's two
rules above now live in that template's `diff-model.js`, unchanged in
meaning. What stays here is Foundation only: `LineDiff`, `UnifiedDiff`,
`FileDiff`, `DiffLine` and `DiffHunk` (moved to `DiffHunk.swift`). The
parsing stays in Swift, as the issue asked. The module keeps its name, so no
edge moved; it is a diff library now, not a view kit, and "pure SwiftUI"
above no longer holds. NatterApp's `DiffTemplateData` lays these values
out for the template.

## Public surface

`FileDiff` (with `Status`), `UnifiedDiff.parse(_:)`, `DiffLine` (with `Kind`), `LineDiff.lines(old:new:)`, `[DiffLine].addedCount` and `.removedCount`, `DiffHunk`, and `DiffView`. `DiffRow` (the flat row list the view renders) is internal and visible to tests through `@testable`.

*Since 2026-10-03 (natter#214):* `DiffView` and `DiffRow` are gone; the rest is unchanged.

## What it must never depend on

Anything. It is a leaf (`architecture/modules.json`: `"DiffViewKit": []`).

## Events it emits

None.

## Tests that cover it

`Tests/DiffViewKitTests`:

- `LineDiffRowsTests` covers the walk: line numbering, removals grouped before additions, the whole-file-write shape, and the trailing-newline and blank-line rules.
- `UnifiedDiffParseTests` covers the `@@` line numbering, the five file statuses, quoted paths and count-less ranges.
- `DiffRowIdentityTests` checks that every rendered row of every hunk has its own id. A per-hunk `ForEach` keyed by line offset once gave every hunk the same ids, and the lazy stack then showed only the first hunk. That bug was found by rendering, 2026-09-27.

- *Added 2026-09-28 (natter#204):* `DiffRowHighlightTests` covers the
  highlight rules (by new number, a replaced block whole, removals between
  highlighted rows, nothing outside the hunks, no reach across a hunk
  boundary) and the scroll target.

*Changed 2026-10-03 (natter#214):* `DiffRowIdentityTests` and
`DiffRowHighlightTests` were deleted with `DiffRow`. Neither was `.security`.
Every case they held runs against the template's `diff-model.js` under
JavaScriptCore in NatterCanvasTests' `DiffRowsTests` and
`DiffHighlightTests`, case for case. `LineDiffRowsTests` and
`UnifiedDiffParseTests` are unchanged.

## Open hazards

None carded. The view's layout (top-left anchoring, row tints spanning the widest line) was checked by rendering, not by a test.

*Checked 2026-09-28 (natter#204), by a scratch AppKit harness rather than a
test:* `DiffView`'s source copied into a throwaway SwiftPM executable,
hosted in a real `NSWindow` (500×300) over a 300-line diff, reading the
`NSScrollView`'s visible rect. Control arm, no highlight: visible y 0–300.
Highlight on line 200 (about row 202): visible 3158–3458, the row in view,
x 0. Changed to line 30: visible 426–726, in view. Changed to a range no row
has: no scroll. The anchor is approximate (the lazy stack's estimated height
moved from 5058 to 4870 as rows were measured), so the row lands in view,
not exactly a quarter down. The tint itself was not looked at.

*Moot since 2026-10-03 (natter#214):* the layout notes above were about the
SwiftUI view, which is gone. The template's rendering was checked the same
day by a snapshot from a scratch test, not by the app.
