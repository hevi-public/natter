// The diff template's DOM-free half (ADR 0019 item 5, natter#214, 2026-10-03).
//
// Everything here is pure: no window, no document, no timers. It runs in the
// page (loaded before diff.js) and in JavaScriptCore under `swift test`
// (DiffModelTests), which is where #204's highlight rules are pinned now that
// DiffViewKit's SwiftUI DiffView is retired. Its cases are the ones
// DiffRowHighlightTests and DiffRowIdentityTests held.
//
// A file, as natter's Swift encoder writes it (NatterApp's DiffTemplateData):
//   {id, name, subtitle, directory, status, label, added, removed,
//    omitted?, hunks: [{title: string|null, lines: [[kind, old, new, text]]}]}
// where kind is " " (context), "-" (removed) or "+" (added), and old/new are
// 1-based line numbers or null.
globalThis.natterDiffModel = (() => {
  'use strict';

  const kinds = new Set([' ', '-', '+']);

  // One flat row list per file, numbered in display order: a hunk's title
  // (when it has one), an "(empty)" placeholder for a hunk with no lines,
  // then its lines. One flat list rather than a list per hunk, so every row
  // has its own index: per-hunk ids once collided and showed one hunk only.
  const rowsFor = (file) => {
    const rows = [];
    const hunks = file !== null && typeof file === 'object' && Array.isArray(file.hunks) ? file.hunks : [];
    hunks.forEach((hunk, index) => {
      const source = hunk !== null && typeof hunk === 'object' ? hunk : {};
      if (typeof source.title === 'string') { rows.push({kind: 'title', text: source.title, first: index === 0}); }
      const lines = Array.isArray(source.lines) ? source.lines : [];
      if (lines.length === 0) { rows.push({kind: 'empty'}); }
      for (const line of lines) {
        const [sign, oldNumber, newNumber, text] = Array.isArray(line) ? line : [];
        rows.push({
          kind: 'line',
          sign: kinds.has(sign) ? sign : ' ',
          old: Number.isInteger(oldNumber) ? oldNumber : null,
          new: Number.isInteger(newNumber) ? newNumber : null,
          text: typeof text === 'string' ? text : '',
        });
      }
    });
    return rows;
  };

  // The indices of the rows a NEW-file line range highlights (natter#204).
  // A context or added row is highlighted when its new-file number is in
  // the range. A removed row has no new-file number, so it takes the
  // highlight of the next row that has one, within its hunk (decided
  // 2026-09-28): a unified diff lists a change's removals right before the
  // additions that replace them, so a replaced block highlights whole, and
  // removed rows between two highlighted rows are highlighted too. Removed
  // rows at the end of a hunk, before the next title, are not.
  const highlighted = (rows, start, end) => {
    const lit = [];
    let pendingRemoved = [];
    rows.forEach((row, index) => {
      if (row.kind !== 'line') { pendingRemoved = []; return; }   // a hunk boundary
      if (row.new === null) { pendingRemoved.push(index); return; }
      if (row.new >= start && row.new <= end) { lit.push(...pendingRemoved, index); }
      pendingRemoved = [];
    });
    return lit;
  };

  // The row a highlight scrolls to: the first highlighted one in display
  // order (for a replaced block, its first removal, so the old lines sit
  // above the new). null when the range covers no row.
  const firstHighlighted = (rows, start, end) => {
    const lit = highlighted(rows, start, end);
    return lit.length > 0 ? lit[0] : null;
  };

  // A step's payload, checked: {path: string|null, lines: {start, end}|null}.
  // A range with start > end, or a number below 1, is no range.
  const parseStep = (payload) => {
    const source = payload !== null && typeof payload === 'object' ? payload : {};
    const path = typeof source.path === 'string' ? source.path : null;
    const range = source.lines !== null && typeof source.lines === 'object' ? source.lines : null;
    let lines = null;
    if (range !== null && Number.isInteger(range.start) && Number.isInteger(range.end)
        && range.start >= 1 && range.end >= range.start) {
      lines = {start: range.start, end: range.end};
    }
    return {path, lines};
  };

  // Which file is shown: the pinned one while it is in the list, else the
  // first (WorkspaceDiffView's rule since natter#202: a path the diff does
  // not have falls back to the first file rather than showing nothing). -1
  // for an empty list.
  const selectedIndex = (files, pinned) => {
    if (!Array.isArray(files) || files.length === 0) { return -1; }
    if (pinned !== null) {
      const index = files.findIndex((file) => file.id === pinned);
      if (index >= 0) { return index; }
    }
    return 0;
  };

  // The rows a virtualised list draws for a scroll position: [first, last)
  // with `overscan` rows either side. Computed from numbers only, so it
  // needs no layout pass and no requestAnimationFrame (a hidden page gets
  // none): diff.js calls it from its scroll and resize handlers.
  const visibleWindow = (scrollTop, viewportHeight, rowHeight, count, overscan) => {
    if (count <= 0 || rowHeight <= 0) { return {first: 0, last: 0}; }
    const top = Math.max(0, scrollTop);
    const height = Math.max(0, viewportHeight);
    const first = Math.min(count, Math.max(0, Math.floor(top / rowHeight) - overscan));
    const last = Math.min(count, Math.ceil((top + height) / rowHeight) + overscan);
    return {first, last: Math.max(first, last)};
  };

  // Where the body scrolls so row `index` sits a quarter of the way down,
  // the lines above it visible as context (DiffView's anchor, y 0.25).
  const scrollTopFor = (index, rowHeight, viewportHeight) =>
    Math.max(0, index * rowHeight - Math.floor(Math.max(0, viewportHeight) * 0.25));

  // The widest row, in character cells (a tab counts as four, the CSS
  // tab-size), so the virtualised body is as wide as its widest row even
  // while that row is not drawn.
  const widestLine = (rows) => {
    let widest = 0;
    for (const row of rows) {
      const text = row.kind === 'line' || row.kind === 'title' ? row.text : '';
      let cells = text.length;
      for (const character of text) { if (character === '\t') { cells += 3; } }
      if (cells > widest) { widest = cells; }
    }
    return widest;
  };

  return {rowsFor, highlighted, firstHighlighted, parseStep, selectedIndex, visibleWindow, scrollTopFor, widestLine};
})();
