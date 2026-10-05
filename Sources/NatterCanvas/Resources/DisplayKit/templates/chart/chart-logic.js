// The chart template's DOM-free half (ADR 0019 item 3, natter#215, 2026-10-03):
// checking the agent's data, the table view's rows, which series a step
// highlights, and the geometry of a bar. No DOM, no d3, no timer:
// NatterCanvasTests loads this file into a bare JavaScriptCore context, and
// the page's chart.js draws with d3 what it returns.
//
// data: {"kind"?: "line" | "bar", "x"?: {"label"?: string}, "y"?: {"label"?: string},
//        "series": [{"name": string, "points": [[x, y], ...]}]}
// x is a number or a string (a category), one kind throughout; y is a number.
// A bar chart treats every x as a category. At most 8 series, because the
// palette has eight categorical slots and never cycles; each series takes the
// slot of its position.
(() => {
  'use strict';
  const {isObject, isString, isNumber, isAbsent, truncate, quote, formatNumber} = globalThis.natterCanvasLogic;

  // Keep in step with CanvasDataLimits (NatterProtocol); the agreement test
  // in NatterCompositionTests compares the two.
  const limits = Object.freeze({series: 8, points: 1000});
  const kinds = ['line', 'bar'];

  const fail = (error) => ({ok: false, error});

  // "x", "y": an object with an optional text label. Returns an error or null.
  const checkAxis = (data, name) => {
    const axis = data[name];
    if (isAbsent(axis)) { return null; }
    if (!isObject(axis)) { return `data.${name} must be an object`; }
    return isAbsent(axis.label) || isString(axis.label) ? null : `data.${name}.label must be a string`;
  };

  // One point: [x, y]. Returns an error or null.
  const checkPoint = (point, where, xKind) => {
    if (!Array.isArray(point) || point.length !== 2) { return `${where} must be [x, y]`; }
    const [x, y] = point;
    if (!isNumber(x) && !isString(x)) { return `${where}[0] must be a number or a string`; }
    if (xKind !== null && typeof x !== xKind) { return `${where}[0] must be a ${xKind}, like the first x`; }
    return isNumber(y) ? null : `${where}[1] must be a number`;
  };

  function normalise(data) {
    if (!isObject(data)) { return fail('data must be an object'); }
    if (!isAbsent(data.kind) && !kinds.includes(data.kind)) { return fail('data.kind must be "line" or "bar"'); }
    for (const axis of ['x', 'y']) {
      const problem = checkAxis(data, axis);
      if (problem !== null) { return fail(problem); }
    }
    if (!Array.isArray(data.series)) { return fail('data.series must be an array'); }
    if (data.series.length === 0) { return fail('data.series is empty'); }
    if (data.series.length > limits.series) {
      return fail(`data.series has ${data.series.length} entries; the limit is ${limits.series}`);
    }
    const kind = isAbsent(data.kind) ? 'line' : data.kind;
    const names = new Set();
    const series = [];
    let xKind = null;
    for (let i = 0; i < data.series.length; i++) {
      const raw = data.series[i];
      if (!isObject(raw)) { return fail(`series[${i}] must be an object`); }
      if (!isString(raw.name) || raw.name === '') { return fail(`series[${i}].name must be a non-empty string`); }
      if (names.has(raw.name)) { return fail(`series[${i}].name repeats ${quote(raw.name)}`); }
      names.add(raw.name);
      if (!Array.isArray(raw.points)) { return fail(`series[${i}].points must be an array`); }
      if (raw.points.length === 0) { return fail(`series[${i}].points is empty`); }
      if (raw.points.length > limits.points) {
        return fail(`series[${i}].points has ${raw.points.length} entries; the limit is ${limits.points}`);
      }
      const seen = new Set();
      const points = [];
      for (let j = 0; j < raw.points.length; j++) {
        const problem = checkPoint(raw.points[j], `series[${i}].points[${j}]`, xKind);
        if (problem !== null) { return fail(problem); }
        const [x, y] = raw.points[j];
        xKind = xKind === null ? typeof x : xKind;
        if ((kind === 'bar' || xKind === 'string') && seen.has(x)) {
          return fail(`series[${i}] repeats the x value ${quote(x)}`);
        }
        seen.add(x);
        points.push([x, y]);
      }
      if (kind === 'line' && xKind === 'number') { points.sort((p, q) => p[0] - q[0]); }
      series.push({name: raw.name, slot: i + 1, points});
    }
    const axisLabel = (axis) => (isObject(axis) && isString(axis.label) ? axis.label.trim() : '');
    // The x values in the order they first appear: the categories of a bar chart or a text axis.
    const categories = [];
    const known = new Set();
    for (const one of series) {
      for (const [x] of one.points) { if (!known.has(x)) { known.add(x); categories.push(x); } }
    }
    return {
      ok: true,
      model: {kind, xKind, xLabel: axisLabel(data.x), yLabel: axisLabel(data.y), series, categories},
    };
  }

  const formatValue = formatNumber;

  // ---- the table view ----

  // The x values in display order: numeric x ascending for a numeric line
  // chart, text x in order of appearance. One per table row, and one per
  // position the hover readout can stop at.
  function xs(model) {
    return model.xKind === 'number' && model.kind === 'line'
      ? Array.from(new Set(model.series.flatMap((one) => one.points.map((point) => point[0])))).sort((a, b) => a - b)
      : model.categories;
  }

  // One row per x, in xs order. A series with no point at an x has an empty
  // cell; the last of two points at one x wins.
  function rows(model) {
    return xs(model).map((x) => ({
      x: isString(x) ? x : formatValue(x),
      cells: model.series.map((one) => {
        let found = '';
        for (const [px, py] of one.points) { if (px === x) { found = formatValue(py); } }
        return found;
      }),
    }));
  }

  // ---- ranges ----

  // The y values' range: always including zero for bars, so they grow from a baseline.
  function yRange(model) {
    let low = Infinity;
    let high = -Infinity;
    for (const one of model.series) {
      for (const [, y] of one.points) { low = Math.min(low, y); high = Math.max(high, y); }
    }
    if (model.kind === 'bar') { low = Math.min(low, 0); high = Math.max(high, 0); }
    if (low === high) { low -= 1; high += 1; }
    return [low, high];
  }

  // The x values' range, for a numeric line chart; one value gets room either side.
  function xRange(model) {
    let low = Infinity;
    let high = -Infinity;
    for (const one of model.series) {
      for (const [x] of one.points) { low = Math.min(low, x); high = Math.max(high, x); }
    }
    if (low === high) { low -= 1; high += 1; }
    return [low, high];
  }

  // ---- bars ----

  // A bar from `base` to `tip` (y pixels), `width` wide at `x`: the data end
  // rounded by `radius`, the baseline end square. A bar shorter than twice the
  // radius is rounded less, so it never inverts. Zero height is no bar.
  function barPath(x, width, base, tip, radius) {
    const height = Math.abs(tip - base);
    if (height === 0 || width <= 0) { return ''; }
    const r = Math.min(radius, height / 2, width / 2);
    const up = tip < base;
    const [x0, x1] = [x, x + width];
    const sign = up ? 1 : -1; // toward the baseline
    return [
      `M${x0},${base}`, `L${x0},${tip + sign * r}`, `Q${x0},${tip} ${x0 + r},${tip}`,
      `L${x1 - r},${tip}`, `Q${x1},${tip} ${x1},${tip + sign * r}`, `L${x1},${base}`, 'Z',
    ].join('');
  }

  // ---- steps ----

  // The position of the series a step names, or null: a step {series: name}
  // names one by its exact name, and anything else names none, which is how a
  // step clears the highlight.
  function focus(model, payload) {
    const name = isObject(payload) && isString(payload.series) ? payload.series : null;
    const at = name === null ? -1 : model.series.findIndex((one) => one.name === name);
    return {series: at < 0 ? null : at};
  }

  // A tick label cut to what fits `pixels` of axis, at about 6.5 px a character.
  const tickLabel = (value, pixels) => truncate(String(value), Math.max(4, Math.floor(pixels / 6.5)));

  // ---- the frame ----

  // The chart's size in CSS pixels for a stage `width` wide, so its text is
  // drawn at its own size instead of scaled with the window (natter#228).
  // Narrower than `minWidth` scrolls; the height follows the width within
  // bounds, so a wide window gets a wide chart rather than a tall one. A
  // width the page could not measure (0, before layout) is the default.
  const frameLimits = Object.freeze({fallback: 720, minWidth: 360, minHeight: 240, maxHeight: 420, ratio: 0.5});
  function frame(width) {
    const m = frameLimits;
    const w = isNumber(width) && width > 0 ? Math.max(m.minWidth, Math.round(width)) : m.fallback;
    return {width: w, height: Math.round(Math.min(m.maxHeight, Math.max(m.minHeight, w * m.ratio)))};
  }

  // ---- hover ----

  // The position in `positions` (ascending pixels) nearest to `at`, or -1
  // when there are none: where the readout's crosshair snaps to. A tie goes
  // to the earlier position.
  function nearest(positions, at) {
    let best = -1;
    for (let i = 0; i < positions.length; i++) {
      if (best < 0 || Math.abs(positions[i] - at) < Math.abs(positions[best] - at)) { best = i; }
    }
    return best;
  }

  // ---- direct labels ----

  // End labels for a line chart's series, `ends` being [{index, y}] (y in
  // pixels, null for a series with no last point): every series gets one, or
  // none does. With more than `maxSeries` lines, or two labels closer than
  // `gap`, the legend alone names them, rather than labels that stack or
  // drift from their lines (dataviz: never stack colliding end labels).
  function endLabels(ends, gap = 14, maxSeries = 4) {
    if (ends.length < 2 || ends.length > maxSeries || ends.some((end) => end.y === null)) { return []; }
    const sorted = ends.slice().sort((a, b) => a.y - b.y);
    for (let i = 1; i < sorted.length; i++) {
      if (sorted[i].y - sorted[i - 1].y < gap) { return []; }
    }
    return ends.map((end) => ({index: end.index, y: end.y}));
  }

  globalThis.natterChartLogic = Object.freeze({
    limits, normalise, formatValue, xs, rows, yRange, xRange, barPath, focus, tickLabel, frameLimits, frame, nearest, endLabels,
  });
})();
