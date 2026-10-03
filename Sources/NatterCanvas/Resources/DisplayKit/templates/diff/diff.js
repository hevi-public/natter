// The diff template (ADR 0019 item 5, natter#214, 2026-10-03): the Display
// window's Workspace and Agent edits tabs, replacing DiffViewKit's SwiftUI
// DiffView.
//
// It follows the page contract every template follows (CanvasTemplate.swift):
// window.natterCanvas.render(data) and .step(payload), status reported as a
// "natter-canvas-status" CustomEvent whose detail is a JSON string.
//
// render(data): data is {"json": string}, the string being natter's encoded
// {files: [...], follow?: bool} (the file shape is in diff-model.js). It
// travels as one string that JSON.parse reads, because a few-MB diff
// crosses callAsyncJavaScript an order of magnitude faster that way than as
// a nested object (measured 2026-10-03, NatterCanvas README). JSON.parse
// reads data; nothing here evaluates it.
//
// step(payload): {path: string|null, lines: {start, end}|null}, a `present`
// step or a `show_diff`. It selects `path` (null follows the first file), and
// highlights `lines` of that file's NEW side and scrolls to them. A step that
// arrives before its file has been rendered is kept and applied when it is.
//
// Every string from the data reaches the page through textContent: file
// paths and line contents are whatever the agent wrote into the workspace.
// Nothing here uses requestAnimationFrame (a hidden page gets none): the
// virtualised body redraws from its scroll and resize handlers.
(() => {
  'use strict';

  const model = globalThis.natterDiffModel;
  // The fixed row height, matching diff.css's .row. Every row is one line
  // tall (white-space: pre, no wrapping), which is what lets the list be
  // virtualised by arithmetic alone.
  const rowHeight = 18;
  const overscan = 40;
  const statuses = new Set(['modified', 'added', 'deleted', 'renamed', 'untracked', 'binary', 'edit', 'write']);

  const report = (type, message) => {
    const detail = message === undefined ? {type} : {type, message};
    document.dispatchEvent(new CustomEvent('natter-canvas-status', {detail: JSON.stringify(detail)}));
  };

  const element = (tag, className, text) => {
    const node = document.createElement(tag);
    if (className) { node.className = className; }
    if (text !== undefined) { node.textContent = text; }
    return node;
  };

  const text = (value) => (typeof value === 'string' ? value : '');

  // A path that loses its head, not its file name, when it is too long:
  // the container runs right to left so the ellipsis lands at the start,
  // and the text sits in a <bdi> so bidi never moves its characters (a
  // leading "." or a trailing "/" would otherwise jump to the other end).
  const truncatedAtHead = (tag, className, value) => {
    const node = element(tag, className);
    node.appendChild(element('bdi', '', value));
    return node;
  };
  const count = (value) => (Number.isInteger(value) && value >= 0 ? value : 0);

  const ui = {
    files: document.getElementById('files'),
    name: document.getElementById('name'),
    subtitle: document.getElementById('subtitle'),
    latest: document.getElementById('latest'),
    message: document.getElementById('message'),
    body: document.getElementById('body'),
    spacer: document.getElementById('spacer'),
    rows: document.getElementById('rows'),
  };

  const state = {
    files: [],
    follow: false,
    pinned: null,        // the file a click or a step chose; null follows the first
    selected: -1,
    rows: [],
    lit: new Set(),
    highlight: null,     // {path, start, end} from the last step
    pendingScroll: false, // a step's highlight waiting for its file
    drawn: {first: -1, last: -1},
  };

  const currentFile = () => (state.selected >= 0 ? state.files[state.selected] : null);
  const currentID = () => (currentFile() ? currentFile().id : null);

  // A file entry from the data, kept to the fields the page reads.
  const cleanFile = (raw) => ({
    id: text(raw.id),
    name: text(raw.name),
    subtitle: text(raw.subtitle),
    directory: text(raw.directory),
    status: statuses.has(raw.status) ? raw.status : 'modified',
    label: text(raw.label),
    added: count(raw.added),
    removed: count(raw.removed),
    omitted: raw.omitted === true,
    hunks: Array.isArray(raw.hunks) ? raw.hunks : [],
  });

  // MARK: the file list (plain DOM: hundreds of entries at most)

  const listItem = (file, index) => {
    const item = element('div', 'file');
    item.dataset.index = String(index);
    item.appendChild(element('div', 'file-name', file.name));
    const meta = element('div', 'file-meta');
    meta.appendChild(element('span', `status status-${file.status}`, file.label));
    if (file.added > 0 || file.removed > 0) {
      meta.appendChild(element('span', 'count-added', `+${file.added}`));
      meta.appendChild(element('span', 'count-removed', `−${file.removed}`));
    }
    if (file.directory) { meta.appendChild(truncatedAtHead('span', 'file-directory', file.directory)); }
    item.appendChild(meta);
    return item;
  };

  const drawList = () => {
    ui.files.replaceChildren(...state.files.map(listItem));
    markSelection();
  };

  const markSelection = () => {
    Array.from(ui.files.children).forEach((item, index) => {
      item.classList.toggle('selected', index === state.selected);
    });
  };

  // Centres the selected file in the list, as show_diff did natively.
  const revealSelection = () => {
    const item = ui.files.children[state.selected];
    if (!item) { return; }
    ui.files.scrollTop = Math.max(0, item.offsetTop - ui.files.clientHeight / 2 + item.offsetHeight / 2);
  };

  // MARK: the diff body (virtualised)

  const rowElement = (row, index) => {
    const node = element('div', `row row-${row.kind}`);
    if (row.kind === 'title') {
      node.textContent = row.text;
    } else if (row.kind === 'empty') {
      node.textContent = '(empty)';
    } else {
      node.classList.add(row.sign === '+' ? 'added' : row.sign === '-' ? 'removed' : 'context');
      node.appendChild(element('span', 'number', row.old === null ? '' : String(row.old)));
      node.appendChild(element('span', 'number', row.new === null ? '' : String(row.new)));
      node.appendChild(element('span', 'sign', row.sign === '-' ? '−' : row.sign));
      node.appendChild(element('span', 'text', row.text));
    }
    if (state.lit.has(index)) { node.classList.add('lit'); }
    node.dataset.row = String(index);
    return node;
  };

  // Draws the rows the scroll position shows. `force` redraws a window that
  // did not move (new rows, or a new highlight).
  const drawWindow = (force) => {
    const {first, last} = model.visibleWindow(
      ui.body.scrollTop, ui.body.clientHeight, rowHeight, state.rows.length, overscan);
    if (!force && first === state.drawn.first && last === state.drawn.last) { return; }
    state.drawn = {first, last};
    ui.rows.style.transform = `translateY(${first * rowHeight}px)`;
    const nodes = [];
    for (let index = first; index < last; index += 1) { nodes.push(rowElement(state.rows[index], index)); }
    ui.rows.replaceChildren(...nodes);
  };

  const litFor = (file) => {
    const highlight = state.highlight;
    if (!file || !highlight || highlight.path !== file.id) { return new Set(); }
    return new Set(model.highlighted(state.rows, highlight.start, highlight.end));
  };

  const showMessage = (message) => {
    ui.message.hidden = message === null;
    ui.message.textContent = message === null ? '' : message;
  };

  // Shows the selected file. `resetScroll` starts a newly selected file at
  // its top; a re-render of the same file keeps where the reader was.
  const showFile = (resetScroll) => {
    const file = currentFile();
    ui.name.textContent = file ? file.name : '';
    ui.subtitle.replaceChildren(...(file ? [element('bdi', '', file.subtitle)] : []));
    ui.latest.hidden = !(state.follow && state.pinned !== null && state.files.length > 0
      && state.files[0].id !== state.pinned);
    if (!file) {
      showMessage('Nothing to show.');
    } else if (file.omitted) {
      showMessage('This file’s diff is too large to show here.');
    } else if (file.status === 'binary') {
      showMessage('Binary file. There is no text diff to show.');
    } else {
      showMessage(null);
    }
    state.rows = file && !file.omitted && file.status !== 'binary' ? model.rowsFor(file) : [];
    state.lit = litFor(file);
    ui.spacer.style.height = `${state.rows.length * rowHeight}px`;
    ui.spacer.style.setProperty('--natter-diff-cells', String(model.widestLine(state.rows)));
    if (resetScroll) { ui.body.scrollTop = 0; ui.body.scrollLeft = 0; }
    drawWindow(true);
  };

  // Scrolls the body to the first highlighted row; its index, or null.
  const scrollToHighlight = () => {
    const highlight = state.highlight;
    if (!highlight || highlight.path !== currentID()) { return null; }
    const first = model.firstHighlighted(state.rows, highlight.start, highlight.end);
    if (first === null) { return null; }
    ui.body.scrollTop = model.scrollTopFor(first, rowHeight, ui.body.clientHeight);
    ui.body.scrollLeft = 0;
    drawWindow(true);
    return first;
  };

  // A new selection (a click, a step, a re-render): show it, and scroll to
  // the step's highlight when it belongs to this file.
  const select = (index) => {
    const previous = currentID();
    state.selected = index;
    markSelection();
    showFile(currentID() !== previous);
  };

  // MARK: events

  ui.files.addEventListener('click', (event) => {
    const item = event.target instanceof Element ? event.target.closest('.file') : null;
    if (!item) { return; }
    const index = Number(item.dataset.index);
    if (!Number.isInteger(index) || index < 0 || index >= state.files.length) { return; }
    state.pinned = state.files[index].id;
    select(index);
    scrollToHighlight();
  });

  ui.latest.addEventListener('click', () => {
    state.pinned = null;
    select(model.selectedIndex(state.files, null));
  });

  ui.body.addEventListener('scroll', () => drawWindow(false));
  window.addEventListener('resize', () => drawWindow(true));

  // MARK: the contract

  window.natterCanvas = {
    render(data) {
      const source = data !== null && typeof data === 'object' ? data.json : undefined;
      let parsed;
      try {
        parsed = typeof source === 'string' ? JSON.parse(source) : undefined;
      } catch (error) {
        parsed = undefined;
      }
      if (parsed === null || typeof parsed !== 'object' || !Array.isArray(parsed.files)) {
        report('error', 'data.json is not an encoded diff');
        throw new TypeError('data.json must be an encoded {files: [...]}');
      }
      const previous = currentID();
      state.files = parsed.files.filter((raw) => raw !== null && typeof raw === 'object').map(cleanFile);
      state.follow = parsed.follow === true;
      state.selected = model.selectedIndex(state.files, state.pinned);
      drawList();
      showFile(currentID() !== previous);
      let scrollRow = null;
      if (state.pendingScroll && state.highlight && state.highlight.path === currentID()) {
        state.pendingScroll = false;
        scrollRow = scrollToHighlight();
        revealSelection();
      }
      report('rendered');
      return {files: state.files.length, selected: currentID(), scrollRow};
    },

    step(payload) {
      const {path, lines} = model.parseStep(payload);
      state.pinned = path;
      state.highlight = path !== null && lines !== null ? {path, start: lines.start, end: lines.end} : null;
      select(model.selectedIndex(state.files, state.pinned));
      const scrollRow = scrollToHighlight();
      // A highlight whose file is not (yet) in the diff waits for a render
      // that brings it, as WorkspaceDiffView applied a request that arrived
      // before its list existed.
      state.pendingScroll = state.highlight !== null && state.highlight.path !== currentID();
      if (path !== null && path === currentID()) { revealSelection(); }
      return {selected: currentID(), highlighted: state.lit.size, scrollRow, scrollTop: ui.body.scrollTop};
    },
  };

  report('ready');
})();
