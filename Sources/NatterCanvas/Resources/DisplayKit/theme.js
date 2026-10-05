// natter → page theming (ADR 0019, natter#206 phase B, 2026-10-03). The host
// calls window.natterTheme.apply(tokens) through callAsyncJavaScript with a
// JSON object: `appearance` ("light" or "dark") and colour tokens as #rrggbb
// or #rrggbbaa. Only the keys below are read and only colour-shaped values
// are set, so a token can never become arbitrary CSS. Highlight.js's light
// and dark stylesheets are any <link data-natter-appearance="light|dark">;
// the one that matches is switched on and the other off.
(() => {
  'use strict';
  const properties = {
    text: '--natter-text',
    secondaryText: '--natter-secondary-text',
    background: '--natter-background',
    separator: '--natter-separator',
    accent: '--natter-accent',
    link: '--natter-link',
    codeBackground: '--natter-code-background',
  };
  const colour = /^#[0-9a-fA-F]{6}([0-9a-fA-F]{2})?$/;

  window.natterTheme = {
    apply(tokens) {
      if (tokens === null || typeof tokens !== 'object') { return false; }
      const root = document.documentElement;
      for (const [key, property] of Object.entries(properties)) {
        const value = tokens[key];
        if (typeof value === 'string' && colour.test(value)) { root.style.setProperty(property, value); }
      }
      const appearance = tokens.appearance === 'dark' ? 'dark' : 'light';
      root.dataset.appearance = appearance;
      root.style.colorScheme = appearance;
      for (const link of document.querySelectorAll('link[data-natter-appearance]')) {
        link.media = link.dataset.natterAppearance === appearance ? 'all' : 'not all';
      }
      return true;
    },
  };
})();
