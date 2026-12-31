'use strict';
const $ = s => document.querySelector(s);
const post = (cmd, extra) => window.webkit?.messageHandlers?.app?.postMessage({ cmd, ...extra });
const PANEL = 306, EDGE = 22;
const calm = matchMedia('(prefers-reduced-motion:reduce)').matches;

const S = { apps: [], home: '', view: 'home', app: null, items: [], running: '', phase: 'idle', access: false, kill: false };

/* ---------- Utilità ---------- */
function el(tag, props = {}, ...kids) {
  const n = Object.assign(document.createElement(tag), props);
  n.append(...kids);
  return n;
}
function bytes(n) {
  if (n == null) return '';
  if (n < 1000) return n + ' B';
  const u = ['kB', 'MB', 'GB', 'TB'];
  let i = -1;
  do { n /= 1000; i++; } while (n >= 999.5 && i < 3);
  return n.toLocaleString('it-IT', { maximumFractionDigits: n < 10 && i > 0 ? 1 : 0 }) + ' ' + u[i];
}
function rng(text) {            // stesso nome, stessa forma
  let h = 2166136261;
  for (const c of text) h = Math.imul(h ^ c.codePointAt(0), 16777619);
  return () => { h = Math.imul(h ^ (h >>> 15), 2246822507); h ^= h >>> 13; return (h >>> 0) / 4294967296; };
}
const FOLDERS = {
  'Preferences': 'Preferenze', 'ByHost': 'Preferenze', 'Application Support': "Dati dell'app", 'Caches': 'Cache',
  'HTTPStorages': 'Dati web', 'WebKit': 'Dati web', 'Cookies': 'Cookie', 'Containers': 'Contenitore',
  'Group Containers': 'Dati condivisi', 'Saved Application State': 'Finestre salvate', 'Application Scripts': 'Script',
  'Logs': 'Registri', 'LaunchAgents': 'Avvio automatico', 'LaunchDaemons': 'Servizio in background',
  'PrivilegedHelperTools': 'Componente di sistema', 'DiagnosticReports': 'Report di errore', 'CrashReporter': 'Report di errore',
  'SyncedPreferences': 'Preferenze', 'Caskroom': 'Voce di Homebrew'
};
const LEFT = 'resti:';
const ORPH = 'orfani:';
const orph = () => S.app?.path === ORPH;
const gone_app = () => orph() || S.app?.path.startsWith(LEFT);
/* Il nome della cartella di sistema più vicina: "Dati dell'app" anche per Application Support/Google/Chrome */
function labelOf(p) {
  const c = p.split('/');
  if (p.startsWith('/var/folders/')) return 'File temporanei';
  if (p.includes('/com.apple.sharedfilelist/')) return 'Documenti recenti';
  if (p.includes('/Caskroom/')) return 'Voce di Homebrew';
  if (/\/s?bin\/[^/]+$/.test(p)) return 'Comando da Terminale';
  for (let i = c.length - 2; i > 0; i--) if (FOLDERS[c[i]]) return FOLDERS[c[i]];
  if (S.home && p.startsWith(S.home + '/.')) return 'Configurazione';
  return c.at(-1);
}
const tilde = p => S.home && p.startsWith(S.home + '/') ? '~' + p.slice(S.home.length) : p;

/* ---------- Scelta dell'app: cilindro e spettro ---------- */
const BLANK = 'data:image/gif;base64,R0lGODlhAQABAAAAACH5BAEKAAEALAAAAAABAAEAAAICTAEAOw==';
const W = { list: [], pos: 0, to: 0, frame: 0, drag: null };
const C = { on: false, k: 0, x: 0, y: 0, tx: 0, ty: 0, vx: 0, vy: 0, drag: null, moved: false, pick: null, touched: false, pitch: 97 };
const norm = t => t.toLowerCase().normalize('NFD').replace(/\p{M}/gu, '');
function buildWheel(keep) {
  S.apps.sort((a, b) => a.name.localeCompare(b.name, 'it'));
  for (const a of S.apps) {
    a.node = el('button', { className: 'app', title: a.path, tabIndex: -1 }, el('img', { src: a.icon || BLANK, alt: '', draggable: false }));
    a.node.setAttribute('role', 'option'); a.node.setAttribute('aria-label', a.name);
    a.node.onmouseenter = () => { if (C.on && !C.drag) { C.pick = a; stir(); } };
    a.node.onclick = () => { if (C.on) { if (!C.moved) post('scan', { path: a.path }); return; } const i = W.list.indexOf(a); if (Math.round(W.to) === i) analyze(); else spin(i); };
  }
  $('#wheel').replaceChildren(...S.apps.map(a => a.node));
  filterWheel(keep);
}
function filterWheel(keep) {
  const q = norm($('#search').value.trim());
  W.list = S.apps.filter(a => norm(a.name).includes(q));
  for (const a of S.apps) a.node.hidden = true;
  const at = keep ? W.list.findIndex(a => a.path === keep) : -1;
  W.to = at >= 0 ? at : q ? 0 : Math.floor(W.list.length / 2);
  W.pos = W.to;
  comb(); C.tx = C.ty = 0; C.vx = C.vy = 0; C.pick = null;
  const none = !W.list.length;
  $('#empty').hidden = !none; $('#focus').hidden = none;
  const asked = $('#search').value.trim();
  $('#empty p').textContent = S.apps.length ? `Nessuna app installata contiene "${asked}".` : 'Nessuna app da mostrare. Trascinane una qui o sceglila dal Finder.';
  $('#leftovers').hidden = asked.length < 3; $('#leftovers').textContent = 'Cerca i resti di ' + asked;
  turn();
}
const current = () => C.on ? (W.list.includes(C.pick) ? C.pick : middle()) : W.list[Math.round(W.to)];
function analyze() { const a = current(); if (a) post('scan', { path: a.path }); }
function stir() { if (!W.frame) W.frame = requestAnimationFrame(turn); }
function spin(i) { W.to = Math.max(0, Math.min(W.list.length - 1, i)); if (!W.frame) W.frame = requestAnimationFrame(turn); }
function turn() {
  W.frame = 0;
  const d = W.to - W.pos;
  W.pos = calm || Math.abs(d) < .002 ? W.to : W.pos + d * .16;
  let moving = W.pos !== W.to;

  // C.k: 0 = cilindro, 1 = alveare. In mezzo le icone volano da una vista all'altra.
  const goal = C.on ? 1 : 0;
  C.k = calm || Math.abs(goal - C.k) < .045 ? goal : C.k + Math.sign(goal - C.k) * .04;
  if (C.k !== goal) moving = true;
  const k = C.k * C.k * (3 - 2 * C.k);
  if (C.k > 0 && glide()) moving = true;

  const now = current(), R = innerWidth * .57, box = { w: innerWidth / 2, h: (innerHeight - 142) / 2 };
  W.list.forEach((a, i) => {
    let c = null, h = null;
    if (k < 1) {
      const o = i - W.pos, th = o * .275 + Math.sign(o) * Math.min(1, Math.abs(o)) * .1, near = Math.max(0, 1 - Math.abs(o));
      c = { x: Math.sin(th) * R, y: 0, z: (Math.cos(th) - 1) * R * .95 - (1 - near) * 110, r: th * -38, s: 1,
        o: Math.min(1, Math.max(0, 4.4 - Math.abs(o))), b: Math.max(.22, 1 - Math.abs(o) * .17), i: 50 - Math.round(Math.abs(o) * 4) };
    }
    if (k > 0) {
      for (const q of ['x', 'y']) { const t = a['h' + q] - a['c' + q]; if (calm || Math.abs(t) < .3) a['c' + q] = a['h' + q]; else { a['c' + q] += t * .14; moving = true; } }
      h = lens(a.cx + C.x, a.cy + C.y, box);
      const up = a === now ? 1.16 : 1;
      a.up = calm || Math.abs(up - (a.up || 1)) < .004 ? up : (a.up || 1) + (up - (a.up || 1)) * .25;
      if (a.up !== up) moving = true;
      h.s *= a.up; h.i = a === now ? 60 : 40;
    }
    const m = !c ? h : !h ? c : { x: mix(c.x, h.x, k), y: mix(c.y, h.y, k), z: mix(c.z, 0, k), r: mix(c.r, 0, k), s: mix(c.s, h.s, k), o: mix(c.o, h.o, k), b: mix(c.b, 1, k), i: h.i };
    const n = a.node, off = m.o < .02 || m.s < .03;
    n.hidden = off;
    if (off) return;
    n.style.transform = `translate3d(${m.x.toFixed(2)}px,${m.y.toFixed(2)}px,${m.z.toFixed(2)}px) rotateY(${m.r.toFixed(2)}deg) scale(${m.s.toFixed(4)})`;
    n.style.filter = m.b < .995 ? `brightness(${m.b.toFixed(3)})` : '';
    n.style.opacity = m.o; n.style.zIndex = m.i;
    n.classList.toggle('round', k > .5);
    n.setAttribute('aria-selected', a === now);
  });
  if (now) { $('#focus h1').textContent = now.name; $('#weight').textContent = now.size == null ? 'Calcolo le dimensioni' : bytes(now.size); }
  if (!C.on) spectrum();
  if (moving) stir();
}
const mix = (a, b, k) => a + (b - a) * k;

/* ---------- Alveare ---------- */
/* Spirale esagonale dal centro: le app più pesanti stanno in mezzo */
function comb() {
  const order = [...W.list].sort((a, b) => (b.size || 0) - (a.size || 0));
  const dirs = [[-1, 1], [-1, 0], [0, -1], [1, -1], [1, 0], [0, 1]], cells = [[0, 0]];
  for (let ring = 1; cells.length < order.length; ring++) {
    let q = ring, r = 0;
    for (const [dq, dr] of dirs) for (let i = 0; i < ring; i++) { cells.push([q, r]); q += dq; r += dr; }
  }
  order.forEach((a, i) => {
    const [q, r] = cells[i];
    a.hx = C.pitch * (q + r / 2); a.hy = C.pitch * r * .866;
    if (a.cx == null) { a.cx = a.hx; a.cy = a.hy; }
  });
}
/* Lente: grandi al centro, sempre più piccole e raccolte verso i bordi */
function lens(x, y, box) {
  const d = Math.hypot(x / (box.w - 14), y / (box.h - 6)), t = Math.max(0, d - .42) / .62;
  const s = Math.max(0, 1 - t * t * .95), pull = 1 - Math.min(.3, t * t * .16);
  return { x: x * pull, y: y * pull, z: 0, r: 0, b: 1, s: s * .8, o: Math.min(1, s * 4) };
}
function middle() {
  let best = null, min = 1e9;
  for (const a of W.list) { const d = Math.hypot(a.hx + C.tx, a.hy + C.ty); if (d < min) { min = d; best = a; } }
  return best;
}
function bound() {
  let mx = 0, my = 0;
  for (const a of W.list) { mx = Math.max(mx, Math.abs(a.hx)); my = Math.max(my, Math.abs(a.hy)); }
  // ellisse un po' più stretta dell'alveare: non si finisce mai nel vuoto
  const d = Math.hypot(C.tx / Math.max(1, mx - C.pitch * .8), C.ty / Math.max(1, my - C.pitch * .8));
  if (d > 1) { C.tx /= d; C.ty /= d; }
}
function glide() {
  if (!C.drag && (C.vx || C.vy)) {
    C.tx += C.vx; C.ty += C.vy; C.vx *= .93; C.vy *= .93;
    if (Math.hypot(C.vx, C.vy) < .15) C.vx = C.vy = 0;
  }
  bound();
  const dx = C.tx - C.x, dy = C.ty - C.y;
  if (calm || Math.hypot(dx, dy) < .1) { C.x = C.tx; C.y = C.ty; } else { C.x += dx * .3; C.y += dy * .3; }
  return C.x !== C.tx || C.y !== C.ty || C.vx || C.vy;
}
function step(dx, dy) {            // frecce: l'app più vicina in quella direzione
  const from = current(); if (!from) return;
  let best = null, min = 1e9;
  for (const a of W.list) {
    const x = a.hx - from.hx, y = a.hy - from.hy, along = x * dx + y * dy, side = Math.abs(x * dy) + Math.abs(y * dx);
    if (along < 5 || side > along * 1.8) continue;
    if (along + side * .8 < min) { min = along + side * .8; best = a; }
  }
  if (!best) return;
  C.pick = best; C.touched = true; C.vx = C.vy = 0; C.tx = -best.hx; C.ty = -best.hy; stir();
}
function setMode(on) {
  const at = current();
  C.on = on; document.body.dataset.mode = on ? 'comb' : 'wheel';
  for (const b of $('#mode').children) b.setAttribute('aria-pressed', (b.dataset.to === 'comb') === on);
  try { localStorage.setItem('vista', on ? 'comb' : 'wheel'); } catch {}
  if (at) {
    if (on) { comb(); C.pick = null; C.vx = C.vy = C.tx = C.ty = 0; C.touched = false; }
    else W.to = W.pos = Math.max(0, W.list.indexOf(at));
  }
  stir(); redraw();
}
{
  const w = $('#wheel');
  for (const b of $('#mode').children) b.onclick = () => setMode(b.dataset.to === 'comb');
  w.addEventListener('pointerdown', e => {
    if (!C.on || e.button) return;
    C.drag = { x: e.clientX, y: e.clientY, sx: e.clientX, sy: e.clientY }; C.moved = false; C.vx = C.vy = 0;
  });
  w.addEventListener('pointermove', e => {
    const g = C.drag; if (!g) return;
    if (!C.moved) {
      if (Math.hypot(e.clientX - g.sx, e.clientY - g.sy) < 5) return;
      C.moved = C.touched = true; C.pick = null; w.setPointerCapture(e.pointerId); w.classList.add('drag');
    }
    const dx = e.clientX - g.x, dy = e.clientY - g.y;
    C.tx += dx; C.ty += dy; C.vx = C.vx * .5 + dx * .5; C.vy = C.vy * .5 + dy * .5;
    g.x = e.clientX; g.y = e.clientY; g.t = performance.now(); stir();
  });
  const end = () => {
    if (!C.drag) return;
    if (!C.moved || performance.now() - C.drag.t > 70) C.vx = C.vy = 0;
    C.drag = null; w.classList.remove('drag'); stir();
  };
  w.addEventListener('pointerup', end); w.addEventListener('pointercancel', end); addEventListener('blur', end);
  w.addEventListener('mouseleave', () => { if (C.on && !C.drag) { C.pick = C.pick && middle(); stir(); } });
}
function fit(c, w, h) {
  const d = devicePixelRatio || 1, x = c.getContext('2d');
  if (c.width !== Math.round(w * d) || c.height !== Math.round(h * d)) { c.width = Math.round(w * d); c.height = Math.round(h * d); }
  x.setTransform(d, 0, 0, d, 0, 0); x.clearRect(0, 0, w, h);
  return x;
}
/* Una barra per app, alta quanto pesa: si vede subito dove sta lo spazio */
function spectrum() {
  const w = innerWidth - 52, h = 56, x = fit($('#spectrum'), w, h), n = W.list.length;
  if (!n) return;
  const step = Math.min(26, w / n), x0 = (w - step * n) / 2, max = Math.max(1, ...W.list.map(a => a.size || 0));
  W.bar = { step, x0 };
  W.list.forEach((a, i) => {
    const k = Math.max(0, 1 - Math.abs(i - W.pos));
    const bh = 4 + (h - 14) * Math.sqrt((a.size || 0) / max);
    x.fillStyle = k > .5 ? '#7fe3ff' : 'rgba(200,225,235,.42)';
    x.fillRect(x0 + step * (i + .5) - 1.5 - k, h - bh, 3 + k * 2, bh);
  });
}
{
  const at = e => { const r = $('#spectrum').getBoundingClientRect(); spin(Math.round((e.clientX - r.left - W.bar.x0) / W.bar.step - .5)); };
  $('#spectrum').addEventListener('pointerdown', e => { if (!W.list.length) return; $('#spectrum').setPointerCapture(e.pointerId); W.drag = true; at(e); });
  $('#spectrum').addEventListener('pointermove', e => { if (W.drag) at(e); });
  for (const ev of ['pointerup', 'pointercancel']) $('#spectrum').addEventListener(ev, () => { W.drag = null; });
  let acc = 0, idle = 0;
  $('#home').addEventListener('wheel', e => {
    e.preventDefault();
    if (C.on) { const u = e.deltaMode ? 20 : 1; C.tx -= e.deltaX * u; C.ty -= e.deltaY * u; C.vx = C.vy = 0; C.touched = true; C.pick = null; stir(); return; }
    acc += (Math.abs(e.deltaX) > Math.abs(e.deltaY) ? e.deltaX : e.deltaY) * (e.deltaMode ? 20 : 1);
    const n = Math.trunc(acc / 45);
    if (n) { acc -= n * 45; spin(Math.round(W.to) + n); }
    clearTimeout(idle); idle = setTimeout(() => { acc = 0; }, 160);
  }, { passive: false });
}
$('#search').oninput = () => filterWheel();
$('#pick').onclick = () => post('pick');
$('#analyze').onclick = analyze;
$('#leftovers').onclick = () => post('scan', { path: LEFT + $('#search').value.trim() });

/* ---------- Palco: chip, elettrodi, etichette (il disegno è in palco.js) ---------- */
let frame = 0, finale = 0;
const PLUGS = 10;
function makeHolo(src) {
  const img = new Image(), app = S.app;
  img.onload = () => { if (S.app !== app) return; Stage.icon(img); S.face = true; redraw(); };
  img.src = src;
}
/* Fine: sul chip compare lo spazio eliminato */
function celebrate(total) {
  const app = S.app;
  S.end = { ready: false };
  finale = setTimeout(() => {
    if (S.app !== app || !S.end) return;
    Stage.text(total, 'eliminati'); S.end.ready = true; redraw();
  }, calm ? 0 : 750);
  redraw();
}
/* Un elettrodo per ogni residuo, dal più pesante. Se non bastano, l'ultimo raccoglie gli altri. */
function makePlugs() {
  const sum = l => l.reduce((t, i) => t + i.size, 0);
  let all = S.groups ? S.groups.map(g => ({ name: g.name, items: g.items })) : S.items.filter(i => i.layer !== 'top').map(i => ({ name: i.owner || labelOf(i.path), tip: tilde(i.path), items: [i] }));
  all.forEach(p => { p.size = sum(p.items); });
  all.sort((a, b) => b.size - a.size);
  if (all.length > PLUGS) { const rest = all.splice(PLUGS - 1); all.push({ name: `Altri ${rest.length}`, items: rest.flatMap(p => p.items), size: rest.reduce((t, p) => t + p.size, 0) }); }
  S.plugs = all;
  all.forEach((p, i) => {
    p.doubt = p.items.every(x => x.tag === 'NAME'); p.born = performance.now() + 350 + i * 110;
    p.node = el('button', { className: 'tag' + (p.doubt ? ' doubt' : ''), title: p.tip || p.items.slice(0, 12).map(x => tilde(x.path)).join('\n') }, el('span', { textContent: p.name }), el('b', { textContent: bytes(p.size) }));
    p.node.onclick = () => { if (S.phase !== 'choose') return; const v = !p.items.every(x => x.on); p.items.forEach(x => { x.on = v; }); refresh(); redraw(); };
    const hot = v => () => { p.hot = v; p.node.classList.toggle('hot', v); p.items.forEach(x => x.row?.classList.toggle('hot', v)); redraw(); };
    p.node.onmouseenter = p.node.onfocus = hot(true); p.node.onmouseleave = p.node.onblur = hot(false);
    for (const x of p.items) x.plug = p;
    $('#labels').append(p.node);
  });
}
const alive = p => p.items.some(i => i.state !== 'gone');
function lamp(p, now) {
  if (!p || now < p.born) return { k: 0, c: ICE };
  const bad = p.items.some(i => i.state === 'bad'), on = p.items.filter(i => i.on && i.state !== 'gone').length;
  const k = bad ? 2 : !on || !alive(p) ? 0 : .55 + .45 * on / p.items.length;
  return { k: p.hot && alive(p) ? Math.max(.35, k * 1.7) : k, c: bad ? RED : p.doubt ? AMBER : ICE };
}
/* Etichette in due colonne ai lati, più una in alto: stessa disposizione a ogni misura della finestra */
function place(close) {
  const w = innerWidth - PANEL, h = innerHeight, k = Math.min(w / 554, h / 580), slots = close ? SLOTS.near : SLOTS.wide, col = { l: [], r: [], t: [] };
  (S.plugs || []).forEach((p, i) => {
    const slot = slots[i], [ax, ay] = Stage.at(i, close);
    p.at = null; p.node.classList.toggle('away', !slot);
    if (!slot) return;
    p.side = slot[0]; p.y = h / 2 + (slot[1] + 13 - 290) * k; p.x = slot[2] ? w / 2 + (slot[2] - 277) * k : 0; p.ax = ax; p.ay = ay;
    col[p.side].push(p);
  });
  for (const side of ['l', 'r']) {
    const list = col[side].sort((a, b) => a.y - b.y), top = side === 'l' ? 98 : 60, end = h - 34;
    let y = top - 28; for (const p of list) y = p.y = Math.max(p.y, y + 28);
    let lim = end + 28; for (const p of [...list].reverse()) lim = p.y = Math.min(p.y, lim - 28);
  }
  for (const p of [...col.l, ...col.r, ...col.t]) {
    const bw = p.node.offsetWidth, x = p.side === 'l' ? EDGE - 4 : p.side === 'r' ? w - EDGE + 4 - bw : p.x;
    p.node.style.transform = `translate(${Math.round(x)}px,${Math.round(p.y - 13)}px)`;
    p.at = { l: x, r: x + bw, t: p.y - 13, b: p.y + 13 };
  }
}
function wires(x, now, show) {
  for (const p of S.plugs || []) {
    if (!p.at || !alive(p) || now < p.born) continue;
    const r = p.at, c = p.items.some(i => i.state === 'bad') ? '#ff5a72' : p.doubt ? '#ffb04a' : '#7fe3ff', on = p.items.some(i => i.on);
    let a = Math.max(r.l + 4, Math.min(p.ax, r.r - 4)), b = Math.max(r.t + 1, Math.min(p.ay, r.b - 1));
    if (b > r.t + 1 && b < r.b - 1) a = p.ax < r.l ? r.l - 2 : r.r + 4;
    const d = Math.hypot(p.ax - a, p.ay - b) || 1;
    x.globalAlpha = show * (p.hot ? 1 : on ? .75 : .35); x.strokeStyle = x.fillStyle = c; x.lineWidth = p.hot ? 1.5 : 1;
    x.beginPath(); x.moveTo(a, b); x.lineTo(p.ax - (p.ax - a) * 7 / d, p.ay - (p.ay - b) * 7 / d); x.stroke();
    x.beginPath(); x.arc(p.ax, p.ay, 7, 0, 7); x.stroke();
    if (on) { x.beginPath(); x.arc(p.ax, p.ay, 2, 0, 7); x.fill(); }
  }
  x.globalAlpha = 1;
}
function paint(now) {
  frame = 0;
  const scan = S.view === 'scan', left = S.phase === 'done' && !S.end;
  const near = scan && ((S.phase === 'choose' && S.charge > 0) || S.phase === 'pull' || (S.phase === 'done' && !!S.end && !left));
  const waiting = (S.plugs || []).some(p => now < p.born);
  const moving = Stage.draw({
    scan, near, calm, amb: orph(), panel: PANEL, beam: scan && S.phase === 'scan', chip: scan && S.face ? (S.end && !S.end.ready ? 0 : 1) : 0,
    noise: S.phase === 'pull' ? .35 : S.phase === 'choose' ? S.charge || 0 : 0, dim: scan ? 0 : C.on ? .72 : .34, soft: !scan && C.on ? 3.2 : 0,
    leds: Array.from({ length: PLUGS }, (_, i) => lamp(S.plugs?.[i], now))
  }, now);
  const x = fit($('#lines'), innerWidth, innerHeight), z = Stage.view().near;
  if (scan && S.plugs?.length) {
    const close = z > .5, show = Math.min(1, Math.max(0, Math.abs(z - .5) * 4 - 1)) * Math.min(1, Math.max(0, Stage.V.scan * 3 - 2));
    place(close); wires(x, now, show);
    $('#labels').style.opacity = show;
  }
  if (moving || waiting) redraw();
}
function redraw() { if (!frame) frame = requestAnimationFrame(paint); }
addEventListener('pointermove', e => {
  if (calm || S.view !== 'scan') return;
  Stage.V.tx = -Math.max(-1, Math.min(1, e.clientX / innerWidth * 2 - 1)); Stage.V.ty = -Math.max(-1, Math.min(1, e.clientY / innerHeight * 2 - 1)); redraw();
});

/* ---------- Analisi ---------- */
function show(view) {
  S.view = view;
  document.body.dataset.view = view;
  $('#scan').hidden = view !== 'scan';
  $('#home').inert = view === 'scan';
  redraw();
}
function startScan(m) {
  $('#drop').hidden = true;
  if ($('#access').open) closeAccess();
  S.app = { path: m.path, name: m.name, icon: m.icon }; S.items = []; S.running = ''; S.kill = false; S.words = null; S.percent = null; S.shown = 0; S.phase = 'scan'; $('#percent').hidden = true; S.charge = 0; S.nofda = false; S.end = null; S.plugs = []; S.groups = null; S.face = false; clearTimeout(finale); $('#undo').hidden = true;
  $('#labels').replaceChildren(); $('#list').replaceChildren();
  $('#panel h2').textContent = m.name;
  $('#summary').textContent = orph() ? 'Confronto le cartelle di sistema con le app che hai. Può volerci qualche minuto.' : 'Cerco le tracce nel sistema.';
  $('#notice').hidden = true; $('#panel footer').hidden = true;
  $('#back').disabled = false; $('#back').hidden = false;
  show('scan');
  makeHolo(m.icon);
}
function finishScan(m) {
  if (!S.app || m.path !== S.app.path || S.phase !== 'scan') return;
  S.access = m.access; $('#percent').hidden = true;
  const owner = new Map();
  if (orph()) I.paths = [];
  for (const [type, ...f] of m.rows) {
    if (type === 'OWNER') owner.set(f[0], f[1]);
    if (type === 'IGNORED') I.paths.push(f.join('\t'));
    if (type === 'RUNNING') S.running = f[0];
    if (type !== 'ITEM') continue;
    const [tag, size, ...rest] = f, path = rest.join('\t');
    const layer = tag === 'APP' || tag === 'COPY' ? 'top' : path.startsWith(S.home + '/') || path.startsWith('/var/folders/') ? 'user' : 'system';
    S.items.push({ tag, path, size: +size || 0, layer, owner: owner.get(path), on: !orph() && (tag === 'APP' || tag === 'BID'), state: '' });
  }
  if (!m.rows.some(r => r[0] === 'END')) return scanFailed(m.log);
  S.phase = 'choose';
  S.items.sort((a, b) => b.size - a.size);
  $('#panel footer').hidden = false;
  drawList(); makePlugs(); refresh(); redraw();
}
function scanFailed(log) {
  S.phase = 'error';
  const why = (log || '').split('\n').filter(l => l.startsWith('Errore: ')).map(l => l.slice(8)).join('\n');
  $('#summary').textContent = orph() ? 'La ricerca si è fermata.' : 'Non riesco ad analizzare questa app.';
  note(why || 'uninstall.sh si è fermato senza spiegare perché. Prova a lanciarlo dal Terminale con la stessa app.');
}
function note(text, action, run) {
  const n = $('#notice'); n.hidden = !text; n.replaceChildren(text || '');
  if (action) n.append(el('button', { textContent: action, onclick: run }));
}
function hover(node, it) {
  const set = v => () => { if (it.hot === v) return; it.hot = v; it.row?.classList.toggle('hot', v); if (it.plug) { it.plug.hot = v; it.plug.node.classList.toggle('hot', v); } redraw(); };
  node.addEventListener('mouseenter', set(true)); node.addEventListener('mouseleave', set(false));
  node.addEventListener('focusin', set(true)); node.addEventListener('focusout', set(false));
}
$('#trash').onchange = () => refresh();
function toggle(it) { if (S.phase !== 'choose') return; it.on = !it.on; refresh(); redraw(); }

const GROUPS = [
  ['App', i => i.tag === 'APP'],
  ['Tracce sicure', i => i.tag === 'BID'],
  ['Da controllare', i => i.tag === 'NAME', "Forse condivise con altre app, o trovate solo per nome."],
  ["Altre copie dell'app", i => i.tag === 'COPY']
];
/* Resti orfani: una riga per app, si apre per vedere i file */
function drawOrphans() {
  const by = new Map();
  for (const it of S.items) { if (!by.has(it.owner)) by.set(it.owner, []); by.get(it.owner).push(it); }
  const sum = l => l.reduce((t, i) => t + i.size, 0);
  S.groups = [...by].map(([name, items]) => ({ name, items, size: sum(items), doubt: items.every(i => i.tag === 'NAME') }))
    .sort((a, b) => a.doubt - b.doubt || b.size - a.size);
  const list = $('#list');
  const pick = (text, test) => el('button', { textContent: text, onclick: () => { if (S.phase !== 'choose') return; S.items.forEach(i => { i.on = test(i); }); refresh(); redraw(); } });
  const picks = el('div', { className: 'picks' });
  if (S.groups.length) picks.append(pick('Seleziona le sicure', i => i.tag === 'BID'), pick('Nessuna', () => false));
  I.button = el('button', { onclick: openIgnored }); picks.append(I.button); countIgnored();
  list.append(picks);
  for (const g of S.groups) {
    g.box = el('input', { type: 'checkbox' });
    g.box.setAttribute('aria-label', g.name);
    g.box.onclick = e => { e.stopPropagation(); if (S.phase !== 'choose') { e.preventDefault(); return; } const v = !g.items.every(i => i.on); g.items.forEach(i => { i.on = v; }); refresh(); redraw(); };
    g.note = el('small'); g.info = el('em');
    const d = g.node = el('details', {}, el('summary', {}, g.box, el('div', {}, el('strong', { textContent: g.name, title: g.name }), g.note), g.info));
    for (const it of g.items) d.append(itemRow(it));
    g.all = el('button', { className: 'keep-all', textContent: 'Nessuno di questi è un resto', onclick: () => keep(g.items) });
    d.append(g.all);
    list.append(d); describe(g);
  }
}
function describe(g) {
  const doubts = g.items.filter(i => i.tag === 'NAME').length;
  g.size = g.items.reduce((t, i) => t + i.size, 0); g.doubt = doubts === g.items.length;
  g.note.textContent = many(g.items.length, 'un elemento', 'elementi') + (g.doubt ? ', da controllare' : doubts ? `, ${doubts} da controllare` : '');
  g.note.className = g.doubt ? 'doubt' : ''; g.info.textContent = bytes(g.size); g.all.hidden = g.items.length < 2;
}
/* File esclusi: la persona dice che non sono resti e non vengono più proposti */
const I = { paths: [], button: null };
function keep(items) {
  if (S.phase !== 'choose') return;
  items = [...items];
  post('ignore', { add: items.map(i => i.path) });
  for (const it of items) it.row.remove();
  S.items = S.items.filter(i => !items.includes(i));
  for (const g of S.groups) { g.items = g.items.filter(i => !items.includes(i)); if (g.items.length) describe(g); else g.node.remove(); }
  S.groups = S.groups.filter(g => g.items.length);
  $('#labels').replaceChildren(); makePlugs(); S.plugs.forEach(p => { p.born = 0; p.node.style.animation = 'none'; });
  refresh(); redraw();
}
function countIgnored() { if (I.button) { I.button.hidden = !I.paths.length; I.button.textContent = `Esclusi (${I.paths.length})`; } }
function openIgnored() { drawIgnored(); if (!$('#ignored').open) $('#ignored').showModal(); }
function drawIgnored() {
  $('#ignored-text').textContent = I.paths.length ? 'Non vengono più proposti fra i resti orfani. Se ne rimetti uno, ricompare dalla prossima ricerca.' : 'Nessun file escluso.';
  $('#ignored-list').replaceChildren(...I.paths.map(p => el('div', { className: 'past' }, el('div', {}, el('strong', { textContent: labelOf(p) }), el('code', { textContent: tilde(p) })),
    el('button', { className: 'quiet', textContent: 'Rimetti', onclick: e => { e.target.disabled = true; post('ignore', { remove: [p] }); } }))));
}
function ignored(m) {
  if (m.ok === false) { note('Non riesco a salvare i file esclusi: alla prossima ricerca ricompariranno. ' + (m.log || '').split('\n').filter(l => l.startsWith('Errore: ')).map(l => l.slice(8)).join(' ')); return; }
  I.paths = m.paths; countIgnored(); if ($('#ignored').open) drawIgnored();
}
$('#ignored-close').onclick = () => $('#ignored').close();
function itemRow(it) {
  it.box = el('input', { type: 'checkbox' });
  it.box.onchange = () => toggle(it);
  it.info = el('em', { textContent: bytes(it.size) });
  const name = it.layer === 'top' ? it.path.split('/').pop() : labelOf(it.path);
  it.row = el('label', { className: 'item' }, it.box, el('div', {}, el('strong', { textContent: name }), el('code', { textContent: tilde(it.path) })), it.info);
  // il percorso si seleziona e si copia, senza cambiare la spunta
  it.row.querySelector('code').onclick = e => e.preventDefault();
  if (orph()) {
    const act = (text, run) => el('button', { type: 'button', textContent: text, onclick: e => { e.preventDefault(); run(); } });
    it.row.children[1].append(el('p', { className: 'acts' }, act('Non è un resto', () => keep([it])), act('Mostra nel Finder', () => post('reveal', { path: it.path }))));
  }
  hover(it.row, it);
  return it.row;
}
function drawList() {
  const list = $('#list'); list.replaceChildren(); S.groups = null;
  if (orph()) return drawOrphans();
  for (const [title, test, help] of GROUPS) {
    const items = S.items.filter(test);
    if (!items.length) continue;
    list.append(el('h3', { textContent: title, className: help ? 'doubt' : '' }));
    if (help) {
      list.append(el('p', { textContent: help }));
      const all = el('button', { className: 'all' });
      const word = () => { all.textContent = items.every(i => i.on) ? 'Deseleziona tutte' : 'Seleziona tutte'; };
      all.onclick = () => { if (S.phase !== 'choose') return; const v = !items.every(i => i.on); items.forEach(i => { i.on = v; }); refresh(); redraw(); };
      S.words = word; word(); list.append(all);
    }
    for (const it of items) list.append(itemRow(it));
  }
}
function refresh() {
  const on = S.items.filter(i => i.on), roots = S.items.filter(i => i.layer !== 'top').length;
  const total = on.reduce((t, i) => t + i.size, 0);
  for (const it of S.items) { it.box.checked = it.on; }
  for (const p of S.plugs || []) p.node.setAttribute('aria-pressed', p.items.some(i => i.on));
  for (const g of S.groups || []) { const n = g.items.filter(i => i.on).length; g.box.checked = n === g.items.length; g.box.indeterminate = n > 0 && n < g.items.length; }
  $('#summary').textContent = orph() ? (S.groups?.length ? `${many(S.groups.length, "Un'app che non hai più ha", 'app che non hai più hanno')} lasciato ${bytes(S.items.reduce((t, i) => t + i.size, 0))}.` : 'Non riconosco nessun resto di app eliminate.') : roots === 0 ? (gone_app() ? 'Nessuna traccia rimasta nel sistema.' : "Nessuna traccia nel sistema: c'è solo l'app.") : roots === 1 ? 'Una traccia nel sistema.' : `${roots} tracce nel sistema.`;
  if (S.running && !S.kill) note(`${S.app.name} è aperta. Salva il lavoro prima di continuare.`, 'Chiudila quando la elimini', () => { S.kill = true; refresh(); });
  else if (S.running) note(`${S.app.name} verrà chiusa prima di cominciare.`);
  else if (orph() && !S.access) note('Senza Accesso completo al disco qualcosa può sfuggire e alcune dimensioni mancano.', 'Dai il permesso', () => { H.rescan = true; openAccess(); });
  else if (!S.items.length && !orph()) note('Non c\'è niente da cancellare.');
  else note('');
  S.words?.();
  const btn = $('#pull');
  btn.classList.remove('calm');
  btn.disabled = !on.length || (S.running && !S.kill);
  btn.querySelector('span').textContent = on.length ? `Elimina ${bytes(total)}` : S.items.length ? 'Scegli cosa eliminare' : 'Niente da eliminare';
  $('#hint').textContent = $('#trash').checked ? 'Tieni premuto. Tutto va nel Cestino, tranne cache e log.' : `Tieni premuto. ${gone_app() ? 'I' : "L'app va nel Cestino, i"} dati vengono cancellati per sempre.`;
  $('#keep-row').hidden = $('#trash-row').hidden = false;
}

/* Tieni premuto: è la conferma */
{
  const btn = $('#pull'); let t0 = 0, raf = 0;
  const HOLD = 1100;
  const stop = () => { if (!t0) return; t0 = 0; cancelAnimationFrame(raf); btn.style.setProperty('--p', 0); S.charge = 0; if (S.phase === 'choose') refresh(); redraw(); };
  const step = now => {
    if (!t0) return;
    const p = Math.min(1, (now - t0) / HOLD);
    btn.style.setProperty('--p', p); S.charge = Math.max(.001, p); redraw();
    if (p === 1) { stop(); pull(); } else raf = requestAnimationFrame(step);
  };
  const start = () => { if (S.phase !== 'choose' || btn.disabled || t0) return; t0 = performance.now(); btn.querySelector('span').textContent = 'Continua a tenere premuto'; $('#hint').textContent = 'Rilascia per annullare.'; raf = requestAnimationFrame(step); };
  btn.addEventListener('pointerdown', e => { if (e.button === 0) start(); });
  for (const ev of ['pointerup', 'pointerleave', 'pointercancel', 'blur']) btn.addEventListener(ev, stop);
  btn.addEventListener('keydown', e => { if (e.key === ' ' || e.key === 'Enter') { e.preventDefault(); if (!e.repeat) start(); } });
  btn.addEventListener('keyup', stop);
  btn.addEventListener('click', () => { if (S.phase === 'done') home(); });
  addEventListener('blur', stop);
}
function pull() {
  if (!S.access) return openAccess();
  S.phase = 'pull';
  S.freed = 0;
  $('#back').disabled = true; $('#back').hidden = true;
  $('#pull').disabled = true; $('#pull span').textContent = 'Sto eliminando';
  $('#keep-row').hidden = $('#trash-row').hidden = true; $('#hint').textContent = 'Non chiudere Nebula.';
  note('');
  S.items.forEach(i => { i.box.disabled = true; });
  redraw();
  post('delete', { path: S.app.path, items: S.items.filter(i => i.on).map(i => i.path), kill: S.kill, keep: $('#keep').checked, trash: $('#trash').checked });
}
function progress([type, path]) {
  if (type === 'NOFDA') { S.nofda = true; return; }
  const it = S.items.find(i => i.path === path);
  if (!it) return;
  if (type === 'REMOVED' || type === 'TRASHED') {
    it.state = 'gone'; it.how = type; it.row.classList.add('ok'); it.info.textContent = type === 'TRASHED' ? 'Nel Cestino' : 'Cancellata';
    if (it.plug) { Stage.flash(S.plugs.indexOf(it.plug)); if (!alive(it.plug)) it.plug.node.classList.add('gone'); }
  } else if (type === 'FAILED' || type === 'PROTECTED') {
    it.state = 'bad'; it.row.classList.add('bad'); it.info.textContent = type === 'FAILED' ? 'Non rimossa' : 'Protetta';
  }
  redraw();
}
function finishPull(m) {
  S.charge = 0;
  $('#back').disabled = false; $('#back').hidden = false;
  if (S.nofda) { S.nofda = false; S.access = false; S.phase = 'choose'; S.items.forEach(i => { i.box.disabled = false; }); refresh(); return openAccess(); }
  S.phase = 'done';
  const sum = how => S.items.filter(i => i.how === how).reduce((t, i) => t + i.size, 0);
  const gone = S.items.filter(i => i.state === 'gone'), left = S.items.filter(i => i.on && i.state !== 'gone');
  const app = S.items.find(i => i.tag === 'APP');
  if (app ? app.state === 'gone' : gone.length) { if (!left.length) celebrate(bytes(gone.reduce((t, i) => t + i.size, 0))); $('#back').hidden = true; }
  const cut = sum('REMOVED'), bin = sum('TRASHED');
  $('#panel h2').textContent = !gone.length ? 'Non eliminata' : left.length ? 'Eliminata in parte' : (gone_app() ? 'Resti eliminati' : `${S.app.name} eliminata`);
  $('#summary').textContent = [cut ? `Liberati ${bytes(cut)}.` : '', bin ? `${cut ? 'Altri ' : ''}${bytes(bin)} sono nel Cestino: svuotalo per liberarli.` : ''].filter(Boolean).join(' ') || 'Non è stato cancellato niente.';
  if (left.length) note(left.length === 1 ? 'Un elemento non è stato rimosso: lo trovi segnato in elenco.' : `${left.length} elementi non sono stati rimossi: li trovi segnati in elenco.`, 'Mostra nel Finder', () => post('reveal', { path: left[0].path }));
  for (const it of left) if (!it.state) { it.row.classList.add('bad'); it.info.textContent = 'Non rimossa'; }
  $('#hint').textContent = /completo al disco revocato/.test(m.log || '') ? "L'Accesso completo al disco è stato tolto." : "L'Accesso completo al disco è ancora attivo.";
  $('#undo').hidden = !bin;
  const b = $('#pull'); b.disabled = false; b.classList.add('calm'); b.querySelector('span').textContent = 'Tutte le app';
  redraw();
}
function home() {
  if (S.phase === 'pull') return;
  if (S.phase === 'scan') post('cancelScan');
  const changed = S.phase === 'done';
  S.phase = 'idle'; S.app = null; S.items = []; S.end = null; S.charge = 0; clearTimeout(finale);
  show('home');
  if (changed) post('list');
}
$('#back').onclick = home;

/* ---------- Ripristino ---------- */
const H = { rows: [], id: null, wait: null, seen: null };
const many = (n, one, more) => n === 1 ? one : `${n} ${more}`;
function openHistory() { H.seen = null; post('history'); if (!$('#history').open) $('#history').showModal(); drawHistory(); }
function drawHistory() {
  const text = $('#history-text');
  if (H.id) text.textContent = 'Rimetto i file al loro posto. Non chiudere Nebula.';
  else if (H.seen) text.textContent = H.seen;
  else text.textContent = H.rows.length ? 'Puoi annullare un\'eliminazione finché non svuoti il Cestino. Cache, log e permessi di privacy non tornano: l\'app li ricrea o li richiede.' : 'Non c\'è niente da ripristinare. Le prossime eliminazioni compariranno qui.';
  $('#history-close').disabled = !!H.id;
  $('#history-list').replaceChildren(...H.rows.map(h => {
    const when = new Date(h.date * 1000).toLocaleString('it-IT', { day: 'numeric', month: 'long', hour: '2-digit', minute: '2-digit' });
    const b = el('button', { className: 'solid', textContent: H.id === h.id ? 'In corso' : 'Ripristina', disabled: !!H.id });
    b.onclick = () => restore(h.id);
    return el('div', { className: 'past' }, el('div', {}, el('strong', { textContent: h.name }), el('small', { textContent: `${when}, ${many(h.count, 'un elemento', 'elementi')}, ${bytes(h.size)}` })), b);
  }));
}
function restore(id) { H.id = id; H.seen = null; H.got = { RESTORED: 0, EXISTS: 0, MISSING: 0, FAILED: 0 }; drawHistory(); post('restore', { id }); }
function restoreDone(m) {
  const name = H.rows.find(h => h.id === H.id)?.name || 'App', g = H.got, out = [];
  H.id = null;
  if (g.RESTORED) out.push(`${name}: ${many(g.RESTORED, 'un elemento è tornato', 'elementi sono tornati')} al suo posto.`.replace(/tornati al suo/, 'tornati al loro'));
  if (g.EXISTS) out.push(`${many(g.EXISTS, 'Un elemento esiste', 'elementi esistono')} già: non sovrascrivo niente, la copia vecchia resta nel Cestino.`);
  if (g.MISSING) out.push(`${many(g.MISSING, 'Un elemento non è', 'elementi non sono')} più nel Cestino.`);
  if (g.FAILED) out.push(`${many(g.FAILED, 'Un elemento non è stato rimesso', 'elementi non sono stati rimessi')} a posto: riprova da qui.`);
  H.seen = out.join('\n') || 'Non è stato ripristinato niente.' + ((m.log || '').split('\n').filter(l => l.startsWith('Errore: ')).map(l => ' ' + l.slice(8)).join(''));
  if (S.phase === 'done') home();
  post('history'); post('list'); drawHistory();
}
$('#orphans').onclick = () => post('scan', { path: ORPH });
$('#open-history').onclick = $('#undo').onclick = openHistory;
$('#history-close').onclick = () => $('#history').close();
$('#history').addEventListener('cancel', e => { if (H.id) e.preventDefault(); });

/* ---------- Permesso ---------- */
let poll = 0;
function openAccess() {
  const s = $('#access-state'); s.textContent = 'In attesa del permesso'; s.className = '';
  if (!$('#access').open) $('#access').showModal();
  clearInterval(poll); poll = setInterval(() => post('access'), 1500);
}
function closeAccess() { clearInterval(poll); if ($('#access').open) $('#access').close(); }
const resume = () => H.wait ? 'storico:' : S.app?.path || '';
$('#open-settings').onclick = () => post('openSettings', { path: resume() });
$('#reveal-self').onclick = () => post('revealSelf');
$('#relaunch').onclick = () => { post('openSettings', { path: resume(), silent: true }); post('relaunch'); };
$('#access-cancel').onclick = closeAccess;
$('#access-reset').onclick = () => post('resetAccess');
$('#access').addEventListener('close', () => { clearInterval(poll); if (!S.access) { post('forget'); H.wait = null; H.rescan = false; } });
function accessState(m) {
  S.access = m.granted;
  if (m.needed) { S.nofda = true; return finishPull({}); }
  if (m.granted && $('#access').open) {
    clearInterval(poll); $('#access-state').textContent = 'Permesso attivo'; $('#access-state').className = 'ok';
    post('forget'); setTimeout(() => { closeAccess(); const id = H.wait; H.wait = null; if (id) restore(id); else if (H.rescan) post('scan', { path: ORPH }); H.rescan = false; }, 900);
  }
}

/* ---------- Messaggi dall'app ---------- */
window.nebula = {
  receive(m) {
    switch (m.type) {
      case 'apps': S.home = m.home; { const old = new Map(S.apps.map(a => [a.path, a])); const keep = current()?.path; S.apps = m.apps.map(a => ({ icon: old.get(a.path)?.icon, size: old.get(a.path)?.size, ...a })); buildWheel(keep); } break;
      case 'icon': { const a = S.apps.find(x => x.path === m.path); if (a) { a.icon = m.icon; a.node.firstChild.src = m.icon; } break; }
      case 'size': { const a = S.apps.find(x => x.path === m.path); if (a) { a.size = m.bytes; if (!C.touched && S.apps.every(z => z.size != null)) comb(); stir(); } break; }
      case 'hover': $('#drop').hidden = !m.over || S.phase === 'pull'; break;
      case 'scanStart': startScan(m); break;
      case 'scan': finishScan(m); break;
      case 'scanProgress':
        if (S.phase !== 'scan' || m.path !== S.app?.path) break;
        S.percent = m.percent; $('#percent').hidden = false; $('#percent b').textContent = m.percent + '%'; $('#percent span').textContent = m.step; redraw();
        break;
      case 'progress': progress(m.row); break;
      case 'done': finishPull(m); break;
      case 'ignored': ignored(m); break;
      case 'showHistory': openHistory(); break;
      case 'history': H.rows = m.rows.filter(r => r[0] === 'HIST').map(([, id, name, date, count, size]) => ({ id, name, date: +date, count: +count, size: +size })).sort((a, b) => b.date - a.date); drawHistory(); break;
      case 'restoreProgress': if (m.row[0] in (H.got || {})) H.got[m.row[0]]++; break;
      case 'restoreDone': restoreDone(m); break;
      case 'restoreAccess': H.id = null; H.wait = m.id; S.access = false; drawHistory(); openAccess(); break;
      case 'archive': {
        const day = m.date ? new Date(m.date + 'T12:00:00').toLocaleDateString('it-IT', { day: 'numeric', month: 'long', year: 'numeric' }) : '';
        $('#archive').textContent = m.state === 'checking' ? 'Controllo l\'archivio' : day ? `Archivio del ${day}` : '';
        $('#archive').title = m.state === 'failed' ? 'Non sono riuscito a cercare un archivio più recente. Uso quello che ho e riprovo al prossimo avvio.' : 'L\'elenco dei file lasciati dalle app, si aggiorna da solo.';
        break;
      }
      case 'access': accessState(m); break;
      case 'accessReset':
        $('#access-state').textContent = m.ok ? 'Permesso azzerato. Ora apri le Impostazioni e aggiungi Nebula Cleaner con +.' : 'Non riesco ad azzerarlo. In Impostazioni togli Nebula Cleaner con − e aggiungila di nuovo con +.';
        break;
    }
  }
};
addEventListener('resize', () => { turn(); redraw(); });
addEventListener('keydown', e => {
  if (e.key === 'Escape' && !document.querySelector('dialog[open]') && S.view === 'scan') home();
  if (e.key === 'f' && (e.metaKey || e.ctrlKey) && S.view === 'home') { e.preventDefault(); $('#search').focus(); }
  if (S.view === 'home' && !document.querySelector('dialog[open]')) {
    const typing = e.target === $('#search') && $('#search').value;
    const go = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] }[e.key];
    if (C.on && !typing && go) { e.preventDefault(); step(...go); }
    else if (!typing && (e.key === 'ArrowLeft' || e.key === 'ArrowRight')) { e.preventDefault(); spin(Math.round(W.to) + (e.key === 'ArrowRight' ? 1 : -1)); }
    if (e.key === 'Enter' && e.target.tagName !== 'BUTTON') { if (W.list.length) analyze(); else if (!$('#leftovers').hidden) $('#leftovers').click(); }
  }
});
addEventListener('contextmenu', e => { if (!(e.target.closest('code, input') && (getSelection().toString() || e.target.closest('input')))) e.preventDefault(); });
let saved = ''; try { saved = localStorage.getItem('vista') || ''; } catch {}
setMode(saved === 'comb');
Stage.load(redraw);
post('ready');
