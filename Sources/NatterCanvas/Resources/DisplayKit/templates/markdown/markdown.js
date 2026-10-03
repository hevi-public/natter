// The markdown template (ADR 0019 item 3, natter#206 phase B, 2026-10-03).
//
// data: {"markdown": string}. It follows the page contract every template
// follows (CanvasTemplate.swift): window.natterCanvas.render(data) and
// .step(payload), status reported as a "natter-canvas-status" CustomEvent
// whose detail is a JSON string.
//
// Agent markup never becomes markup. markdown-it runs with raw HTML off
// (`html: false`, so `<script>` and `<img onerror>` come out escaped), with
// linkify and the typographer off, and its own link check drops
// `javascript:`. Its output then goes through an allowlist below before it
// reaches the page: only the elements and attributes Markdown produces
// survive, an href must be http(s), mailto or a fragment, and a src must be
// http(s) (blocked by the canvas containment, ADR 0019 item 2(a)) or a
// data: image. The CSP (no inline script, no inline handlers) is the line
// behind both.
//
// Links render, but a click never navigates: it is prevented here, and the
// navigation delegate cancels any navigation that gets past (item 2(e)).
// Opening a link from native UI is a later issue.
//
// step(payload) is a no-op for markdown in phase B; `present` drives only the
// Workspace diff until natter#214. Nothing here uses requestAnimationFrame:
// a hidden page gets none, and a panel renders before it is shown.
(() => {
  'use strict';

  const report = (type, message) => {
    const detail = message === undefined ? {type} : {type, message};
    document.dispatchEvent(new CustomEvent('natter-canvas-status', {detail: JSON.stringify(detail)}));
  };

  const highlight = (code, language) => {
    if (!language || !hljs.getLanguage(language)) { return ''; }
    try {
      return hljs.highlight(code, {language, ignoreIllegals: true}).value;
    } catch (error) {
      return '';
    }
  };

  const markdown = window.markdownit({html: false, linkify: false, typographer: false, highlight});

  const allowed = {
    P: [], H1: [], H2: [], H3: [], H4: [], H5: [], H6: [], EM: [], STRONG: [], S: [], DEL: [],
    CODE: ['class'], SPAN: ['class'], PRE: [], BLOCKQUOTE: [], UL: [], OL: ['start'], LI: [],
    A: ['href', 'title'], IMG: ['src', 'alt', 'title'], HR: [], BR: [],
    TABLE: [], THEAD: [], TBODY: [], TR: [], TH: ['style'], TD: ['style'],
  };
  const safeHref = /^(https?:|mailto:|#)/i;
  const safeSrc = /^(https?:|data:image\/(png|gif|jpeg|webp);)/i;
  const safeStyle = /^text-align:(left|right|center)$/;

  const keeps = (tag, attribute) => {
    if (!allowed[tag].includes(attribute.name)) { return false; }
    if (attribute.name === 'href') { return safeHref.test(attribute.value); }
    if (attribute.name === 'src') { return safeSrc.test(attribute.value); }
    if (attribute.name === 'style') { return safeStyle.test(attribute.value); }
    return true;
  };

  // An element Markdown does not produce becomes its own text; anything that
  // is neither element nor text (a comment) is dropped.
  const clean = (node) => {
    for (const child of Array.from(node.childNodes)) {
      if (child.nodeType === Node.TEXT_NODE) { continue; }
      if (child.nodeType !== Node.ELEMENT_NODE) { child.remove(); continue; }
      if (!Object.hasOwn(allowed, child.tagName)) {
        child.replaceWith(document.createTextNode(child.textContent || ''));
        continue;
      }
      for (const attribute of Array.from(child.attributes)) {
        if (!keeps(child.tagName, attribute)) { child.removeAttribute(attribute.name); }
      }
      clean(child);
    }
  };

  document.addEventListener('click', (event) => {
    if (event.target instanceof Element && event.target.closest('a')) { event.preventDefault(); }
  });

  window.natterCanvas = {
    render(data) {
      const source = data !== null && typeof data === 'object' ? data.markdown : undefined;
      if (typeof source !== 'string') {
        report('error', 'data.markdown is not a string');
        throw new TypeError('data.markdown must be a string');
      }
      // DOMParser builds an inert document: nothing in it runs or loads.
      const parsed = new DOMParser().parseFromString(markdown.render(source), 'text/html');
      clean(parsed.body);
      const out = document.getElementById('document');
      out.replaceChildren(...Array.from(parsed.body.childNodes, (node) => document.importNode(node, true)));
      report('rendered');
      return {blocks: out.children.length};
    },
    step(payload) {
      return null;
    },
  };

  report('ready');
})();
