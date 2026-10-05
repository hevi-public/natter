// The DOM-free helpers the d3 templates share (ADR 0019 item 3, natter#215,
// 2026-10-03). Loaded as a plain script by each template page and, by
// NatterCanvasTests, into a JavaScriptCore context that has no DOM: it
// touches neither `document` nor `window`, and nothing here uses a timer.
(() => {
  'use strict';

  const isObject = (value) => value !== null && typeof value === 'object' && !Array.isArray(value);
  const isString = (value) => typeof value === 'string';
  const isNumber = (value) => typeof value === 'number' && Number.isFinite(value);
  // An optional field is absent or null; the agent may send either.
  const isAbsent = (value) => value === undefined || value === null;

  // Text as one line: runs of whitespace (newlines included) become one space.
  const oneLine = (text) => text.replace(/\s+/g, ' ').trim();

  // At most `max` code points, with an ellipsis when something was cut.
  const truncate = (text, max) => {
    const characters = Array.from(text);
    return characters.length > max ? characters.slice(0, max - 1).join('') + '…' : text;
  };

  // A short, one-line quotation of agent text for an error message.
  const quote = (text) => `"${truncate(oneLine(String(text)), 40)}"`;

  // The width in px of `text` set in `size`-px system sans, estimated from
  // character classes. Deterministic and DOM-free on purpose: a layout that
  // measured text in the page would depend on the fonts installed.
  const textWidth = (text, size = 12) => {
    let em = 0;
    for (const character of text) {
      if (character.codePointAt(0) >= 0x2e80) { em += 1; continue; }
      if (character === ' ') { em += 0.28; continue; }
      if ('iljtfr.,:;\'`|!()[]{}/\\-'.includes(character)) { em += 0.33; continue; }
      if ('mwMW@%'.includes(character)) { em += 0.88; continue; }
      if (character >= 'A' && character <= 'Z') { em += 0.68; continue; }
      em += character >= '0' && character <= '9' ? 0.58 : 0.56;
    }
    return Math.ceil(em * size);
  };

  const clamp = (value, low, high) => Math.min(high, Math.max(low, value));
  const round1 = (value) => Math.round(value * 10) / 10;

  // A number as the page shows it: no more than 8 significant digits, so a sum
  // such as 0.1 + 0.2 reads 0.3.
  const formatNumber = (value) => String(Number(value.toPrecision(8)));

  globalThis.natterCanvasLogic = Object.freeze({
    isObject, isString, isNumber, isAbsent, oneLine, truncate, quote, textWidth, clamp, round1, formatNumber,
  });
})();
