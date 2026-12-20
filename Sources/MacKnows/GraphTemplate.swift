// The graph page: a self-contained canvas renderer. "/*DATA*/null" is replaced with the graph JSON.
let graphTemplate = #"""
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>What your Mac knows: graph</title>
<style>
  :root {
    --surface-1: #191919; --surface-2: #222; --border: #333;
    --text-primary: #efefef; --text-secondary: #9c9c9c;
  }
  * { box-sizing: border-box; }
  html, body { margin: 0; height: 100%; background: var(--surface-1); color: var(--text-primary);
    font: 13px/1.4 -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif; overflow: hidden; }
  canvas { display: block; cursor: grab; }
  canvas.dragging { cursor: grabbing; }
  header { position: absolute; top: 16px; left: 20px; right: 280px; pointer-events: none; }
  header h1 { margin: 0; font-size: 20px; font-weight: 600; }
  header p { margin: 4px 0 0; color: var(--text-secondary); }
  .controls { position: absolute; top: 16px; right: 20px; display: flex; gap: 8px; align-items: center; }
  .controls input { background: var(--surface-2); border: 1px solid var(--border); color: var(--text-primary);
    border-radius: 8px; padding: 6px 10px; width: 220px; font: inherit; }
  .legend { position: absolute; bottom: 16px; left: 20px; background: rgba(34,34,34,.9); border: 1px solid var(--border);
    border-radius: 12px; padding: 10px 12px; display: grid; gap: 4px; }
  .legend label { display: flex; align-items: center; gap: 8px; cursor: pointer; user-select: none; }
  .legend input { margin: 0; }
  .legend .sw { width: 10px; height: 10px; border-radius: 50%; }
  .legend .n { color: var(--text-secondary); margin-left: auto; padding-left: 12px; font-variant-numeric: tabular-nums; }
  .legend .off { opacity: .4; }
  .tip { position: absolute; pointer-events: none; background: var(--surface-2); border: 1px solid var(--border);
    border-radius: 8px; padding: 6px 10px; display: none; max-width: 280px; box-shadow: 0 4px 16px rgba(0,0,0,.5); }
  .tip b { display: block; }
  .tip span { color: var(--text-secondary); }
  aside { position: absolute; top: 60px; right: 20px; bottom: 16px; width: 340px; background: rgba(34,34,34,.96);
    border: 1px solid var(--border); border-radius: 12px; padding: 16px; overflow: auto; display: none; }
  aside h2 { margin: 0 0 2px; font-size: 17px; }
  aside .kind { color: var(--text-secondary); margin-bottom: 12px; display: flex; align-items: center; gap: 6px; }
  aside table { width: 100%; border-collapse: collapse; }
  aside td { padding: 3px 0; vertical-align: top; border-bottom: 1px solid #2a2a2a; }
  aside td:first-child { color: var(--text-secondary); padding-right: 10px; white-space: nowrap; }
  aside h3 { font-size: 12px; text-transform: uppercase; letter-spacing: .05em; color: var(--text-secondary); margin: 16px 0 4px; }
  aside .close { position: absolute; top: 10px; right: 12px; background: none; border: 0; color: var(--text-secondary);
    font-size: 18px; cursor: pointer; }
  aside .nb { cursor: pointer; text-decoration: underline dotted; }
  .hint { position: absolute; bottom: 16px; right: 20px; color: var(--text-secondary); font-size: 12px; }
</style>
</head>
<body>
<canvas id="c"></canvas>
<header><h1>What your Mac knows</h1><p id="sub"></p></header>
<div class="controls"><input id="q" placeholder="Search people, apps, places…" autocomplete="off"></div>
<div class="legend" id="legend"></div>
<div class="tip" id="tip"></div>
<aside id="panel"><button class="close" onclick="select(null)">×</button><div id="pbody"></div></aside>
<div class="hint">Scroll to zoom · drag to pan or move nodes · click for details</div>
<script>
const DATA = /*DATA*/null;

// Categorical identity, fixed order, validated for the dark surface (dataviz palette slots 1–7).
const KINDS = [
  // [kind, legend label, color, shape]. 8 validated hues; shape is the second cue where kinds share a hue.
  ["you", "You", "#338ced", "circle"],
  ["family", "Family (as scored)", "#e76624", "circle"],
  ["contact", "People", "#00a888", "circle"],
  ["group", "Group chats", "#eb6263", "circle"],
  ["app", "Messaging apps", "#d28e05", "circle"],
  ["organization", "Employers", "#e24d8b", "square"],
  ["place", "Cities & places", "#0aac23", "circle"],
  ["wifi", "Wi-Fi networks", "#0aac23", "ring"],
  ["device", "Synced devices", "#9887ef", "square"],
  ["event", "Calendar events", "#9c9c9c", "diamond"],
  ["artist", "Music artists", "#9c9c9c", "triangle"],
];
const SHAPE = Object.fromEntries(KINDS.map(([k, , , s]) => [k, s]));
const COLOR = Object.fromEntries(KINDS.map(([k, , c]) => [k, c]));
const LABEL = Object.fromEntries(KINDS.map(([k, l]) => [k, l]));
const LINK_LEN = { uses: 220, "talks on": 90, "works at": 60, joined: 340, "syncs with": 280, "Family Sharing": 150,
  "in group": 70, "lives in": 55, "on your calendar": 300, at: 45, "listens to": 320 };

const nodes = DATA.nodes, byId = new Map(nodes.map(n => [n.id, n]));
const links = DATA.links.filter(l => byId.has(l.source) && byId.has(l.target))
  .map(l => ({ ...l, s: byId.get(l.source), t: byId.get(l.target) }));
const nbrs = new Map(nodes.map(n => [n, new Set()]));
links.forEach(l => { nbrs.get(l.s).add(l.t); nbrs.get(l.t).add(l.s); });
const hidden = new Set();

document.getElementById("sub").textContent =
  `${DATA.stats.people.toLocaleString()} people known · ${DATA.stats.facts.toLocaleString()} facts · ` +
  `${DATA.stats.interactions.toLocaleString()} logged calls & messages. Showing ${nodes.length} of them and how they connect.`;

function swatch(c, sh) {
  if (sh === "ring") return `border:2px solid ${c};background:none;width:10px;height:10px;border-radius:50%`;
  if (sh === "square") return `background:${c};border-radius:2px`;
  if (sh === "diamond") return `background:${c};border-radius:1px;transform:rotate(45deg) scale(.85)`;
  if (sh === "triangle") return `background:${c};border-radius:0;clip-path:polygon(50% 0,100% 100%,0 100%)`;
  return `background:${c}`;
}
// Legend doubles as a filter.
const legend = document.getElementById("legend");
KINDS.forEach(([k, l, c, sh]) => {
  const n = nodes.filter(x => x.kind === k).length;
  if (!n) return;
  const el = document.createElement("label");
  el.innerHTML = `<input type="checkbox" checked><span class="sw" style="${swatch(c, sh)}"></span>${l}<span class="n">${n}</span>`;
  el.querySelector("input").onchange = e => { e.target.checked ? hidden.delete(k) : hidden.add(k); el.classList.toggle("off", !e.target.checked); reheat(); };
  legend.appendChild(el);
});

// --- Layout: plain force simulation (n is small, O(n²) repulsion is fine) ---
const canvas = document.getElementById("c"), ctx = canvas.getContext("2d");
let W, H, dpr;
function resize() {
  dpr = devicePixelRatio || 1; W = innerWidth; H = innerHeight;
  canvas.width = W * dpr; canvas.height = H * dpr; canvas.style.width = W + "px"; canvas.style.height = H + "px";
}
resize(); addEventListener("resize", resize);

nodes.forEach((n, i) => {
  const a = i * 2.399, r = 30 + 8 * Math.sqrt(i);
  n.x = Math.cos(a) * r; n.y = Math.sin(a) * r; n.vx = n.vy = 0;
  n.r = Math.max(4, n.size);
});
const me = byId.get("me"); me.fx = 0; me.fy = 0;
let alpha = 1;
const reheat = () => { alpha = Math.max(alpha, 0.5); };
const visible = n => !hidden.has(n.kind);

function step() {
  const vis = nodes.filter(visible);
  for (let i = 0; i < vis.length; i++) {
    const a = vis[i];
    for (let j = i + 1; j < vis.length; j++) {
      const b = vis[j];
      let dx = b.x - a.x, dy = b.y - a.y, d2 = dx * dx + dy * dy || 0.01;
      if (d2 > 250000) continue;                    // ponytail: distance cutoff instead of Barnes–Hut; fine to ~1k nodes
      const d = Math.sqrt(d2), min = a.r + b.r + 4;
      let f = (2600 * alpha) / d2;
      if (d < min) f += (min - d) * 0.3;           // collision
      dx /= d; dy /= d;
      a.vx -= dx * f; a.vy -= dy * f; b.vx += dx * f; b.vy += dy * f;
    }
  }
  for (const l of links) {
    if (!visible(l.s) || !visible(l.t)) continue;
    const dx = l.t.x - l.s.x, dy = l.t.y - l.s.y, d = Math.hypot(dx, dy) || 1;
    const f = (d - (LINK_LEN[l.kind] || 80)) * 0.02 * alpha;
    const fx = dx / d * f, fy = dy / d * f;
    l.s.vx += fx; l.s.vy += fy; l.t.vx -= fx; l.t.vy -= fy;
  }
  for (const n of vis) {
    n.vx -= n.x * 0.0015 * alpha; n.vy -= n.y * 0.0015 * alpha;   // gentle centering
    n.vx *= 0.6; n.vy *= 0.6;
    const sp = Math.hypot(n.vx, n.vy); if (sp > 25) { n.vx *= 25 / sp; n.vy *= 25 / sp; }   // no slingshots
    if (n.fx != null) { n.x = n.fx; n.y = n.fy; n.vx = n.vy = 0; } else { n.x += n.vx; n.y += n.vy; }
  }
  alpha = Math.max(0.02, alpha * 0.985);
}

// --- View transform ---
let view = { x: 0, y: 0, k: 1 };
const toScreen = (x, y) => [W / 2 + (x + view.x) * view.k, H / 2 + (y + view.y) * view.k];
const toWorld = (sx, sy) => [(sx - W / 2) / view.k - view.x, (sy - H / 2) / view.k - view.y];

let hover = null, selected = null, query = "";
const matches = n => query && n.label.toLowerCase().includes(query);

function draw() {
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  ctx.clearRect(0, 0, W, H);
  ctx.translate(W / 2, H / 2); ctx.scale(view.k, view.k); ctx.translate(view.x, view.y);
  const focus = hover || selected;
  const lit = focus ? new Set([focus, ...nbrs.get(focus)]) : null;
  const dimmed = n => (lit && !lit.has(n)) || (query && !matches(n));

  // edges: thin, recessive
  for (const l of links) {
    if (!visible(l.s) || !visible(l.t)) continue;
    const on = lit && lit.has(l.s) && lit.has(l.t) && (l.s === focus || l.t === focus);
    ctx.strokeStyle = on ? "rgba(239,239,239,.55)" : (lit || query) ? "rgba(255,255,255,.03)" : "rgba(255,255,255,.09)";
    ctx.lineWidth = (on ? 1.5 : Math.min(3, l.w)) / view.k * Math.min(view.k, 1.5);
    ctx.beginPath(); ctx.moveTo(l.s.x, l.s.y); ctx.lineTo(l.t.x, l.t.y); ctx.stroke();
  }
  // nodes with a 2px surface ring so overlaps stay legible
  for (const n of nodes) {
    if (!visible(n)) continue;
    ctx.globalAlpha = dimmed(n) ? 0.15 : 1;
    shapePath(SHAPE[n.kind], n.x, n.y, n.r);
    ctx.lineWidth = 2 / view.k;
    if (SHAPE[n.kind] === "ring") {
      ctx.strokeStyle = COLOR[n.kind]; ctx.lineWidth = Math.max(2, n.r * 0.35) / Math.max(view.k, 0.6) * Math.min(view.k, 1); ctx.stroke();
      if (n === selected) { ctx.lineWidth = 1 / view.k; ctx.strokeStyle = "#efefef"; shapePath("circle", n.x, n.y, n.r + 3 / view.k); ctx.stroke(); }
    } else {
      ctx.fillStyle = COLOR[n.kind]; ctx.fill();
      ctx.strokeStyle = n === selected ? "#efefef" : "#191919"; ctx.stroke();
    }
  }
  // labels: important nodes always, the rest when zoomed or in focus
  ctx.textAlign = "center"; ctx.textBaseline = "top";
  for (const n of nodes) {
    if (!visible(n)) continue;
    const always = ["you", "app", "family", "group"].includes(n.kind) || n.r > 11;
    const show = always || view.k > 1.6 || (lit && lit.has(n)) || matches(n);
    if (!show || (dimmed(n) && !matches(n))) continue;
    ctx.globalAlpha = dimmed(n) ? 0.3 : 1;
    const fs = (n.kind === "you" ? 14 : 11) / Math.min(view.k, 2) * Math.min(view.k, 1) ** 0;
    ctx.font = `${n === focus ? 600 : 400} ${fs / view.k * Math.min(view.k, 1.4)}px -apple-system, sans-serif`;
    const label = n.label.length > 26 ? n.label.slice(0, 25) + "…" : n.label;
    ctx.lineWidth = 3 / view.k; ctx.strokeStyle = "#191919"; ctx.strokeText(label, n.x, n.y + n.r + 3 / view.k);
    ctx.fillStyle = n.kind === "you" ? "#efefef" : "#cfcfcf"; ctx.fillText(label, n.x, n.y + n.r + 3 / view.k);
  }
  ctx.globalAlpha = 1;
}

function shapePath(s, x, y, r) {
  ctx.beginPath();
  if (s === "square") { const a = r * 0.9; ctx.roundRect(x - a, y - a, 2 * a, 2 * a, 2 / view.k); }
  else if (s === "diamond") { ctx.moveTo(x, y - r * 1.2); ctx.lineTo(x + r * 1.2, y); ctx.lineTo(x, y + r * 1.2); ctx.lineTo(x - r * 1.2, y); ctx.closePath(); }
  else if (s === "triangle") { ctx.moveTo(x, y - r * 1.2); ctx.lineTo(x + r * 1.1, y + r * 0.8); ctx.lineTo(x - r * 1.1, y + r * 0.8); ctx.closePath(); }
  else ctx.arc(x, y, r, 0, Math.PI * 2);
}
function frame() { if (alpha > 0.021) step(); draw(); requestAnimationFrame(frame); }
for (let i = 0; i < 160; i++) step();   // settle before first paint
(function fit() {
  // Fit the middle 96% so a stray node can't shrink everything else.
  const q = (a, p) => a[Math.floor(p * (a.length - 1))];
  const xs = nodes.map(n => n.x).sort((a, b) => a - b), ys = nodes.map(n => n.y).sort((a, b) => a - b);
  const [x0, x1, y0, y1] = [q(xs, .02), q(xs, .98), q(ys, .02), q(ys, .98)];
  view.k = Math.min(W / (x1 - x0 + 120), (H - 140) / (y1 - y0 + 120), 1.5);
  view.x = -(x0 + x1) / 2; view.y = -(y0 + y1) / 2 + 20 / view.k;
})();
frame();

// --- Interaction ---
const tip = document.getElementById("tip");
function hit(sx, sy) {
  const [x, y] = toWorld(sx, sy);
  let best = null, bd = Infinity;
  for (const n of nodes) {
    if (!visible(n)) continue;
    const d = Math.hypot(n.x - x, n.y - y);
    if (d < Math.max(n.r, 8 / view.k) + 4 / view.k && d < bd) { best = n; bd = d; }   // hit target larger than mark
  }
  return best;
}
function summary(n) {
  const i = n.info || {};
  return i.interactions ? `${i.interactions.toLocaleString()} interactions` :
    i.scored_as ? `scored as ${i.scored_as}` : i.family_sharing ? i.family_sharing :
    i.members ? `${i.members} members · ${i.messages} messages` : i.plays ? `${i.plays} plays` : i.dates ? i.dates : i.connections != null ? `${i.connections} connections` : n.kind === "organization" ? `${nbrs.get(n).size} people` : LABEL[n.kind];
}

let drag = null, pan = null, moved = false;
canvas.onmousedown = e => {
  moved = false;
  const n = hit(e.offsetX, e.offsetY);
  if (n) { drag = n; n.fx = n.x; n.fy = n.y; reheat(); } else pan = { x: e.clientX, y: e.clientY, vx: view.x, vy: view.y };
  canvas.classList.add("dragging");
};
addEventListener("mousemove", e => {
  if (drag) { const [x, y] = toWorld(e.offsetX, e.offsetY); drag.fx = x; drag.fy = y; moved = true; reheat(); return; }
  if (pan) { view.x = pan.vx + (e.clientX - pan.x) / view.k; view.y = pan.vy + (e.clientY - pan.y) / view.k; moved = true; return; }
  if (e.target !== canvas) return;
  hover = hit(e.offsetX, e.offsetY);
  if (hover) {
    tip.style.display = "block";
    tip.innerHTML = `<b>${esc(hover.label)}</b><span>${LABEL[hover.kind]} · ${esc(summary(hover))}</span>`;
    tip.style.left = Math.min(e.clientX + 14, W - 300) + "px"; tip.style.top = e.clientY + 14 + "px";
  } else tip.style.display = "none";
});
addEventListener("mouseup", () => {
  if (drag && drag !== me) { drag.fx = drag.fy = null; }
  if (!moved) select(drag || null);
  drag = pan = null; canvas.classList.remove("dragging");
});
canvas.onwheel = e => {
  e.preventDefault();
  const [wx, wy] = toWorld(e.offsetX, e.offsetY);
  view.k = Math.min(6, Math.max(0.2, view.k * Math.exp(-e.deltaY * 0.0015)));
  const [nx, ny] = toWorld(e.offsetX, e.offsetY);
  view.x += nx - wx; view.y += ny - wy;
};
document.getElementById("q").oninput = e => { query = e.target.value.trim().toLowerCase(); };
addEventListener("keydown", e => { if (e.key === "Escape") select(null); });

const esc = s => String(s).replace(/[&<>"]/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c]);
const pretty = k => k.replace(/_/g, " ");

function select(n) {
  selected = n;
  const panel = document.getElementById("panel");
  if (!n) { panel.style.display = "none"; return; }
  const info = { ...n.info }; const facts = info.facts || []; delete info.facts;
  let h = `<h2>${esc(n.label)}</h2><div class="kind"><span class="sw" style="width:10px;height:10px;border-radius:50%;background:${COLOR[n.kind]}"></span>${LABEL[n.kind]}</div>`;
  const rows = Object.entries(info).filter(([, v]) => v !== null && v !== "");
  if (rows.length) h += `<table>${rows.map(([k, v]) => `<tr><td>${pretty(k)}</td><td>${esc(typeof v === "number" ? v.toLocaleString() : v)}</td></tr>`).join("")}</table>`;
  const nb = [...nbrs.get(n)];
  if (nb.length) h += `<h3>Connected to (${nb.length})</h3>` + nb.sort((a, b) => b.r - a.r).slice(0, 40)
    .map(m => `<div class="nb" data-id="${esc(m.id)}">${esc(m.label)} <span style="color:var(--text-secondary)">· ${LABEL[m.kind]}</span></div>`).join("");
  if (facts.length) h += `<h3>What the graph stores (${facts.length})</h3><table>${facts.map(([p, o, c]) =>
    `<tr><td>${esc(p)}</td><td>${esc(o)} <span style="color:var(--text-secondary)">${c < 1 ? c : ""}</span></td></tr>`).join("")}</table>`;
  document.getElementById("pbody").innerHTML = h;
  panel.querySelectorAll(".nb").forEach(el => el.onclick = () => select(byId.get(el.dataset.id)));
  panel.style.display = "block";
}
</script>
</body>
</html>
"""#
