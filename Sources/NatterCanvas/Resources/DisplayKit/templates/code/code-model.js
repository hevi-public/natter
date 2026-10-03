// The code template's DOM-free half (natter#205, 2026-10-03).
//
// Everything here is pure: no window, no document, no timers. It runs in the
// page (loaded before code.js) and in JavaScriptCore under `swift test`
// (CodeModelTests).
//
// A token is {text: string, classes: [string]}: a run of the file's text and
// the highlight.js classes around it. Tokens come from highlight.js's output
// after code.js has read it through an inert document; this file never sees
// HTML.
globalThis.natterCodeModel = (() => {
  'use strict';

  // "12" or "12-18", strictly (NatterProtocol's LineRange): ASCII digits, no
  // spaces or signs, start >= 1 and start <= end. Anything else is no range.
  const parseLines = (text) => {
    if (typeof text !== 'string') { return null; }
    const match = /^([0-9]+)(?:-([0-9]+))?$/.exec(text);
    if (match === null) { return null; }
    const start = Number(match[1]);
    const end = match[2] === undefined ? start : Number(match[2]);
    if (!Number.isSafeInteger(start) || !Number.isSafeInteger(end) || start < 1 || end < start) { return null; }
    return {start, end};
  };

  // A step's payload, checked: {lines: "12-18"} highlights those lines; an
  // object without a valid `lines` clears the highlight.
  const parseStep = (payload) => {
    const source = payload !== null && typeof payload === 'object' ? payload : {};
    return {lines: parseLines(source.lines)};
  };

  // highlight.js's language for a file, from its name; null for plain text.
  // Only names in the vendored "common" bundle (vendor/VENDOR.md).
  const extensions = {
    swift: 'swift', js: 'javascript', mjs: 'javascript', cjs: 'javascript', jsx: 'javascript',
    ts: 'typescript', tsx: 'typescript', json: 'json', sh: 'bash', bash: 'bash', zsh: 'bash',
    py: 'python', md: 'markdown', markdown: 'markdown', yml: 'yaml', yaml: 'yaml', css: 'css',
    scss: 'scss', less: 'less', html: 'xml', htm: 'xml', xml: 'xml', plist: 'xml', svg: 'xml',
    c: 'c', h: 'c', cc: 'cpp', cpp: 'cpp', hpp: 'cpp', m: 'objectivec', mm: 'objectivec',
    cs: 'csharp', go: 'go', java: 'java', kt: 'kotlin', kts: 'kotlin', rs: 'rust', rb: 'ruby',
    php: 'php', pl: 'perl', lua: 'lua', r: 'r', sql: 'sql', ini: 'ini', toml: 'ini',
    graphql: 'graphql', diff: 'diff', patch: 'diff',
  };
  const names = {makefile: 'makefile', gnumakefile: 'makefile', dockerfile: 'bash'};
  const languageFor = (path) => {
    if (typeof path !== 'string') { return null; }
    const name = path.split('/').pop().toLowerCase();
    if (Object.hasOwn(names, name)) { return names[name]; }
    const dot = name.lastIndexOf('.');
    if (dot <= 0) { return null; }
    const extension = name.slice(dot + 1);
    return Object.hasOwn(extensions, extension) ? extensions[extension] : null;
  };

  // highlight.js class names are words like "hljs-title" or "function_";
  // anything else is dropped, so a class can never carry markup or CSS.
  const cleanClasses = (className) => (typeof className === 'string' ? className.split(/\s+/) : [])
    .filter((name) => /^[A-Za-z0-9_-]+$/.test(name));

  // Tokens to lines: each line a list of tokens, a token split where the
  // text has a newline. A final newline ends the last line rather than
  // starting an empty one, as an editor counts lines; an empty file is one
  // empty line.
  const splitLines = (tokens) => {
    const lines = [[]];
    for (const token of Array.isArray(tokens) ? tokens : []) {
      const text = token !== null && typeof token === 'object' && typeof token.text === 'string' ? token.text : '';
      const classes = Array.isArray(token && token.classes) ? token.classes.filter((name) => typeof name === 'string') : [];
      const parts = text.split('\n');
      parts.forEach((part, index) => {
        if (index > 0) { lines.push([]); }
        if (part.length > 0) { lines[lines.length - 1].push({text: part, classes}); }
      });
    }
    if (lines.length > 1 && lines[lines.length - 1].length === 0) { lines.pop(); }
    return lines;
  };

  // The 0-based row indices a 1-based range lights, clipped to the file.
  const highlighted = (lineCount, range) => {
    if (range === null || typeof range !== 'object') { return []; }
    const rows = [];
    for (let line = range.start; line <= Math.min(range.end, lineCount); line += 1) { rows.push(line - 1); }
    return rows;
  };

  // Where the body scrolls so row `index` sits a quarter of the way down,
  // the lines above it visible as context (the diff template's rule,
  // natter#214).
  const scrollTopFor = (index, rowHeight, viewportHeight) =>
    Math.max(0, index * rowHeight - Math.floor(Math.max(0, viewportHeight) * 0.25));

  return {parseLines, parseStep, languageFor, cleanClasses, splitLines, highlighted, scrollTopFor};
})();
