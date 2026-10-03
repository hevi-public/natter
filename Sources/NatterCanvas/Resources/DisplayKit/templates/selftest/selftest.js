// natter's internal self-test page (natter#206 phase A, 2026-10-03), used by
// NatterCanvasTests and `natter canvas-check`. Never agent-selectable: it is
// not in CanvasTemplateRegistry.builtIn.
//
// It follows the page contract every template follows (CanvasTemplate.swift):
// window.natterCanvas.render(data) and .step(payload), and status reported as
// a "natter-canvas-status" CustomEvent whose detail is a JSON string. Data goes
// into the page as text, never as HTML (ADR 0019 item 3).
(() => {
  'use strict';
  const report = (type) => {
    document.dispatchEvent(new CustomEvent('natter-canvas-status', {detail: JSON.stringify({type})}));
  };
  const out = () => document.getElementById('out');

  window.natterCanvas = {
    render(data) {
      out().textContent = typeof data === 'string' ? data : JSON.stringify(data);
      report('rendered');
      return {children: out().children.length, text: out().textContent};
    },
    step(payload) {
      return {step: payload};
    },
  };

  document.documentElement.dataset.kitScript = 'ran';
  report('ready');
})();
