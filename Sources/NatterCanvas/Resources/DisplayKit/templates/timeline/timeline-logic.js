// The timeline template's DOM-free half (ADR 0019 item 3, natter#215,
// 2026-10-03): strict time parsing, checking the agent's data, packing events
// into rows so no two overlap, and which events a step's time range touches.
// No DOM, no d3, no timer: NatterCanvasTests loads this file into a bare
// JavaScriptCore context, and the page's timeline.js draws what it returns.
//
// data: {"unit"?: string,
//        "events": [{"label": string, "start": t, "end"?: t, "lane"?: string}]}
// t is a number or an ISO-8601 string, one kind throughout. An event with no
// end, or an end equal to its start, is an instant. Events in one lane share
// its rows; lanes are in order of first appearance.
//
// Time is never read with Date.parse: a time without an offset would be
// local time, and a layout that depends on the machine's time zone is not one.
// A string is one of the forms below, and a time with no offset is UTC.
(() => {
  'use strict';
  const {isObject, isString, isNumber, isAbsent, oneLine, truncate, textWidth, round1, formatNumber} =
    globalThis.natterCanvasLogic;

  // Keep in step with CanvasDataLimits (NatterProtocol); the agreement test
  // in NatterCompositionTests compares the two.
  const limits = Object.freeze({events: 1000});
  const metrics = Object.freeze({
    width: 960, gutter: 150, gutterNone: 20, right: 28, top: 34, row: 24, lanePad: 6,
    instant: 6, gap: 10, labelChars: 40, labelPad: 8, minBar: 3, laneChars: 20, bottom: 10, minWidth: 480,
  });

  const fail = (error) => ({ok: false, error});

  // ---- time ----

  //   YYYY-MM-DD
  //   YYYY-MM-DDTHH:MM[:SS[.f to fffffffff]][Z or +HH:MM or -HH:MM]
  const pattern = /^(\d{4})-(\d{2})-(\d{2})(?:T(\d{2}):(\d{2})(?::(\d{2})(?:\.(\d{1,9}))?)?(Z|[+-]\d{2}:\d{2})?)?$/;

  // A zone as minutes east of UTC, or null when it is not a valid one.
  function zoneMinutes(zone) {
    if (zone === undefined || zone === 'Z') { return 0; }
    const hours = Number(zone.slice(1, 3));
    const minutes = Number(zone.slice(4, 6));
    if (hours > 23 || minutes > 59) { return null; }
    return (zone[0] === '-' ? -1 : 1) * (hours * 60 + minutes);
  }

  // Milliseconds since the epoch for a number (itself) or an ISO-8601 string
  // of the forms above; null for anything else, a date that does not exist
  // (30 February, 31 April) included.
  function parseTime(value) {
    if (isNumber(value)) { return value; }
    if (!isString(value)) { return null; }
    const parts = pattern.exec(value);
    if (parts === null) { return null; }
    const [year, month, day] = [Number(parts[1]), Number(parts[2]), Number(parts[3])];
    const hour = parts[4] === undefined ? 0 : Number(parts[4]);
    const minute = parts[5] === undefined ? 0 : Number(parts[5]);
    const second = parts[6] === undefined ? 0 : Number(parts[6]);
    const millis = parts[7] === undefined ? 0 : Number(parts[7].slice(0, 3).padEnd(3, '0'));
    const offset = zoneMinutes(parts[8]);
    if (month < 1 || month > 12 || hour > 23 || minute > 59 || second > 59 || offset === null) { return null; }
    const date = new Date(0);
    date.setUTCFullYear(year, month - 1, day);
    date.setUTCHours(hour, minute, second, millis);
    // A day past the end of its month rolls into the next; that is how it is caught.
    if (date.getUTCFullYear() !== year || date.getUTCMonth() !== month - 1 || date.getUTCDate() !== day) { return null; }
    return date.getTime() - offset * 60000;
  }

  // One start or end: {value, kind, text} or {error}. `kind` is what the data uses throughout.
  function readTime(raw, where, kind) {
    if (!isNumber(raw) && !isString(raw)) { return {error: `${where} must be a number or an ISO-8601 string`}; }
    const own = typeof raw;
    if (kind !== null && own !== kind) { return {error: `${where} must be a ${kind}, like the first time`}; }
    const value = parseTime(raw);
    if (value === null) { return {error: `${where} is not an ISO-8601 time`}; }
    return {value, kind: own, text: own === 'number' ? formatNumber(raw) : raw};
  }

  // ---- checking the data ----

  function normalise(data) {
    if (!isObject(data)) { return fail('data must be an object'); }
    if (!Array.isArray(data.events)) { return fail('data.events must be an array'); }
    if (data.events.length === 0) { return fail('data.events is empty'); }
    if (data.events.length > limits.events) {
      return fail(`data.events has ${data.events.length} entries; the limit is ${limits.events}`);
    }
    if (!isAbsent(data.unit) && !isString(data.unit)) { return fail('data.unit must be a string'); }
    const lanes = [];
    const events = [];
    let kind = null;
    for (let i = 0; i < data.events.length; i++) {
      const raw = data.events[i];
      if (!isObject(raw)) { return fail(`events[${i}] must be an object`); }
      if (!isString(raw.label)) { return fail(`events[${i}].label must be a string`); }
      if (!isAbsent(raw.lane) && !isString(raw.lane)) { return fail(`events[${i}].lane must be a string`); }
      const start = readTime(raw.start, `events[${i}].start`, kind);
      if (start.error !== undefined) { return fail(start.error); }
      kind = start.kind;
      const end = isAbsent(raw.end) ? null : readTime(raw.end, `events[${i}].end`, kind);
      if (end !== null && end.error !== undefined) { return fail(end.error); }
      if (end !== null && end.value < start.value) { return fail(`events[${i}].end is before its start`); }
      const lane = isString(raw.lane) ? raw.lane : '';
      if (!lanes.includes(lane)) { lanes.push(lane); }
      const label = oneLine(raw.label);
      events.push({
        index: i, label, text: truncate(label, metrics.labelChars), lane, laneIndex: lanes.indexOf(lane),
        start: start.value, end: end === null || end.value === start.value ? null : end.value,
        startText: start.text, endText: end === null ? null : end.text,
      });
    }
    const first = Math.min(...events.map((event) => event.start));
    const last = Math.max(...events.map((event) => (event.end === null ? event.start : event.end)));
    // Room either side; one instant, or all events at one time, still has a span.
    const pad = last > first ? (last - first) * 0.02 : kind === 'string' ? 1000 : 1;
    return {
      ok: true,
      model: {
        timeKind: kind === 'string' ? 'time' : 'number', unit: isString(data.unit) ? data.unit.trim() : '',
        events, lanes, domain: [first - pad, last + pad],
      },
    };
  }

  // ---- layout ----

  // Where every event goes, in the viewBox the page draws: lanes top to bottom
  // in order of first appearance, each as tall as its rows; within a lane an
  // event takes the first row where it and its label fit beside what is
  // already there. The label goes to the right of the event, or the left when
  // the right has no room, or over it (with a halo, in the page) when neither
  // has. Packing is in pixels, because a label is as wide as its text and not
  // as long as its time.
  //
  // `width` is the page's own width in CSS pixels (natter#228), so the page
  // draws at that size and its text is never scaled; at least `minWidth`
  // (narrower scrolls), and metrics.width when absent or unmeasured (0).
  function layout(model, width) {
    const m = metrics;
    const total = isNumber(width) && width > 0 ? Math.max(m.minWidth, Math.round(width)) : m.width;
    const laneless = model.lanes.length === 1 && model.lanes[0] === '';
    const left = laneless ? m.gutterNone : m.gutter;
    const right = total - m.right;
    const [from, to] = model.domain;
    const x = (time) => left + ((time - from) / (to - from)) * (right - left);
    const placed = new Array(model.events.length);
    const lanes = [];
    let top = m.top;
    model.lanes.forEach((name, laneIndex) => {
      const rowEnds = [];
      const mine = model.events.filter((event) => event.laneIndex === laneIndex)
        .sort((a, b) => a.start - b.start || a.index - b.index);
      for (const event of mine) {
        const x0 = x(event.start);
        const x1 = event.end === null ? x0 : Math.max(x(event.end), x0 + m.minBar);
        const markLeft = event.end === null ? x0 - m.instant : x0;
        const markRight = event.end === null ? x0 + m.instant : x1;
        const width = textWidth(event.text);
        let side = 'right';
        let labelX = markRight + m.labelPad;
        let extent = [markLeft, labelX + width];
        if (labelX + width > total - 8) {
          side = 'left';
          labelX = markLeft - m.labelPad;
          extent = [labelX - width, markRight];
          if (labelX - width < 8) {
            side = 'over';
            labelX = markLeft + m.labelPad;
            extent = [markLeft, Math.max(markRight, labelX + width)];
          }
        }
        let row = rowEnds.findIndex((end) => end + m.gap <= extent[0]);
        if (row < 0) { row = rowEnds.length; rowEnds.push(0); }
        rowEnds[row] = extent[1];
        placed[event.index] = {
          index: event.index, x0: round1(x0), x1: round1(x1), instant: event.end === null,
          row, side, labelX: round1(labelX), cy: round1(top + m.lanePad + row * m.row + m.row / 2),
        };
      }
      const rows = Math.max(rowEnds.length, 1);
      const height = rows * m.row + 2 * m.lanePad;
      lanes.push({name, text: truncate(oneLine(name), m.laneChars), top: round1(top), height, rows});
      top += height;
    });
    return {
      width: total, height: round1(top + m.bottom), left, right: round1(right), axisY: m.top, plotBottom: round1(top),
      laneless, lanes, events: placed,
    };
  }

  // ---- steps ----

  // The time range of a step {start, end}: the same kind of time as the data
  // (numbers, or ISO-8601 strings), `end` defaulting to `start`, and an end
  // before the start no range. Null for anything else, which clears the highlight.
  function stepRange(model, payload) {
    if (!isObject(payload)) { return null; }
    const kind = model.timeKind === 'number' ? 'number' : 'string';
    const read = (value) => (typeof value === kind ? parseTime(value) : null);
    const start = read(payload.start);
    const end = isAbsent(payload.end) ? start : read(payload.end);
    return start === null || end === null || end < start ? null : {start, end};
  }

  // The range a step names and the events it touches: an event is touched
  // when it overlaps the range, ends included.
  function focus(model, payload) {
    const range = stepRange(model, payload);
    if (range === null) { return {range: null, events: []}; }
    const touched = model.events
      .filter((event) => event.start <= range.end && (event.end === null ? event.start : event.end) >= range.start)
      .map((event) => event.index);
    return {range: [range.start, range.end], events: touched};
  }

  globalThis.natterTimelineLogic = Object.freeze({limits, metrics, parseTime, normalise, layout, stepRange, focus});
})();
