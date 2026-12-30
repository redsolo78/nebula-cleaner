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
    x.fillStyle = k > .5 ? '#8fdcff' : '#3f5f9c';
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

/* ---------- Palco: ologramma, anelli, particelle ---------- */
const TAU = Math.PI * 2;
let sharp = null, frame = 0, holo = [], dust = [], sweep = 0, tilt = { x: 0, y: 0, tx: 0, ty: 0 }, born = 0;
const G = () => {
  const w = innerWidth - PANEL, h = innerHeight, r = Math.min(h * .335, w * .315);
  return { w, h, cx: w / 2, cy: h * .51, r1: r * .74, r2: r, core: r * .82 };
};
/* L'icona diventa una nuvola di punti, ognuno col colore del suo pixel, poi torna nitida */
const GRAIN = 80;
function points(img) {
  const n = GRAIN, c = el('canvas', { width: n, height: n }), x = c.getContext('2d', { willReadFrequently: true });
  x.imageSmoothingQuality = 'high';
  x.drawImage(img, 0, 0, n, n);
  const px = x.getImageData(0, 0, n, n).data;
  const out = [];
  for (let j = 0; j < n; j++) for (let i = 0; i < n; i++) {
    const k = (j * n + i) * 4;
    if (px[k + 3] < 90) continue;
    const lum = (px[k] * .3 + px[k + 1] * .6 + px[k + 2] * .1) / 255, a = Math.random() * TAU, far = .9 + Math.random() * 1.6;
    // i pixel scuri si schiariscono, altrimenti sparirebbero sul fondo
    const up = v => Math.round(v + (150 - v) * Math.max(0, .42 - lum));
    out.push({ u: (i + .5) / n - .5, v: (j + .5) / n - .5, z: (lum - .5) * .34, c: `rgb(${up(px[k])},${up(px[k + 1])},${up(px[k + 2])})`,
      su: Math.cos(a) * far, sv: Math.sin(a) * far, d: Math.random() * .45, vx: 0, vy: 0 });
  }
  return out;
}
function makeHolo(src) {
  const img = new Image(), app = S.app;
  img.onload = () => {
    if (S.app !== app) return;
    sharp = img;
    holo = points(img);
    born = performance.now(); redraw();
  };
  img.src = src;
}
/* Fine: le particelle si ricompongono nello spazio eliminato */
let finale = 0;
function celebrate(total) {
  const app = S.app;
  S.end = { t: performance.now() + (calm ? 0 : 350) };
  finale = setTimeout(() => {
    if (S.app !== app || !S.end) return;
    const n = 720, c = el('canvas', { width: n, height: n }), x = c.getContext('2d');
    x.textAlign = 'center'; x.fillStyle = '#e6f0ff';
    const font = px => { x.font = `300 ${px}px Saira, sans-serif`; };
    font(200); font(Math.min(200, 200 * (n * .94) / x.measureText(total).width));
    x.fillText(total, n / 2, n * .53);
    x.fillStyle = '#9db3da'; x.font = '400 62px Saira, sans-serif'; x.fillText('eliminati', n / 2, n * .68);
    S.end.ready = true;
    sharp = c;
    holo = [...holo.filter(p => p.free), ...points(c).map(p => ({ ...p, z: 0 }))];
    born = performance.now(); redraw();
  }, calm ? 0 : 750);
  redraw();
}
function layout() {
  const g = G();
  const ring = (list, r) => {
    if (!list.length) return;
    // lunghezza dell'arco in base al peso, compressa per lasciare visibili i piccoli
    const weight = list.map(i => Math.pow(Math.max(i.size, 4e3), .3)), sum = weight.reduce((a, b) => a + b, 0);
    const gap = Math.min(.07, 1.6 / list.length), room = TAU - gap * list.length, span = Math.min(room, .62 * list.length + .3);
    const order = list.map((_, i) => i).sort((a, b) => rng(list[a].path)() - rng(list[b].path)());
    let a = -Math.PI / 2 + (r === g.r2 ? .5 : 0), slack = (TAU - span) / list.length;
    for (const i of order) { const len = span * weight[i] / sum; list[i].a0 = a; list[i].a1 = a + len; list[i].r = r; a += len + slack; }
  };
  const marks = S.items.filter(i => i.layer !== 'top');
  ring(marks.filter(i => i.layer === 'user'), g.r1);
  ring(marks.filter(i => i.layer === 'system'), g.r2);
  // etichette in due colonne, collegate all'arco
  const max = Math.floor((g.h - 168) / 46), side = { l: [], r: [] };
  for (const it of [...marks].sort((a, b) => b.size - a.size)) {
    it.mid = (it.a0 + it.a1) / 2; it.lab = null;
    const s = Math.cos(it.mid) < 0 ? 'l' : 'r', o = s === 'l' ? 'r' : 'l';
    if (side[s].length < max) side[s].push(it); else if (it.node) it.node.hidden = true;
  }
  for (const s of ['l', 'r']) {
    const col = side[s].sort((a, b) => Math.sin(a.mid) * a.r - Math.sin(b.mid) * b.r), top = 100, bot = g.h - 84;
    let y = top - 46;
    for (const it of col) { it.ly = Math.max(y + 46, Math.min(bot, g.cy + Math.sin(it.mid) * it.r * 1.15)); y = it.ly; }
    let lim = bot + 46;
    for (const it of [...col].reverse()) { it.ly = Math.min(it.ly, lim - 46); lim = it.ly; }
    for (const it of col) if (it.node) {
      it.node.hidden = false; it.node.classList.toggle('right', s === 'r');
      it.node.style.top = it.ly - 19 + 'px';
      it.node.style.left = s === 'l' ? EDGE + 'px' : 'auto'; it.node.style.right = s === 'r' ? PANEL + EDGE + 'px' : 'auto';
      it.lab = { s, w: it.node.offsetWidth || 90 };
    }
  }
}
const tone = it => !it.on ? '#47639a' : it.tag === 'NAME' ? '#ffc56e' : '#8fdcff';
function paint(now) {
  frame = 0;
  const x = fit($('#stage'), innerWidth, innerHeight), g = G();
  if (S.view !== 'scan') return backdrop(x);
  let moving = false;
  tilt.x += (tilt.tx - tilt.x) * .12; tilt.y += (tilt.ty - tilt.y) * .12;
  if (Math.abs(tilt.tx - tilt.x) + Math.abs(tilt.ty - tilt.y) > .004) moving = true;

  // anelli e tacche
  x.lineWidth = 1; x.strokeStyle = '#2b4476';
  for (const r of [g.r1, g.r2]) { x.beginPath(); x.arc(g.cx, g.cy, r, 0, TAU); x.stroke(); }
  x.beginPath();
  for (let i = 0; i < 120; i++) { const a = i / 120 * TAU, l = i % 10 ? 4 : 9; x.moveTo(g.cx + Math.cos(a) * (g.r2 + 16), g.cy + Math.sin(a) * (g.r2 + 16)); x.lineTo(g.cx + Math.cos(a) * (g.r2 + 16 + l), g.cy + Math.sin(a) * (g.r2 + 16 + l)); }
  x.stroke();

  if (S.phase === 'scan' && S.percent != null) {
    S.shown += (S.percent - S.shown) * (calm ? 1 : .08);
    if (Math.abs(S.percent - S.shown) > .05) moving = true;
    const from = -Math.PI / 2, to = from + TAU * S.shown / 100;
    x.strokeStyle = '#8fdcff';
    x.globalAlpha = .16; x.lineWidth = 27; x.beginPath(); x.arc(g.cx, g.cy, g.r1, from, to); x.stroke();
    x.globalAlpha = 1; x.lineWidth = 13; x.beginPath(); x.arc(g.cx, g.cy, g.r1, from, to); x.stroke();
  }
  if (S.phase === 'scan' && !calm) {
    sweep = now / 520; moving = true;
    const f = x.createConicGradient ? x.createConicGradient(sweep, g.cx, g.cy) : null;
    if (f) { f.addColorStop(0, 'rgba(143,220,255,0)'); f.addColorStop(.8, 'rgba(143,220,255,0)'); f.addColorStop(1, 'rgba(143,220,255,.42)'); x.fillStyle = f; x.beginPath(); x.arc(g.cx, g.cy, g.r2, 0, TAU); x.arc(g.cx, g.cy, g.core * .72, 0, TAU, true); x.fill(); }
  }

  // a lavoro finito gli anelli rimasti vuoti si chiudono
  if (S.end) {
    const t = calm ? 1 : Math.min(1, Math.max(0, (now - S.end.t) / 1300)), e = 1 - Math.pow(1 - t, 3), from = -Math.PI / 2;
    if (t < 1) moving = true;
    x.strokeStyle = '#8fdcff';
    for (const [rad, w] of [[g.r1, 13], [g.r2, 3]]) {
      if (S.items.some(i => i.r === rad && i.state !== 'gone')) continue;
      x.globalAlpha = .16; x.lineWidth = w + 14; x.beginPath(); x.arc(g.cx, g.cy, rad, from, from + TAU * e); x.stroke();
      x.globalAlpha = 1; x.lineWidth = w; x.beginPath(); x.arc(g.cx, g.cy, rad, from, from + TAU * e); x.stroke();
    }
  }

  // archi
  for (const it of S.items) {
    if (it.r == null) continue;
    const goal = it.state === 'gone' ? 0 : 1;
    if (it.wait > 0) { it.wait--; moving = true; }
    else if (it.grow !== goal) { it.grow = calm ? goal : goal ? Math.min(1, it.grow + .035) : 0; moving = true; }
    if (!it.grow) continue;
    const e = 1 - Math.pow(1 - it.grow, 3), c = tone(it), half = (it.a1 - it.a0) / 2 * e, w = it.on ? 13 : 7;
    x.strokeStyle = c;
    if (it.on) { x.globalAlpha = .16; x.lineWidth = w + 14; x.beginPath(); x.arc(g.cx, g.cy, it.r, it.mid - half, it.mid + half); x.stroke(); }
    x.globalAlpha = 1; x.lineWidth = it.hot ? w + 8 : w;
    x.beginPath(); x.arc(g.cx, g.cy, it.r, it.mid - half, it.mid + half); x.stroke();
    if (it.state === 'bad') { x.strokeStyle = '#ff4f7b'; x.lineWidth = 2; x.beginPath(); x.arc(g.cx, g.cy, it.r + 13, it.mid - half, it.mid + half); x.stroke(); }
    if (it.lab && it.grow > .6) {
      const l = it.lab.s === 'l', ex = l ? EDGE + it.lab.w + 7 : g.w - EDGE - it.lab.w - 7;
      const sx = g.cx + Math.cos(it.mid) * (it.r + 9), sy = g.cy + Math.sin(it.mid) * (it.r + 9);
      const kx = l ? Math.min(sx - 6, Math.max(ex + 8, g.cx - g.r2 - 34)) : Math.max(sx + 6, Math.min(ex - 8, g.cx + g.r2 + 34));
      x.globalAlpha = it.hot ? 1 : .5; x.strokeStyle = c; x.lineWidth = 1;
      x.beginPath(); x.moveTo(sx, sy); x.lineTo(kx, it.ly); x.lineTo(ex, it.ly); x.stroke(); x.globalAlpha = 1;
    }
  }

  // ologramma
  const age = calm ? 9 : (now - born) / 1000, size = g.core * (S.end?.ready ? 1.5 : 1), dot = size / GRAIN * .8;
  if (holo.length && age < 2.1) moving = true;
  // a riposo si vede l'icona vera; tenendo premuto torna a sgretolarsi
  const solid = holo.length && !holo[holo.length - 1].free ? Math.min(1, Math.max(0, (age - 1.45) / .5)) * (1 - Math.min(1, (S.charge || 0) * 4)) : 0;
  if (solid) {
    x.globalAlpha = solid; x.imageSmoothingQuality = 'high';
    x.drawImage(sharp, g.cx - size / 2 + tilt.x * 3, g.cy - size / 2 + tilt.y * 3, size, size);
  }
  if (solid < 1) for (const p of holo) {
    if (p.free) {
      p.vx *= .985; p.vy *= .985; p.x += p.vx; p.y += p.vy; p.life -= .011;
      if (p.life <= 0) continue;
      moving = true; x.globalAlpha = Math.min(1, p.life * 1.4); x.fillStyle = p.c; x.fillRect(p.x, p.y, dot, dot); continue;
    }
    const t = Math.min(1, Math.max(0, (age - p.d) / 1.05)), e = 1 - Math.pow(1 - t, 4);
    const jit = S.charge ? (Math.random() - .5) * S.charge * 13 : 0;
    p.x = g.cx + (p.u * e + p.su * (1 - e)) * size + p.z * tilt.x * size * .5 + jit;
    p.y = g.cy + (p.v * e + p.sv * (1 - e)) * size + p.z * tilt.y * size * .5 + (S.charge ? (Math.random() - .5) * S.charge * 13 : 0);
    x.globalAlpha = (.25 + .75 * e) * (1 - solid); x.fillStyle = p.c; x.fillRect(p.x - dot / 2, p.y - dot / 2, dot, dot);
  }
  holo = holo.filter(p => !p.free || p.life > 0);
  if (S.charge) moving = true;

  for (const p of dust) { p.x += p.vx; p.y += p.vy; p.vx *= .97; p.vy *= .97; p.life -= .017; x.globalAlpha = Math.max(0, p.life); x.fillStyle = p.c; x.fillRect(p.x, p.y, p.s, p.s); }
  dust = dust.filter(p => p.life > 0);
  if (dust.length) moving = true;
  x.globalAlpha = 1;
  if (moving) redraw();
}
/* Gli stessi anelli stanno già dietro l'app scelta nella schermata iniziale */
function backdrop(x) {
  if (C.on) return;
  const cx = innerWidth / 2, k = (innerHeight - 296) / 2, cy = 78 + k, tick = k * .93;
  x.strokeStyle = '#1d3463'; x.lineWidth = 1;
  for (const r of [k * .68, k * .87]) { x.beginPath(); x.arc(cx, cy, r, 0, TAU); x.stroke(); }
  x.beginPath();
  for (let i = 0; i < 120; i++) { const a = i / 120 * TAU, l = i % 10 ? 4 : 9; x.moveTo(cx + Math.cos(a) * tick, cy + Math.sin(a) * tick); x.lineTo(cx + Math.cos(a) * (tick + l), cy + Math.sin(a) * (tick + l)); }
  x.stroke();
}
function redraw() { if (!frame) frame = requestAnimationFrame(paint); }
function shatter(it) {
  if (calm || it.r == null) return;
  const g = G(), n = Math.min(90, 14 + Math.round((it.a1 - it.a0) * 70)), c = tone(it);
  for (let i = 0; i < n; i++) {
    const a = it.a0 + (it.a1 - it.a0) * Math.random(), r = it.r + (Math.random() - .5) * 14, v = 1 + Math.random() * 4.5;
    dust.push({ x: g.cx + Math.cos(a) * r, y: g.cy + Math.sin(a) * r, vx: Math.cos(a) * v, vy: Math.sin(a) * v, s: 1.5 + Math.random() * 2.5, life: .6 + Math.random() * .6, c });
  }
}
function disintegrate() {
  if (calm) { holo = []; return; }
  const g = G();
  for (const p of holo) {
    const a = Math.atan2(p.y - g.cy, p.x - g.cx) + .7, v = 1 + Math.random() * 6;
    p.free = true; p.life = .5 + Math.random() * 1; p.vx = Math.cos(a) * v; p.vy = Math.sin(a) * v;
  }
}
addEventListener('pointermove', e => {
  if (S.view !== 'scan' || calm) return;
  const g = G(); tilt.tx = Math.max(-1, Math.min(1, (e.clientX - g.cx) / g.cx)); tilt.ty = Math.max(-1, Math.min(1, (e.clientY - g.cy) / g.cy)); redraw();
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
  S.app = { path: m.path, name: m.name, icon: m.icon }; S.items = []; S.running = ''; S.kill = false; S.words = null; S.percent = null; S.shown = 0; S.phase = 'scan'; $('#percent').hidden = true; S.charge = 0; S.nofda = false; S.end = null; clearTimeout(finale); $('#legend').hidden = false; $('#undo').hidden = true;
  dust = []; holo = [];
  $('#labels').className = orph() ? 'orph' : '';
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
  for (const [type, ...f] of m.rows) {
    if (type === 'OWNER') owner.set(f[0], f[1]);
    if (type === 'RUNNING') S.running = f[0];
    if (type !== 'ITEM') continue;
    const [tag, size, ...rest] = f, path = rest.join('\t');
    const layer = tag === 'APP' || tag === 'COPY' ? 'top' : path.startsWith(S.home + '/') || path.startsWith('/var/folders/') ? 'user' : 'system';
    S.items.push({ tag, path, size: +size || 0, layer, owner: owner.get(path), on: !orph() && (tag === 'APP' || tag === 'BID'), grow: 0, wait: 0, state: '' });
  }
  if (!m.rows.some(r => r[0] === 'END')) return scanFailed(m.log);
  S.phase = 'choose';
  S.items.sort((a, b) => b.size - a.size);
  S.items.forEach((it, i) => {
    it.wait = calm ? 0 : 10 + Math.min(i, 24) * 3;
    if (it.layer === 'top') return;
    it.node = el('button', { className: 'tag' + (it.tag === 'NAME' ? ' doubt' : ''), title: tilde(it.path) }, el('b', { textContent: it.owner || labelOf(it.path) }), bytes(it.size));
    it.node.style.animationDelay = calm ? '0s' : (.45 + Math.min(i, 24) * .05) + 's';
    it.node.onclick = () => toggle(it);
    hover(it.node, it);
    $('#labels').append(it.node);
  });
  $('#panel footer').hidden = false;
  drawList(); layout(); refresh(); redraw();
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
  const set = v => () => { if (it.hot === v) return; it.hot = v; it.node?.classList.toggle('hot', v); it.row?.classList.toggle('hot', v); redraw(); };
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
  if (!S.groups.length) return;
  const pick = (text, test) => el('button', { textContent: text, onclick: () => { if (S.phase !== 'choose') return; S.items.forEach(i => { i.on = test(i); }); refresh(); redraw(); } });
  list.append(el('div', { className: 'picks' }, pick('Seleziona le sicure', i => i.tag === 'BID'), pick('Nessuna', () => false)));
  for (const g of S.groups) {
    g.box = el('input', { type: 'checkbox' });
    g.box.setAttribute('aria-label', g.name);
    g.box.onclick = e => { e.stopPropagation(); if (S.phase !== 'choose') { e.preventDefault(); return; } const v = !g.items.every(i => i.on); g.items.forEach(i => { i.on = v; }); refresh(); redraw(); };
    const doubts = g.items.filter(i => i.tag === 'NAME').length;
    const text = many(g.items.length, 'un elemento', 'elementi') + (g.doubt ? ', da controllare' : doubts ? `, ${doubts} da controllare` : '');
    const d = el('details', {}, el('summary', {}, g.box, el('div', {}, el('strong', { textContent: g.name, title: g.name }), el('small', { textContent: text, className: g.doubt ? 'doubt' : '' })), el('em', { textContent: bytes(g.size) })));
    for (const it of g.items) d.append(itemRow(it));
    list.append(d);
  }
}
function itemRow(it) {
  it.box = el('input', { type: 'checkbox' });
  it.box.onchange = () => toggle(it);
  it.info = el('em', { textContent: bytes(it.size) });
  const name = it.layer === 'top' ? it.path.split('/').pop() : labelOf(it.path);
  it.row = el('label', { className: 'item' }, it.box, el('div', {}, el('strong', { textContent: name }), el('code', { textContent: tilde(it.path) })), it.info);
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
  for (const it of S.items) { it.box.checked = it.on; it.node?.setAttribute('aria-pressed', it.on); }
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
  btn.querySelector('span').textContent = on.length ? `Estirpa ${bytes(total)}` : S.items.length ? 'Scegli cosa eliminare' : 'Niente da eliminare';
  $('#hint').textContent = $('#trash').checked ? 'Tieni premuto. Tutto va nel Cestino, tranne cache e log.' : `Tieni premuto. ${gone_app() ? 'I' : "L'app va nel Cestino, i"} dati vengono cancellati per sempre.`;
  $('#keep-row').hidden = $('#trash-row').hidden = false;
}

/* Tieni premuto: è la conferma */
{
  const btn = $('#pull'); let t0 = 0, raf = 0;
  const HOLD = 1100;
  const stop = () => { if (!t0) return; t0 = 0; cancelAnimationFrame(raf); btn.style.setProperty('--p', 0); S.charge = 0; };
  const step = now => {
    if (!t0) return;
    const p = Math.min(1, (now - t0) / HOLD);
    btn.style.setProperty('--p', p); if (!calm) { S.charge = p; redraw(); }
    if (p === 1) { stop(); pull(); } else raf = requestAnimationFrame(step);
  };
  const start = () => { if (S.phase !== 'choose' || btn.disabled || t0) return; t0 = performance.now(); raf = requestAnimationFrame(step); };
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
  $('#pull').disabled = true; $('#pull span').textContent = 'Sto estirpando';
  $('#keep-row').hidden = $('#trash-row').hidden = true; $('#hint').textContent = 'Non chiudere Estirpa.';
  note('');
  S.items.forEach(i => { i.box.disabled = true; });
  if (!calm) { S.charge = .22; redraw(); }
  post('delete', { path: S.app.path, items: S.items.filter(i => i.on).map(i => i.path), kill: S.kill, keep: $('#keep').checked, trash: $('#trash').checked });
}
function progress([type, path]) {
  if (type === 'NOFDA') { S.nofda = true; return; }
  const it = S.items.find(i => i.path === path);
  if (!it) return;
  if (type === 'REMOVED' || type === 'TRASHED') {
    it.state = 'gone'; it.how = type; it.row.classList.add('ok'); it.info.textContent = type === 'TRASHED' ? 'Nel Cestino' : 'Cancellata';
    it.node?.classList.add('gone'); shatter(it);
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
  if (app ? app.state === 'gone' : gone.length) { disintegrate(); celebrate(bytes(gone.reduce((t, i) => t + i.size, 0))); $('#legend').hidden = !left.length; $('#back').hidden = true; }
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
  S.phase = 'idle'; S.app = null; S.items = []; S.end = null; clearTimeout(finale); holo = []; dust = [];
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
  if (H.id) text.textContent = 'Rimetto i file al loro posto. Non chiudere Estirpa.';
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
window.estirpa = {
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
        $('#access-state').textContent = m.ok ? 'Permesso azzerato. Ora apri le Impostazioni e aggiungi Estirpa con +.' : 'Non riesco ad azzerarlo. In Impostazioni togli Estirpa con − e aggiungila di nuovo con +.';
        break;
    }
  }
};
addEventListener('resize', () => { turn(); if (S.view === 'scan' && S.phase !== 'scan') layout(); redraw(); });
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
addEventListener('contextmenu', e => e.preventDefault());
let saved = ''; try { saved = localStorage.getItem('vista') || ''; } catch {}
setMode(saved === 'comb');
post('ready');
