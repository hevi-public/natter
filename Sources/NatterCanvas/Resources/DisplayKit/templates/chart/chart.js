// The chart template's page half (ADR 0019 item 3, natter#215, 2026-10-03):
// draws what chart-logic.js checked, with d3's scales and axes.
//
// Agent data reaches the page as text and attributes only: d3's .text() and
// .attr(), never .html() and never markup assembled from strings. Colour comes
// from theme.css's variables: a series takes the categorical slot of its
// position (.s1 to .s8), so a series keeps its colour whatever else is shown.
//
// Marks follow the dataviz method: lines 2 px, markers 8 px with a 2 px ring
// in the surface colour, bars at most 24 px thick with a 4 px rounded data end
// and a square baseline, hairline solid gridlines. Identity never rests on
// colour alone: a legend names every series, two to four lines that end apart
// are also labelled at their ends, and a table view of the same numbers sits
// behind a button (three of the light palette's slots are under 3:1 on the
// surface, which makes that table obligatory, not optional).
//
// The chart is drawn at the stage's own width in CSS pixels, so its text is
// set at its own size rather than scaled with the window, and it is drawn
// again when the stage's width changes (natter#228). A hover readout (a
// crosshair snapped to the nearest x, and every series' value there) is on
// the pointer and, with the plot focused, on the arrow keys; it only repeats
// what the table holds.
//
// A step {series: name} highlights that series in the plot, the legend and
// the table and dims the rest; a step that names nothing, or something
// absent, clears it. It reports no error: only `render` does
// (canvas-page.js). No transition and no requestAnimationFrame: a hidden page
// gets none; a ResizeObserver callback is not a frame callback and only
// redraws what is already there.
(() => {
  'use strict';
  const logic = globalThis.natterChartLogic;
  const {textWidth, truncate} = globalThis.natterCanvasLogic;
  const stage = document.getElementById('stage');
  // What a redraw needs: the model, the last step and whether the table is
  // showing. Null before the first render and after a failed one.
  let current = null;
  let view = null; // the selections of the chart on the page, for a step

  const MAX_DOTS = 40; // a line with more points than this draws no markers
  const MAX_TICKS = 12;
  const LABEL_CHARS = 18; // an end label longer than this is cut; the legend has it whole
  const LABEL_SIZE = 12;

  // The plot's frame for a stage `width` wide: the y scale first (it decides
  // where lines end), then the end labels (they decide the right margin), then
  // the x scale.
  function layout(model, width) {
    const size = logic.frame(width);
    const margin = {top: 12, right: 16, bottom: model.xLabel === '' ? 30 : 52, left: model.yLabel === '' ? 48 : 68};
    const height = size.height - margin.top - margin.bottom;
    const y = d3.scaleLinear().domain(logic.yRange(model)).nice().range([height, 0]);
    const labels = model.kind === 'line' ? logic.endLabels(model.series.map((one, index) => ({index, y: y(lastPoint(model, one)[1])}))) : [];
    const texts = labels.map((label) => truncate(model.series[label.index].name, LABEL_CHARS));
    if (texts.length > 0) { margin.right = 14 + Math.max(...texts.map((text) => textWidth(text, LABEL_SIZE))); }
    const plotWidth = Math.max(size.width - margin.left - margin.right, 80);
    let x;
    if (model.kind === 'bar') {
      x = d3.scaleBand().domain(model.categories).range([0, plotWidth]).paddingInner(0.25).paddingOuter(0.15);
    } else if (model.xKind === 'string') {
      x = d3.scalePoint().domain(model.categories).range([0, plotWidth]).padding(0.5);
    } else {
      x = d3.scaleLinear().domain(logic.xRange(model)).nice().range([0, plotWidth]);
    }
    return {size, margin, plot: {width: plotWidth, height}, x, y, labels: labels.map((label, at) => ({...label, text: texts[at]}))};
  }

  // A series' last point along the x axis: the last category it has, or its largest x.
  function lastPoint(model, one) {
    if (model.xKind !== 'string') { return one.points[one.points.length - 1]; }
    const order = new Map(model.categories.map((category, at) => [category, at]));
    return one.points.reduce((last, point) => (order.get(point[0]) > order.get(last[0]) ? point : last));
  }

  // Where the readout stops for each x, in xs order: a category's centre or the x itself.
  const centre = (x, value) => (x.bandwidth ? x(value) + x.bandwidth() / 2 : x(value));

  function drawAxes(g, model, {x, y, plot, margin}) {
    const xAxis = d3.axisBottom(x).tickSizeOuter(0).tickPadding(8);
    if (x.bandwidth || x.step) {
      // Categories: no more than MAX_TICKS labelled, each cut to fit its share of the axis.
      const every = Math.ceil(model.categories.length / MAX_TICKS);
      const shown = model.categories.filter((category, at) => at % every === 0);
      xAxis.tickSize(0).tickValues(shown).tickFormat((value) => logic.tickLabel(value, plot.width / shown.length));
    } else {
      xAxis.ticks(Math.max(2, Math.min(8, Math.floor(plot.width / 90))));
    }
    g.append('g').attr('class', 'axis x-axis').attr('transform', `translate(0,${plot.height})`).call(xAxis);

    const [low, high] = y.domain();
    const ticks = Math.max(3, Math.min(6, Math.floor(plot.height / 48)));
    const format = Math.max(Math.abs(low), Math.abs(high)) >= 10000 ? y.tickFormat(ticks, '~s') : y.tickFormat(ticks);
    const yAxis = d3.axisLeft(y).ticks(ticks).tickSize(-plot.width).tickPadding(8).tickFormat(format);
    g.append('g').attr('class', 'axis y-axis').call(yAxis);

    if (model.xLabel !== '') {
      g.append('text').attr('class', 'axis-title').attr('x', plot.width / 2).attr('y', plot.height + 42)
        .attr('text-anchor', 'middle').text(model.xLabel);
    }
    if (model.yLabel !== '') {
      g.append('text').attr('class', 'axis-title').attr('transform', 'rotate(-90)')
        .attr('x', -plot.height / 2).attr('y', -margin.left + 16).attr('text-anchor', 'middle').text(model.yLabel);
    }
  }

  function drawLine(g, one, model, {x, y}) {
    // A text axis puts every category on it; a series with no point at one leaves a gap.
    const values = model.xKind === 'string' ? new Map(one.points) : null;
    const data = values === null
      ? one.points
      : model.categories.map((category) => [category, values.has(category) ? values.get(category) : null]);
    const line = d3.line().defined((d) => d[1] !== null).x((d) => x(d[0])).y((d) => y(d[1]));
    g.append('path').attr('class', 'line').attr('d', line(data));
    if (one.points.length > MAX_DOTS) { return; }
    g.selectAll('g.dot').data(one.points).join('g').attr('class', 'dot')
      .attr('transform', (d) => `translate(${x(d[0])},${y(d[1])})`)
      .append('circle').attr('class', 'mark').attr('r', 4);
  }

  function drawBars(g, one, at, model, {x, y}) {
    const lanes = d3.scaleBand().domain(model.series.map((s, i) => i)).range([0, x.bandwidth()]).padding(0.12);
    const thickness = Math.min(lanes.bandwidth(), 24);
    const left = (category) => x(category) + lanes(at) + (lanes.bandwidth() - thickness) / 2;
    g.selectAll('path.bar').data(one.points).join('path').attr('class', 'bar')
      .attr('d', (d) => logic.barPath(left(d[0]), thickness, y(0), y(d[1]), 4));
  }

  // The series' names at their lines' ends, in text ink beside a short key of
  // the series colour: identity without matching colours to the legend.
  function drawEndLabels(g, model, frame) {
    const right = frame.plot.width;
    return g.append('g').attr('class', 'end-labels').selectAll('g').data(frame.labels).join('g')
      .attr('class', (d) => `end-label s${model.series[d.index].slot}`)
      .attr('data-series', (d) => model.series[d.index].name)
      .attr('transform', (d) => `translate(${right + 6},${d.y})`)
      .call((label) => {
        label.append('text').attr('x', 4).attr('dy', '0.35em').text((d) => d.text);
      });
  }

  function drawLegend(bar, model) {
    const items = bar.append('ul').attr('class', 'legend').selectAll('li').data(model.series).join('li')
      .attr('class', (d) => `s${d.slot}`)
      .attr('data-series', (d) => d.name);
    items.append('span').attr('class', model.kind === 'bar' ? 'key bar-key' : 'key line-key');
    items.append('span').text((d) => d.name);
    return items;
  }

  // The same numbers as text: the way to read an exact value, and the
  // relief for the palette's slots that are weak on a light surface.
  function drawTable(root, model) {
    const table = root.append('table').attr('class', 'table').attr('hidden', '');
    const head = table.append('thead').append('tr');
    head.append('th').attr('scope', 'col').text(model.xLabel === '' ? 'x' : model.xLabel);
    const columns = head.selectAll('th.col').data(model.series).join('th').attr('class', 'col')
      .attr('scope', 'col').attr('data-series', (d) => d.name).text((d) => d.name);
    const rows = table.append('tbody').selectAll('tr').data(logic.rows(model)).join('tr');
    rows.append('th').attr('scope', 'row').text((d) => d.x);
    const cells = rows.selectAll('td').data((d) => d.cells.map((cell, at) => ({cell, name: model.series[at].name})))
      .join('td').attr('data-series', (d) => d.name).text((d) => d.cell);
    return {table, columns, cells};
  }

  // The hover readout: a crosshair (a wash over the category, for bars), a
  // ring on each line at that x, and a card listing every series' value
  // there, value first. Built once per drawing, filled on hover with
  // textContent only.
  function drawReadout(plotBox, svg, g, model, frame) {
    const {x, y, plot, margin, size} = frame;
    const table = logic.rows(model);
    const positions = logic.xs(model).map((value) => centre(x, value));
    const guide = x.bandwidth
      ? g.insert('rect', ':first-child').attr('class', 'guide guide-band').attr('y', 0).attr('height', plot.height)
        .attr('width', x.bandwidth())
      : g.append('line').attr('class', 'guide guide-line').attr('y1', 0).attr('y2', plot.height);
    guide.attr('visibility', 'hidden');
    const rings = model.kind === 'line'
      ? g.append('g').attr('class', 'rings').selectAll('circle').data(model.series).join('circle')
        .attr('class', (d) => `ring s${d.slot}`).attr('r', 5).attr('visibility', 'hidden')
      : null;

    const card = plotBox.append('div').attr('class', 'readout').attr('hidden', '').attr('aria-hidden', 'true');
    const heading = card.append('div').attr('class', 'readout-x');
    const lines = card.selectAll('div.readout-row').data(model.series).join('div')
      .attr('class', (d) => `readout-row s${d.slot}`).attr('data-series', (d) => d.name);
    lines.append('span').attr('class', model.kind === 'bar' ? 'key bar-key' : 'key line-key');
    const values = lines.append('span').attr('class', 'value');
    lines.append('span').attr('class', 'name').text((d) => d.name);

    const hit = g.append('rect').attr('class', 'hit-area').attr('width', plot.width).attr('height', plot.height);
    let shown = -1;

    const show = (at) => {
      if (at < 0 || at >= positions.length) { hide(); return; }
      shown = at;
      const px = positions[at];
      if (x.bandwidth) { guide.attr('x', x(logic.xs(model)[at])); } else { guide.attr('x1', px).attr('x2', px); }
      guide.attr('visibility', 'visible');
      const row = table[at];
      heading.text(row.x);
      values.text((d, i) => (row.cells[i] === '' ? '–' : row.cells[i]));
      lines.classed('is-empty', (d, i) => row.cells[i] === '');
      if (rings !== null) {
        rings.each(function (one, i) {
          const value = row.cells[i] === '' ? null : Number(row.cells[i]);
          d3.select(this).attr('visibility', value === null ? 'hidden' : 'visible')
            .attr('cx', px).attr('cy', value === null ? 0 : y(value));
        });
      }
      card.attr('hidden', null);
      // Beside the crosshair, on whichever side has room.
      const node = card.node();
      const cardWidth = node.offsetWidth;
      const anchor = margin.left + px;
      const left = anchor + 14 + cardWidth <= size.width ? anchor + 14 : Math.max(0, anchor - 14 - cardWidth);
      card.style('left', `${left}px`).style('top', `${margin.top}px`);
    };
    const hide = () => {
      shown = -1;
      guide.attr('visibility', 'hidden');
      if (rings !== null) { rings.attr('visibility', 'hidden'); }
      card.attr('hidden', '');
    };

    hit.on('pointermove', (event) => show(logic.nearest(positions, d3.pointer(event, g.node())[0])));
    hit.on('pointerleave', hide);
    svg.attr('tabindex', 0)
      .on('focus', () => show(shown < 0 ? 0 : shown))
      .on('blur', hide)
      .on('keydown', (event) => {
        const moves = {ArrowLeft: -1, ArrowRight: 1, Home: -Infinity, End: Infinity};
        if (event.key === 'Escape') { hide(); return; }
        if (!(event.key in moves)) { return; }
        event.preventDefault();
        const to = Math.min(positions.length - 1, Math.max(0, (shown < 0 ? 0 : shown) + moves[event.key]));
        show(Number.isFinite(to) ? to : 0);
      });
  }

  // The plot box's content width: what the chart is drawn to fill.
  const measure = (box) => box.clientWidth;

  function paint() {
    const {model, table} = current;
    stage.replaceChildren();
    const root = d3.select(stage);
    const bar = root.append('div').attr('class', 'toolbar');
    const legend = drawLegend(bar, model);
    const toggle = bar.append('button').attr('type', 'button').attr('class', 'toggle').attr('aria-pressed', 'false').text('Table');
    const plotBox = root.append('div').attr('class', 'plot');
    const frame = layout(model, measure(plotBox.node()));
    const svg = plotBox.append('svg').attr('width', frame.size.width).attr('height', frame.size.height)
      .attr('viewBox', `0 0 ${frame.size.width} ${frame.size.height}`).attr('role', 'img')
      .attr('aria-label', `${model.kind} chart of ${model.series.length} series`);
    const g = svg.append('g').attr('transform', `translate(${frame.margin.left},${frame.margin.top})`);
    drawAxes(g, model, frame);
    const series = g.selectAll('g.series').data(model.series).join('g')
      .attr('class', (d) => `series s${d.slot}`)
      .attr('data-series', (d) => d.name);
    series.each(function (one, at) {
      const mine = d3.select(this);
      if (model.kind === 'bar') { drawBars(mine, one, at, model, frame); } else { drawLine(mine, one, model, frame); }
    });
    const labels = drawEndLabels(g, model, frame);
    drawReadout(plotBox, svg, g, model, frame);
    const tableView = drawTable(root, model);
    const showTable = (showing) => {
      current.table = showing;
      plotBox.attr('hidden', showing ? '' : null);
      tableView.table.attr('hidden', showing ? null : '');
      toggle.attr('aria-pressed', showing ? 'true' : 'false').text(showing ? 'Chart' : 'Table');
    };
    toggle.on('click', () => showTable(!current.table));
    if (table) { showTable(true); }
    view = {root, series, legend, labels, table: tableView, width: frame.size.width, box: plotBox.node()};
    if (current.payload !== null) { mark(model, current.payload); }
  }

  function draw(model) {
    current = {model, payload: null, table: false};
    paint();
    return {kind: model.kind, series: model.series.length, points: model.series.reduce((sum, one) => sum + one.points.length, 0)};
  }

  function clear() {
    current = null;
    view = null;
    stage.replaceChildren();
  }

  function mark(model, payload) {
    const {series} = logic.focus(model, payload);
    const active = series !== null;
    const name = active ? model.series[series].name : null;
    view.root.classed('has-highlight', active);
    const classify = (selection, isMine) => selection
      .classed('is-highlighted', (d, i) => active && isMine(d, i))
      .classed('is-dimmed', (d, i) => active && !isMine(d, i));
    classify(view.series, (d) => d.name === name).filter('.is-highlighted').raise();
    classify(view.legend, (d) => d.name === name);
    classify(view.labels, (d) => model.series[d.index].name === name);
    classify(view.table.columns, (d) => d.name === name);
    classify(view.table.cells, (d) => d.name === name);
    return {matched: active ? 1 : 0};
  }

  function step(model, payload) {
    current.payload = payload;
    return mark(model, payload);
  }

  // A new width draws the chart again at that width, with its step and its
  // table state; a change of height alone (the drawing's own) does nothing.
  new ResizeObserver(() => {
    if (current === null || view === null) { return; }
    const width = logic.frame(measure(view.box)).width;
    if (view.box.isConnected && measure(view.box) > 0 && width !== view.width) { paint(); }
  }).observe(stage);

  window.natterPage.install({parse: logic.normalise, draw, clear, step});
})();
