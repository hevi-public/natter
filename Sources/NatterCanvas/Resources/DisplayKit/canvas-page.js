// The page contract the d3 templates share (ADR 0019 item 3, natter#215,
// 2026-10-03): `window.natterCanvas.render(data)` and `.step(payload)`, which
// natter calls through callAsyncJavaScript (CanvasTemplate.swift), and the
// status events a page may send back (CanvasStatusBridge).
//
// A template supplies four functions and gets the same behaviour on bad data
// as every other:
//   parse(data)           -> {ok: true, model} or {ok: false, error}
//   draw(model)           -> a small JSON summary of what was drawn
//   clear()               -> empties the page
//   step(model, payload)  -> {matched: n}, how many elements the step highlights
//
// Only `render` ever reports `error`. A page that reports `error` is shown by
// natter as failed (CanvasPanelPhase), so a step that names something absent
// must not: it highlights nothing and returns {matched: 0}.
(() => {
  'use strict';

  // The relay in natter's own world caps and checks the event; a message is
  // for the unified log and for tests, never spoken or shown (ADR 0019 2(h)).
  const report = (type, message) => {
    const detail = message === undefined ? {type} : {type, message: String(message).slice(0, 300)};
    document.dispatchEvent(new CustomEvent('natter-canvas-status', {detail: JSON.stringify(detail)}));
  };

  const install = ({parse, draw, clear, step}) => {
    let model = null;

    const failed = (message, error) => {
      model = null;
      clear();
      report('error', message);
      return error;
    };

    window.natterCanvas = {
      render(data) {
        const parsed = parse(data);
        if (!parsed.ok) { throw failed(parsed.error, new TypeError(parsed.error)); }
        let summary;
        try {
          summary = draw(parsed.model);
        } catch (error) {
          throw failed(`could not draw: ${error && error.message}`, error);
        }
        model = parsed.model;
        report('rendered');
        return summary;
      },
      step(payload) {
        return model === null ? {matched: 0} : step(model, payload);
      },
    };
    report('ready');
  };

  window.natterPage = Object.freeze({install});
})();
