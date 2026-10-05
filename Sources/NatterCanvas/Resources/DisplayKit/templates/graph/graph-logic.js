// The graph template's DOM-free half (ADR 0019 item 3, natter#215, 2026-10-03):
// checking the agent's data, the layered layout, and which elements a step
// highlights. No DOM, no d3, no timer: NatterCanvasTests loads this file into
// a bare JavaScriptCore context, and the page's graph.js draws what it
// returns.
//
// data: {"nodes": [{"id": string, "label"?: string, "group"?: string}],
//        "edges": [{"from": id, "to": id, "label"?: string}]}
// Edges are directed. The layout is layered: a node sits one layer below the
// deepest node with an edge into it, so a dependency graph reads top-down,
// callers above callees. A cycle is broken by drawing its back edge upward.
//
// Why not d3-force: a dependency graph is a hierarchy, a force layout of one
// is a hairball, and a layered layout is deterministic by construction (no
// random jiggle, no tick count) and exact to test. Nothing here depends on
// requestAnimationFrame, which a hidden page never gets.
(() => {
  'use strict';
  const {isObject, isString, isAbsent, oneLine, truncate, quote, textWidth, clamp, round1} =
    globalThis.natterCanvasLogic;

  // Keep in step with CanvasDataLimits (NatterProtocol); the agreement test
  // in NatterCompositionTests compares the two.
  const limits = Object.freeze({nodes: 200, edges: 800});
  const metrics = Object.freeze({
    nodeHeight: 30, cardHeight: 54, cardPadX: 18, captionSize: 11, minNodeWidth: 60, maxNodeWidth: 220, labelChars: 28, padX: 14,
    nodeGap: 28, dummyGap: 14, dummyWidth: 6, layerGap: 72, margin: 28, loopWidth: 26,
  });
  // The categorical slots theme.css defines; later groups share neutral slot 0.
  const slots = 8;
  // Long edges are routed through one dummy item per layer they cross. Past
  // this many, the longest edges are drawn directly instead.
  const maxDummies = 30000;

  const fail = (error) => ({ok: false, error});

  // ---- checking the data ----

  function normalise(data) {
    if (!isObject(data)) { return fail('data must be an object'); }
    if (!Array.isArray(data.nodes)) { return fail('data.nodes must be an array'); }
    if (data.nodes.length === 0) { return fail('data.nodes is empty'); }
    if (data.nodes.length > limits.nodes) {
      return fail(`data.nodes has ${data.nodes.length} entries; the limit is ${limits.nodes}`);
    }
    const index = new Map();
    const groups = [];
    const nodes = [];
    for (let i = 0; i < data.nodes.length; i++) {
      const raw = data.nodes[i];
      if (!isObject(raw)) { return fail(`nodes[${i}] must be an object`); }
      if (!isString(raw.id) || raw.id === '') { return fail(`nodes[${i}].id must be a non-empty string`); }
      if (index.has(raw.id)) { return fail(`nodes[${i}].id repeats ${quote(raw.id)}`); }
      if (!isAbsent(raw.label) && !isString(raw.label)) { return fail(`nodes[${i}].label must be a string`); }
      if (!isAbsent(raw.group) && !isString(raw.group)) { return fail(`nodes[${i}].group must be a string`); }
      const label = isString(raw.label) && oneLine(raw.label) !== '' ? oneLine(raw.label) : oneLine(raw.id) || raw.id;
      const group = isString(raw.group) && raw.group !== '' ? raw.group : null;
      if (group !== null && !groups.includes(group)) { groups.push(group); }
      index.set(raw.id, i);
      const position = group === null ? -1 : groups.indexOf(group);
      nodes.push({
        id: raw.id, label, group,
        // null: no group; 1 to 8: a categorical slot; 0: the neutral colour of every later group.
        slot: position < 0 ? null : position < slots ? position + 1 : 0,
        text: truncate(label, metrics.labelChars),
        // The group as a card's caption (natter#228), cut like a label.
        caption: group === null ? null : truncate(oneLine(group), metrics.labelChars),
      });
    }
    const edges = [];
    if (!isAbsent(data.edges)) {
      if (!Array.isArray(data.edges)) { return fail('data.edges must be an array'); }
      if (data.edges.length > limits.edges) {
        return fail(`data.edges has ${data.edges.length} entries; the limit is ${limits.edges}`);
      }
      for (let i = 0; i < data.edges.length; i++) {
        const raw = data.edges[i];
        if (!isObject(raw)) { return fail(`edges[${i}] must be an object`); }
        for (const end of ['from', 'to']) {
          if (!isString(raw[end])) { return fail(`edges[${i}].${end} must be a string`); }
          if (!index.has(raw[end])) { return fail(`edges[${i}].${end} ${quote(raw[end])} is not a node id`); }
        }
        if (!isAbsent(raw.label) && !isString(raw.label)) { return fail(`edges[${i}].label must be a string`); }
        const label = isString(raw.label) ? oneLine(raw.label) : '';
        edges.push({index: i, from: raw.from, to: raw.to, label, text: truncate(label, metrics.labelChars)});
      }
    }
    return {ok: true, model: {nodes, edges, groups}};
  }

  // node id -> position in model.nodes. A Map: an id may be any string, "__proto__" included.
  const indexOf = (model) => new Map(model.nodes.map((node, at) => [node.id, at]));

  // ---- layers ----

  // A node is as wide as its label, or its caption when it is drawn as a card.
  const nodeWidth = (node, cards) => clamp(
    Math.max(textWidth(node.text), cards && node.caption !== null ? textWidth(node.caption, metrics.captionSize) : 0)
      + 2 * (cards ? metrics.cardPadX : metrics.padX),
    metrics.minNodeWidth, metrics.maxNodeWidth);

  // Each distinct directed pair of different nodes, in first-seen order.
  function distinctPairs(model, index) {
    const seen = new Set();
    const pairs = [];
    const n = model.nodes.length;
    for (const edge of model.edges) {
      const u = index.get(edge.from);
      const v = index.get(edge.to);
      if (u !== v && !seen.has(u * n + v)) { seen.add(u * n + v); pairs.push([u, v]); }
    }
    return pairs;
  }

  // The pairs that close a cycle (depth-first, in input order): they are laid
  // out reversed so the rest is acyclic, and drawn upward.
  function backEdges(n, pairs) {
    const out = Array.from({length: n}, () => []);
    for (const [u, v] of pairs) { out[u].push(v); }
    const state = new Uint8Array(n); // 0 new, 1 on the stack, 2 finished
    const back = new Set();
    for (let root = 0; root < n; root++) {
      if (state[root] !== 0) { continue; }
      state[root] = 1;
      const stack = [[root, 0]];
      while (stack.length > 0) {
        const frame = stack[stack.length - 1];
        const [u, next] = frame;
        if (next === out[u].length) { state[u] = 2; stack.pop(); continue; }
        frame[1] += 1;
        const v = out[u][next];
        if (state[v] === 1) { back.add(u * n + v); } else if (state[v] === 0) { state[v] = 1; stack.push([v, 0]); }
      }
    }
    return back;
  }

  // Longest-path layering of an acyclic edge list: layer = 1 + the deepest predecessor.
  function longestPath(n, edges) {
    const succ = Array.from({length: n}, () => []);
    const indegree = new Array(n).fill(0);
    for (const [a, b] of edges) { succ[a].push(b); indegree[b] += 1; }
    const layer = new Array(n).fill(0);
    const queue = [];
    for (let i = 0; i < n; i++) { if (indegree[i] === 0) { queue.push(i); } }
    for (let head = 0; head < queue.length; head++) {
      const u = queue[head];
      for (const v of succ[u]) {
        layer[v] = Math.max(layer[v], layer[u] + 1);
        indegree[v] -= 1;
        if (indegree[v] === 0) { queue.push(v); }
      }
    }
    return layer;
  }

  // ---- the layered graph: real nodes plus one dummy per layer a long edge crosses ----

  function expand(model, layerOf, dag) {
    const n = model.nodes.length;
    const items = {layer: [], width: [], node: [], up: [], down: []};
    const add = (layer, width, node) => {
      items.layer.push(layer); items.width.push(width); items.node.push(node);
      items.up.push([]); items.down.push([]);
      return items.layer.length - 1;
    };
    model.nodes.forEach((node, i) => add(layerOf[i], nodeWidth(node, model.groups.length > 0), i));
    // Shortest edges first, so the budget runs out on the longest.
    const order = dag.map((pair, i) => i).sort((p, q) => {
      const [a, b] = dag[p]; const [c, d] = dag[q];
      return (layerOf[b] - layerOf[a]) - (layerOf[d] - layerOf[c]) || p - q;
    });
    const chains = new Map();
    let dummies = 0;
    for (const at of order) {
      const [a, b] = dag[at];
      const span = layerOf[b] - layerOf[a];
      if (dummies + span - 1 > maxDummies) { chains.set(a * n + b, {items: [a, b], direct: true}); continue; }
      dummies += span - 1;
      const chain = [a];
      for (let layer = layerOf[a] + 1; layer < layerOf[b]; layer++) { chain.push(add(layer, metrics.dummyWidth, -1)); }
      chain.push(b);
      for (let k = 0; k + 1 < chain.length; k++) { items.down[chain[k]].push(chain[k + 1]); items.up[chain[k + 1]].push(chain[k]); }
      chains.set(a * n + b, {items: chain, direct: false});
    }
    const layers = [];
    for (let i = 0; i < items.layer.length; i++) {
      while (layers.length <= items.layer[i]) { layers.push([]); }
      layers[items.layer[i]].push(i);
    }
    return {items, layers, chains};
  }

  // ---- ordering within layers: barycentre sweeps, keeping the fewest crossings seen ----

  function positions(layers, count) {
    const position = new Array(count);
    for (const layer of layers) { layer.forEach((item, at) => { position[item] = at; }); }
    return position;
  }

  // Crossings between each pair of adjacent layers, by counting inversions
  // with a Fenwick tree: O(edges log nodes) per layer pair.
  function countCrossings(layers, down, position) {
    let total = 0;
    for (let k = 0; k + 1 < layers.length; k++) {
      const pairs = [];
      for (const item of layers[k]) { for (const next of down[item]) { pairs.push([position[item], position[next]]); } }
      pairs.sort((p, q) => p[0] - q[0] || p[1] - q[1]);
      const size = layers[k + 1].length;
      const tree = new Int32Array(size + 1);
      let seen = 0;
      for (const [, bottom] of pairs) {
        let notAfter = 0;
        for (let at = bottom + 1; at > 0; at -= at & -at) { notAfter += tree[at]; }
        total += seen - notAfter;
        for (let at = bottom + 1; at <= size; at += at & -at) { tree[at] += 1; }
        seen += 1;
      }
    }
    return total;
  }

  function sweep(layers, neighbours, position, from, to, step) {
    for (let k = from; k !== to; k += step) {
      const keyed = layers[k].map((item, at) => {
        const near = neighbours[item];
        const key = near.length === 0 ? at : near.reduce((sum, other) => sum + position[other], 0) / near.length;
        return {item, at, key};
      });
      keyed.sort((p, q) => p.key - q.key || p.at - q.at);
      layers[k] = keyed.map((entry) => entry.item);
      layers[k].forEach((item, at) => { position[item] = at; });
    }
  }

  function orderLayers(graph) {
    const {items, layers} = graph;
    const count = items.layer.length;
    const position = positions(layers, count);
    const sweeps = count <= 300 ? 24 : count <= 3000 ? 10 : count <= 20000 ? 4 : 2;
    let best = layers.map((layer) => layer.slice());
    let fewest = countCrossings(layers, items.down, position);
    for (let round = 0; round < sweeps && fewest > 0; round++) {
      sweep(layers, items.up, position, 1, layers.length, 1);
      sweep(layers, items.down, position, layers.length - 2, -1, -1);
      const crossings = countCrossings(layers, items.down, position);
      if (crossings < fewest) { fewest = crossings; best = layers.map((layer) => layer.slice()); }
    }
    graph.layers = best;
    graph.crossings = fewest;
  }

  // ---- coordinates ----

  // Least-squares placement of one layer: minimise sum of weight * (x - desired)^2
  // while keeping x[i + 1] - x[i] >= gap[i]. Substituting y = x - offset turns
  // the gaps into "y never decreases", which pooling adjacent violators solves exactly.
  function place(desired, weight, gap) {
    const offset = [0];
    for (let i = 1; i < desired.length; i++) { offset.push(offset[i - 1] + gap[i - 1]); }
    const blocks = [];
    for (let i = 0; i < desired.length; i++) {
      blocks.push({weight: weight[i], sum: weight[i] * (desired[i] - offset[i]), count: 1});
      while (blocks.length > 1) {
        const last = blocks[blocks.length - 1];
        const before = blocks[blocks.length - 2];
        if (before.sum / before.weight <= last.sum / last.weight) { break; }
        before.weight += last.weight; before.sum += last.sum; before.count += last.count;
        blocks.pop();
      }
    }
    const x = [];
    for (const block of blocks) {
      for (let c = 0; c < block.count; c++) { x.push(block.sum / block.weight + offset[x.length]); }
    }
    return x;
  }

  function assignX(graph) {
    const {items, layers} = graph;
    const x = new Array(items.layer.length).fill(0);
    const gaps = (layer) => layer.slice(1).map((item, at) => {
      const dummy = items.node[item] < 0 || items.node[layer[at]] < 0;
      return (items.width[item] + items.width[layer[at]]) / 2 + (dummy ? metrics.dummyGap : metrics.nodeGap);
    });
    const weights = (layer) => layer.map((item) => (items.node[item] < 0 ? 2 : 1));
    const settle = (k, desire) => {
      const layer = layers[k];
      place(layer.map(desire), weights(layer), gaps(layer)).forEach((value, at) => { x[layer[at]] = value; });
    };
    // Each item moves toward the mean x of its neighbours in the layer above
    // (or below), as far as its layer neighbours allow.
    const towards = (neighbours) => (item) => {
      const near = neighbours[item];
      return near.length === 0 ? x[item] : near.reduce((sum, other) => sum + x[other], 0) / near.length;
    };
    for (let k = 0; k < layers.length; k++) { settle(k, () => 0); }
    for (let round = 0; round < 8; round++) {
      for (let k = 1; k < layers.length; k++) { settle(k, towards(items.up)); }
      for (let k = layers.length - 2; k >= 0; k--) { settle(k, towards(items.down)); }
    }
    graph.x = x;
  }

  // ---- ports: where each edge meets its node ----

  // Edges that share a side of a node are spread along it, in the order of the
  // neighbour they come from or go to, so arrowheads do not pile into one
  // point. Returns, per chain, the x offset from the node centre at each end.
  function spreadPorts(graph, count) {
    const {items, chains, x} = graph;
    const sides = {out: Array.from({length: count}, () => []), into: Array.from({length: count}, () => [])};
    let at = 0;
    for (const [key, chain] of chains) {
      const first = chain.items[0];
      const last = chain.items[chain.items.length - 1];
      sides.out[first].push({key, order: at, beside: x[chain.items[1]]});
      sides.into[last].push({key, order: at, beside: x[chain.items[chain.items.length - 2]]});
      at += 1;
    }
    const offsets = new Map();
    for (const side of ['out', 'into']) {
      for (let node = 0; node < count; node++) {
        const ends = sides[side][node].sort((p, q) => p.beside - q.beside || p.order - q.order);
        const spacing = ends.length < 2 ? 0 : Math.min(16, (items.width[node] - 20) / (ends.length - 1));
        ends.forEach((end, i) => offsets.set(`${side}:${end.key}`, (i - (ends.length - 1) / 2) * spacing));
      }
    }
    return offsets;
  }

  // ---- the result ----

  function layout(model) {
    const n = model.nodes.length;
    const index = indexOf(model);
    const pairs = distinctPairs(model, index);
    const back = backEdges(n, pairs);
    const dag = [];
    const seen = new Set();
    for (const [u, v] of pairs) {
      const [a, b] = back.has(u * n + v) ? [v, u] : [u, v];
      if (!seen.has(a * n + b)) { seen.add(a * n + b); dag.push([a, b]); }
    }
    const layerOf = longestPath(n, dag);
    const graph = expand(model, layerOf, dag);
    orderLayers(graph);
    assignX(graph);

    const {items, layers, x, chains} = graph;
    // A graph with groups draws its nodes as cards, the group's name above the
    // label (natter#228): taller, with the gap between layers kept.
    const h = model.groups.length > 0 ? metrics.cardHeight : metrics.nodeHeight;
    const rowY = (k) => metrics.margin + h / 2 + k * (metrics.layerGap + h - metrics.nodeHeight);
    let left = Infinity; let right = -Infinity;
    for (let i = 0; i < items.layer.length; i++) {
      left = Math.min(left, x[i] - items.width[i] / 2); right = Math.max(right, x[i] + items.width[i] / 2);
    }
    const shift = metrics.margin - left;
    const at = (item) => [round1(x[item] + shift), round1(rowY(items.layer[item]))];
    const hasLoop = model.edges.some((edge) => edge.from === edge.to);
    const ports = spreadPorts(graph, n);

    const nodes = model.nodes.map((node, i) => {
      const [cx, cy] = at(i);
      return {id: node.id, x: cx, y: cy, w: items.width[i], h, layer: items.layer[i], order: layers[items.layer[i]].indexOf(i)};
    });
    const routes = model.edges.map((edge) => {
      const u = index.get(edge.from);
      const v = index.get(edge.to);
      if (u === v) { return {index: edge.index, self: true, points: [], labelAt: null}; }
      const reversed = back.has(u * n + v);
      const key = (reversed ? v : u) * n + (reversed ? u : v);
      const chain = chains.get(key);
      const points = chain.items.map(at);
      const first = points[0]; const last = points[points.length - 1];
      first[0] = round1(first[0] + ports.get(`out:${key}`));
      first[1] = round1(first[1] + h / 2);
      last[0] = round1(last[0] + ports.get(`into:${key}`));
      last[1] = round1(last[1] - h / 2);
      if (reversed) { points.reverse(); }
      const mid = points.length === 2
        ? [round1((points[0][0] + points[1][0]) / 2), round1((points[0][1] + points[1][1]) / 2)]
        : points[Math.floor(points.length / 2)];
      return {index: edge.index, self: false, reversed, direct: chain.direct, points, labelAt: mid};
    });
    return {
      width: round1(right + shift + metrics.margin + (hasLoop ? metrics.loopWidth : 0)),
      height: round1(rowY(layers.length - 1) + h / 2 + metrics.margin),
      layers: layers.length, crossings: graph.crossings, nodes, edges: routes,
    };
  }

  // The path of a self-loop on `node` (a laid-out node): a small arc on its right.
  function loopPath(node) {
    const x = node.x + node.w / 2;
    const w = metrics.loopWidth;
    return `M${round1(x)},${round1(node.y - 6)}C${round1(x + w)},${round1(node.y - 22)} ${round1(x + w)},${round1(node.y + 22)} ${round1(x)},${round1(node.y + 6)}`;
  }

  // ---- steps ----

  // What a step {node: id} highlights: the node, its neighbours (shown, not
  // emphasised) and the edges that touch it. Anything else, an unknown id
  // included, highlights nothing, which is how a step clears the highlight.
  function focus(model, id) {
    const none = {node: null, near: [], edges: []};
    if (!isString(id) || !indexOf(model).has(id)) { return none; }
    const near = new Set();
    const edges = [];
    for (const edge of model.edges) {
      if (edge.from !== id && edge.to !== id) { continue; }
      edges.push(edge.index);
      near.add(edge.from === id ? edge.to : edge.from);
    }
    near.delete(id);
    return {node: id, near: model.nodes.filter((node) => near.has(node.id)).map((node) => node.id), edges};
  }

  // The `id` of a step payload, or null when the payload names none.
  const stepNode = (payload) => (isObject(payload) && isString(payload.node) ? payload.node : null);

  globalThis.natterGraphLogic = Object.freeze({limits, metrics, normalise, layout, loopPath, focus, stepNode});
})();
