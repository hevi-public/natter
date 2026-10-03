// The code template (natter#205, 2026-10-03): a read-only workspace file,
// read by natter itself under the conversation's read rules (ReadScope),
// with line numbers and highlight.js colouring. Opened by `show_file`.
//
// It follows the page contract every template follows (CanvasTemplate.swift):
// window.natterCanvas.render(data) and .step(payload), status reported as a
// "natter-canvas-status" CustomEvent whose detail is a JSON string.
//
// render(data): {path: string, text: string, lines?: "12-18"}, or
// {path: string, notice: string} when natter will not show the content (too
// large, or not text); the notice is natter's own fixed sentence.
//
// step(payload): {lines: "12-18"} highlights those lines and scrolls the
// first of them a quarter of the way down; any other object clears the
// highlight. A step before the first render is applied by that render.
//
// The file's text never becomes markup. highlight.js escapes what it
// returns; its output is then read through an inert DOMParser document,
// where only <span> class names that are plain words survive (as
// natterCodeModel.cleanClasses allows), and the page is built from those
// tokens with createElement and textContent. The CSP (no inline script, no
// inline handlers) is the line behind both. Nothing here uses
// requestAnimationFrame: a hidden page gets none.
(() => {
  'use strict';

  const model = globalThis.natterCodeModel;
  // The fixed row height, matching code.css's .row.
  const rowHeight = 18;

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

  const ui = {
    name: document.getElementById('name'),
    subtitle: document.getElementById('subtitle'),
    message: document.getElementById('message'),
    body: document.getElementById('body'),
    rows: document.getElementById('rows'),
  };

  const state = {rendered: false, lineCount: 0, range: null, lit: []};

  // highlight.js's output as tokens, read from an inert document: text nodes
  // carry the classes of the <span>s around them; any other element counts
  // for its text only.
  const tokensFromHighlight = (html) => {
    const parsed = new DOMParser().parseFromString(`<!doctype html><body>${html}`, 'text/html');
    const tokens = [];
    const walk = (node, classes) => {
      for (const child of Array.from(node.childNodes)) {
        if (child.nodeType === Node.TEXT_NODE) {
          tokens.push({text: child.nodeValue || '', classes});
        } else if (child.nodeType === Node.ELEMENT_NODE) {
          walk(child, child.tagName === 'SPAN' ? classes.concat(model.cleanClasses(child.getAttribute('class'))) : classes);
        }
      }
    };
    walk(parsed.body, []);
    return tokens;
  };

  const tokensFor = (text, language) => {
    if (language && typeof hljs !== 'undefined' && hljs.getLanguage(language)) {
      try {
        return tokensFromHighlight(hljs.highlight(text, {language, ignoreIllegals: true}).value);
      } catch (error) {
        // Fall through to plain text.
      }
    }
    return [{text, classes: []}];
  };

  const rowElement = (tokens, index) => {
    const row = element('div', 'row');
    row.appendChild(element('span', 'number', String(index + 1)));
    const text = element('span', 'text');
    for (const token of tokens) {
      const span = element('span', '', token.text);
      if (token.classes.length > 0) { span.className = token.classes.join(' '); }
      text.appendChild(span);
    }
    row.appendChild(text);
    return row;
  };

  const showMessage = (message) => {
    ui.message.hidden = message === null;
    ui.message.textContent = message === null ? '' : message;
  };

  // Lights `state.range` and scrolls to its first row; the first lit row, or null.
  const applyHighlight = () => {
    for (const index of state.lit) { ui.rows.children[index]?.classList.remove('lit'); }
    state.lit = model.highlighted(state.lineCount, state.range);
    for (const index of state.lit) { ui.rows.children[index]?.classList.add('lit'); }
    if (state.lit.length === 0) { return null; }
    ui.body.scrollTop = model.scrollTopFor(state.lit[0], rowHeight, ui.body.clientHeight);
    ui.body.scrollLeft = 0;
    return state.lit[0];
  };

  window.natterCanvas = {
    render(data) {
      const source = data !== null && typeof data === 'object' ? data : {};
      const path = typeof source.path === 'string' ? source.path : null;
      const notice = typeof source.notice === 'string' ? source.notice : null;
      const text = typeof source.text === 'string' ? source.text : null;
      if (path === null || (notice === null && text === null)) {
        report('error', 'data needs a path and its text or a notice');
        throw new TypeError('data must be {path, text} or {path, notice}');
      }
      ui.name.textContent = path.split('/').pop();
      ui.subtitle.replaceChildren(element('bdi', '', path));
      let language = null;
      if (notice !== null) {
        showMessage(notice);
        ui.rows.replaceChildren();
        state.lineCount = 0;
      } else {
        showMessage(null);
        language = model.languageFor(path);
        const lines = model.splitLines(tokensFor(text, language));
        ui.rows.replaceChildren(...lines.map(rowElement));
        state.lineCount = lines.length;
      }
      state.lit = [];
      if (typeof source.lines === 'string') { state.range = model.parseLines(source.lines); }
      ui.body.scrollTop = 0;
      ui.body.scrollLeft = 0;
      const scrollRow = applyHighlight();
      state.rendered = true;
      report('rendered');
      return {lines: state.lineCount, language, highlighted: state.lit.length, scrollRow};
    },

    step(payload) {
      state.range = model.parseStep(payload).lines;
      if (!state.rendered) { return {highlighted: 0, scrollRow: null, pending: true}; }
      const scrollRow = applyHighlight();
      return {highlighted: state.lit.length, scrollRow, scrollTop: ui.body.scrollTop};
    },
  };

  report('ready');
})();
