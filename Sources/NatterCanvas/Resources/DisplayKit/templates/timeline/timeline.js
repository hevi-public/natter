// The timeline template's page half (ADR 0019 item 3, natter#215, 2026-10-03):
// draws what timeline-logic.js laid out, with d3's axis.
//
// Agent data reaches the page as text and attributes only: d3's .text() and
// .attr(), never .html() and never markup assembled from strings. Colour comes
// from theme.css's variables.
//
// A step {start, end} washes that time range over the lanes, keeps the events
// that overlap it and dims the rest; a step that names no range, or one in the
// wrong kind of time, clears it. It reports no error: only `render` does
// (canvas-page.js). No transition and no requestAnimationFrame: a hidden page
// gets none.
//
// The timeline is laid out at the stage's own width in CSS pixels, so its
// text is set at its own size rather than scaled with the window, and laid
// out again, with its step, when that width changes (natter#228). A
// ResizeObserver callback is not a frame callback; it only redraws.
(() => {
  'use strict';
  const logic = globalThis.natterTimelineLogic;
  const {metrics} = logic;
  const stage = document.getElementById('stage');
  let current = null; // {model, payload}: what a redraw at a new width needs
  let view = null; // the selections of the timeline on the page, for a step

  // A time as a position on the axis: ISO-8601 data is on a UTC axis of dates.
  const scaleFor = (model, layout) => {
    const range = [layout.left, layout.right];
    return model.timeKind === 'time'
      ? d3.scaleUtc().domain(model.domain.map((ms) => new Date(ms))).range(range)
      : d3.scaleLinear().domain(model.domain).range(range);
  };

  const diamond = (x, y, r) => `M${x},${y - r}L${x + r},${y}L${x},${y + r}L${x - r},${y}Z`;

  const tooltip = (model) => (d) => {
    const unit = model.timeKind === 'number' && model.unit !== '' ? ` ${model.unit}` : '';
    const when = d.end === null ? `${d.startText}${unit}` : `${d.startText} → ${d.endText}${unit}`;
    return [d.label, d.lane === '' ? null : d.lane, when].filter((line) => line !== null).join('\n');
  };

  function drawLanes(svg, layout) {
    const lanes = svg.append('g').attr('class', 'lanes').selectAll('g').data(layout.lanes).join('g')
      .attr('class', (d, at) => (at % 2 === 1 ? 'lane is-odd' : 'lane'));
    lanes.append('rect').attr('class', 'band').attr('x', 0).attr('y', (d) => d.top).attr('width', layout.width)
      .attr('height', (d) => d.height);
    if (layout.laneless) { return; }
    lanes.append('text').attr('class', 'lane-label').attr('x', layout.left - 12)
      .attr('y', (d) => d.top + metrics.lanePad + metrics.row / 2).attr('dominant-baseline', 'central')
      .text((d) => (d.name === '' ? '—' : d.text));
    lanes.append('title').text((d) => (d.name === '' ? 'No lane' : d.name));
  }

  function drawEvents(svg, model, layout) {
    const data = model.events.map((event) => ({...event, ...layout.events[event.index]}));
    const events = svg.append('g').attr('class', 'events').selectAll('g').data(data).join('g')
      .attr('class', 'event')
      .attr('data-event', (d) => d.index);
    events.filter((d) => !d.instant).append('rect').attr('class', 'bar')
      .attr('x', (d) => d.x0).attr('y', (d) => d.cy - 6).attr('width', (d) => d.x1 - d.x0).attr('height', 12).attr('rx', 3);
    events.filter((d) => d.instant).append('path').attr('class', 'instant').attr('d', (d) => diamond(d.x0, d.cy, metrics.instant));
    events.append('text').attr('class', 'label').attr('x', (d) => d.labelX).attr('y', (d) => d.cy)
      .attr('text-anchor', (d) => (d.side === 'left' ? 'end' : 'start')).attr('dominant-baseline', 'central')
      .text((d) => d.text);
    events.append('title').text(tooltip(model));
    return events;
  }

  // The stage's content width: what the timeline is laid out to fill.
  const measure = () => {
    const style = getComputedStyle(stage);
    return stage.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight);
  };

  function paint() {
    const {model} = current;
    const layout = logic.layout(model, measure());
    const scale = scaleFor(model, layout);
    stage.replaceChildren();
    const svg = d3.select(stage).append('svg')
      .attr('width', layout.width).attr('height', layout.height)
      .attr('viewBox', `0 0 ${layout.width} ${layout.height}`)
      .attr('role', 'img')
      .attr('aria-label', `Timeline of ${model.events.length} events`);
    drawLanes(svg, layout);
    const ticks = Math.max(3, Math.min(10, Math.floor((layout.right - layout.left) / 110)));
    const axis = d3.axisTop(scale).ticks(ticks).tickSize(-(layout.plotBottom - layout.axisY)).tickPadding(8);
    svg.append('g').attr('class', 'axis').attr('transform', `translate(0,${layout.axisY})`).call(axis);
    if (model.unit !== '') {
      svg.append('text').attr('class', 'unit').attr('x', layout.right).attr('y', 12).attr('text-anchor', 'end').text(model.unit);
    }
    const band = svg.append('rect').attr('class', 'range').attr('y', layout.axisY).attr('height', layout.plotBottom - layout.axisY);
    const events = drawEvents(svg, model, layout);
    view = {svg, band, events, scale, layout, isTime: model.timeKind === 'time'};
    if (current.payload !== null) { mark(model, current.payload); }
  }

  function draw(model) {
    current = {model, payload: null};
    paint();
    return {events: model.events.length, lanes: view.layout.lanes.length};
  }

  function clear() {
    current = null;
    view = null;
    stage.replaceChildren();
  }

  const position = (time) => view.scale(view.isTime ? new Date(time) : time);

  function step(model, payload) {
    current.payload = payload;
    return mark(model, payload);
  }

  function mark(model, payload) {
    const focus = logic.focus(model, payload);
    const active = focus.range !== null;
    const touched = new Set(focus.events);
    view.svg.classed('has-highlight', active);
    view.events
      .classed('is-highlighted', (d) => active && touched.has(d.index))
      .classed('is-dimmed', (d) => active && !touched.has(d.index));
    view.band.classed('is-shown', active);
    if (active) {
      const low = Math.max(view.layout.left, Math.min(view.layout.right, position(focus.range[0])));
      const high = Math.max(view.layout.left, Math.min(view.layout.right, position(focus.range[1])));
      view.band.attr('x', low).attr('width', Math.max(high - low, 3));
      const first = view.events.filter((d) => touched.has(d.index)).node();
      if (first && typeof first.scrollIntoView === 'function') { first.scrollIntoView({block: 'nearest', inline: 'nearest'}); }
    }
    return {matched: touched.size};
  }

  // A new width lays the timeline out again; a change of height alone (the
  // drawing's own) does nothing.
  new ResizeObserver(() => {
    if (current === null || view === null) { return; }
    const width = measure();
    if (width > 0 && Math.max(metrics.minWidth, Math.round(width)) !== view.layout.width) { paint(); }
  }).observe(stage);

  window.natterPage.install({parse: logic.normalise, draw, clear, step});
})();
