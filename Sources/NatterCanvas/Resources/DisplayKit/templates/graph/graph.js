// The graph template's page half (ADR 0019 item 3, natter#215, 2026-10-03):
// draws what graph-logic.js lays out, and marks what a step highlights.
//
// Agent data reaches the page as text and attributes only: d3's .text() and
// .attr(), never .html() and never markup assembled from strings. Colour comes
// from theme.css's variables; the CSP (no inline script, no inline handler)
// is the line behind this one.
//
// A step {node: id} highlights that node and the edges that touch it, keeps
// its neighbours visible and dims the rest; a step that names nothing, or
// something absent, clears the highlight. It reports no error: only `render`
// does (canvas-page.js). No transition and no requestAnimationFrame: a
// hidden page gets none.
(() => {
  'use strict';
  const logic = globalThis.natterGraphLogic;
  const stage = document.getElementById('stage');
  let view = null; // the selections of the graph on the page, for a step

  const tooltip = (node) => {
    const extra = node.label !== node.id ? ` (${node.id})` : '';
    return node.label + extra + (node.group === null ? '' : ` · ${node.group}`);
  };

  const slotClass = (slot) => (slot === null ? '' : ` s${slot}`);

  // One swatch per group, the first eight in their own colour; any later
  // groups are drawn neutral and named together.
  function drawLegend(model) {
    if (model.groups.length === 0) { return; }
    const shown = model.groups.slice(0, 8).map((name, at) => ({name, slot: at + 1}));
    if (model.groups.length > 8) { shown.push({name: `${model.groups.length - 8} more groups`, slot: 0}); }
    const items = d3.select(stage).append('ul').attr('class', 'legend').selectAll('li').data(shown).join('li');
    items.append('span').attr('class', (d) => `swatch s${d.slot}`);
    items.append('span').text((d) => d.name);
  }

  function drawMarkers(svg) {
    const defs = svg.append('defs');
    for (const [id, cls] of [['natter-arrow', 'arrow'], ['natter-arrow-hot', 'arrow is-hot']]) {
      defs.append('marker')
        .attr('id', id).attr('viewBox', '0 0 10 10').attr('refX', 9).attr('refY', 5)
        .attr('markerWidth', 9).attr('markerHeight', 9).attr('markerUnits', 'userSpaceOnUse').attr('orient', 'auto')
        .append('path').attr('d', 'M0,0L10,5L0,10z').attr('class', cls);
    }
  }

  function drawEdges(svg, edges, nodesByID) {
    const bump = d3.line().curve(d3.curveBumpY);
    const smooth = d3.line().curve(d3.curveMonotoneY);
    const group = svg.append('g').attr('class', 'edges').selectAll('g').data(edges).join('g')
      .attr('class', 'edge')
      .attr('data-edge', (d) => d.index);
    group.append('path')
      .attr('d', (d) => {
        if (d.self) { return logic.loopPath(nodesByID.get(d.from)); }
        return (d.points.length === 2 ? bump : smooth)(d.points);
      })
      .attr('marker-end', 'url(#natter-arrow)');
    group.filter((d) => d.text !== '' && !d.self)
      .append('text').attr('x', (d) => d.labelAt[0]).attr('y', (d) => d.labelAt[1]).text((d) => d.text);
    group.append('title').text((d) => `${d.from} → ${d.to}` + (d.label === '' ? '' : `: ${d.label}`));
    return group;
  }

  function drawNodes(svg, nodes) {
    const group = svg.append('g').attr('class', 'nodes').selectAll('g').data(nodes).join('g')
      .attr('class', (d) => 'node' + slotClass(d.slot))
      .attr('data-node-id', (d) => d.id)
      .attr('transform', (d) => `translate(${d.x},${d.y})`);
    group.append('rect')
      .attr('x', (d) => -d.w / 2).attr('y', (d) => -d.h / 2).attr('width', (d) => d.w).attr('height', (d) => d.h)
      .attr('rx', 6);
    group.append('text').attr('text-anchor', 'middle').attr('dominant-baseline', 'central').text((d) => d.text);
    group.append('title').text(tooltip);
    return group;
  }

  function draw(model) {
    const layout = logic.layout(model);
    const nodes = layout.nodes.map((placed, at) => ({...model.nodes[at], ...placed}));
    const edges = layout.edges.map((route) => ({...model.edges[route.index], ...route}));
    const nodesByID = new Map(nodes.map((node) => [node.id, node]));

    stage.replaceChildren();
    drawLegend(model);
    const svg = d3.select(stage).append('svg')
      .attr('viewBox', `0 0 ${layout.width} ${layout.height}`)
      .attr('role', 'img')
      .attr('aria-label', `Graph of ${nodes.length} nodes and ${edges.length} edges`)
      .style('--natter-width', layout.width);
    drawMarkers(svg);
    view = {svg, edges: drawEdges(svg, edges, nodesByID), nodes: drawNodes(svg, nodes)};
    return {nodes: nodes.length, edges: edges.length, layers: layout.layers, crossings: layout.crossings};
  }

  function clear() {
    view = null;
    stage.replaceChildren();
  }

  function step(model, payload) {
    const focus = logic.focus(model, logic.stepNode(payload));
    const active = focus.node !== null;
    const near = new Set(focus.near);
    const touched = new Set(focus.edges);
    view.svg.classed('has-highlight', active);
    view.nodes
      .classed('is-highlighted', (d) => d.id === focus.node)
      .classed('is-near', (d) => near.has(d.id))
      .classed('is-dimmed', (d) => active && d.id !== focus.node && !near.has(d.id));
    view.edges
      .classed('is-highlighted', (d) => touched.has(d.index))
      .classed('is-dimmed', (d) => active && !touched.has(d.index))
      .select('path')
      .attr('marker-end', (d) => (touched.has(d.index) ? 'url(#natter-arrow-hot)' : 'url(#natter-arrow)'));
    if (active) {
      const focused = view.nodes.filter((d) => d.id === focus.node).node();
      if (focused && typeof focused.scrollIntoView === 'function') { focused.scrollIntoView({block: 'nearest', inline: 'nearest'}); }
    }
    return {matched: active ? 1 : 0};
  }

  window.natterPage.install({parse: logic.normalise, draw, clear, step});
})();
