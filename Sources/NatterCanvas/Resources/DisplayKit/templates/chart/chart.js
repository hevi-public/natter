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
// colour alone: a legend names every series, and a table view of the same
// numbers sits behind a button (three of the light palette's slots are under
// 3:1 on the surface, which makes that table obligatory, not optional).
//
// A step {series: name} highlights that series in the plot, the legend and
// the table and dims the rest; a step that names nothing, or something
// absent, clears it. It reports no error: only `render` does
// (canvas-page.js). No transition and no requestAnimationFrame: a hidden page
// gets none.
(() => {
  'use strict';
  const logic = globalThis.natterChartLogic;
  const stage = document.getElementById('stage');
  let view = null; // the selections of the chart on the page, for a step and the table toggle

  const WIDTH = 720;
  const HEIGHT = 380;
  const margin = {top: 12, right: 24, bottom: 46, left: 62};
  const plot = {width: WIDTH - margin.left - margin.right, height: HEIGHT - margin.top - margin.bottom};
  const MAX_DOTS = 40; // a line with more points than this draws no markers
  const MAX_TICKS = 12;

  function scales(model) {
    const y = d3.scaleLinear().domain(logic.yRange(model)).nice().range([plot.height, 0]);
    let x;
    if (model.kind === 'bar') {
      x = d3.scaleBand().domain(model.categories).range([0, plot.width]).paddingInner(0.25).paddingOuter(0.15);
    } else if (model.xKind === 'string') {
      x = d3.scalePoint().domain(model.categories).range([0, plot.width]).padding(0.5);
    } else {
      x = d3.scaleLinear().domain(logic.xRange(model)).nice().range([0, plot.width]);
    }
    return {x, y};
  }

  function drawAxes(g, model, {x, y}) {
    const xAxis = d3.axisBottom(x).tickSizeOuter(0);
    if (x.bandwidth || x.step) {
      // Categories: no more than MAX_TICKS labelled, each cut to fit its share of the axis.
      const every = Math.ceil(model.categories.length / MAX_TICKS);
      const shown = model.categories.filter((category, at) => at % every === 0);
      xAxis.tickValues(shown).tickFormat((value) => logic.tickLabel(value, plot.width / shown.length));
    } else {
      xAxis.ticks(8);
    }
    g.append('g').attr('class', 'axis x-axis').attr('transform', `translate(0,${plot.height})`).call(xAxis);

    const [low, high] = y.domain();
    const format = Math.max(Math.abs(low), Math.abs(high)) >= 10000 ? y.tickFormat(6, '~s') : y.tickFormat(6);
    const yAxis = d3.axisLeft(y).ticks(6).tickSize(-plot.width).tickFormat(format);
    g.append('g').attr('class', 'axis y-axis').call(yAxis);

    if (model.xLabel !== '') {
      g.append('text').attr('class', 'axis-title').attr('x', plot.width / 2).attr('y', plot.height + 38)
        .attr('text-anchor', 'middle').text(model.xLabel);
    }
    if (model.yLabel !== '') {
      g.append('text').attr('class', 'axis-title').attr('transform', 'rotate(-90)')
        .attr('x', -plot.height / 2).attr('y', -margin.left + 14).attr('text-anchor', 'middle').text(model.yLabel);
    }
  }

  // The tooltip text of one point: the name beside the value.
  const pointTitle = (one, x, y) => `${one.name} · ${typeof x === 'string' ? x : logic.formatValue(x)}: ${logic.formatValue(y)}`;

  function drawLine(g, one, model, {x, y}) {
    // A text axis puts every category on it; a series with no point at one leaves a gap.
    const values = model.xKind === 'string' ? new Map(one.points) : null;
    const data = values === null
      ? one.points
      : model.categories.map((category) => [category, values.has(category) ? values.get(category) : null]);
    const line = d3.line().defined((d) => d[1] !== null).x((d) => x(d[0])).y((d) => y(d[1]));
    g.append('path').attr('class', 'line').attr('d', line(data));
    if (one.points.length > MAX_DOTS) { return; }
    const dots = g.selectAll('g.dot').data(one.points).join('g').attr('class', 'dot')
      .attr('transform', (d) => `translate(${x(d[0])},${y(d[1])})`);
    dots.append('circle').attr('class', 'mark').attr('r', 4);
    dots.append('circle').attr('class', 'hit').attr('r', 12);
    dots.append('title').text((d) => pointTitle(one, d[0], d[1]));
  }

  function drawBars(g, one, at, model, {x, y}) {
    const lanes = d3.scaleBand().domain(model.series.map((s, i) => i)).range([0, x.bandwidth()]).padding(0.12);
    const thickness = Math.min(lanes.bandwidth(), 24);
    const left = (category) => x(category) + lanes(at) + (lanes.bandwidth() - thickness) / 2;
    const bars = g.selectAll('path.bar').data(one.points).join('path').attr('class', 'bar')
      .attr('d', (d) => logic.barPath(left(d[0]), thickness, y(0), y(d[1]), 4));
    bars.append('title').text((d) => pointTitle(one, d[0], d[1]));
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

  function draw(model) {
    stage.replaceChildren();
    const root = d3.select(stage);
    const bar = root.append('div').attr('class', 'toolbar');
    const legend = drawLegend(bar, model);
    const toggle = bar.append('button').attr('type', 'button').attr('class', 'toggle').attr('aria-pressed', 'false').text('Table');
    const plotBox = root.append('div').attr('class', 'plot');
    const scale = scales(model);
    const svg = plotBox.append('svg').attr('viewBox', `0 0 ${WIDTH} ${HEIGHT}`).attr('role', 'img')
      .attr('aria-label', `${model.kind} chart of ${model.series.length} series`);
    const g = svg.append('g').attr('transform', `translate(${margin.left},${margin.top})`);
    drawAxes(g, model, scale);
    const series = g.selectAll('g.series').data(model.series).join('g')
      .attr('class', (d) => `series s${d.slot}`)
      .attr('data-series', (d) => d.name);
    series.each(function (one, at) {
      const mine = d3.select(this);
      if (model.kind === 'bar') { drawBars(mine, one, at, model, scale); } else { drawLine(mine, one, model, scale); }
    });
    const table = drawTable(root, model);
    toggle.on('click', () => {
      const showing = plotBox.attr('hidden') === null;
      plotBox.attr('hidden', showing ? '' : null);
      table.table.attr('hidden', showing ? null : '');
      toggle.attr('aria-pressed', showing ? 'true' : 'false').text(showing ? 'Chart' : 'Table');
    });
    view = {root, series, legend, table};
    return {kind: model.kind, series: model.series.length, points: model.series.reduce((sum, one) => sum + one.points.length, 0)};
  }

  function clear() {
    view = null;
    stage.replaceChildren();
  }

  function step(model, payload) {
    const {series} = logic.focus(model, payload);
    const active = series !== null;
    const name = active ? model.series[series].name : null;
    view.root.classed('has-highlight', active);
    const mark = (selection, isMine) => selection
      .classed('is-highlighted', (d, i) => active && isMine(d, i))
      .classed('is-dimmed', (d, i) => active && !isMine(d, i));
    mark(view.series, (d) => d.name === name).filter('.is-highlighted').raise();
    mark(view.legend, (d) => d.name === name);
    mark(view.table.columns, (d) => d.name === name);
    mark(view.table.cells, (d) => d.name === name);
    return {matched: active ? 1 : 0};
  }

  window.natterPage.install({parse: logic.normalise, draw, clear, step});
})();
