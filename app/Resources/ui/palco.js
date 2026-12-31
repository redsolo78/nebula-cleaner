'use strict';
/* Palco: compone in tempo reale le scene già calcolate.
   Ogni scena ha uno strato con la luce d'ambiente e uno con la sola luce degli elettrodi,
   così ognuno si accende, si spegne e cambia colore da solo. */
const FIELD = { w: 1180, h: 720, x: 470, y: 360 };        // campo delle immagini e punto centrale
const WIDE = {
  led: [[349.8,254.3],[588.7,208.7],[363.1,403.4],[685.8,319.5],[632.2,445.9],[464.1,503.3],[479.7,213.6],[694.7,359.1],[548.8,498.9],[389.2,213.4]],
  chip: [[506.29,311.3],[594.03,309.42],[600.19,398.2],[511.56,401.32]]
};
const NEAR = {
  led: [[254.8,197.3],[605.6,140],[288.7,435.4],[751.1,306.7],[687.1,498.3],[447.8,595.8],[451.6,140],[748.4,370.9],[571.1,584.6],[290.5,153.1]],
  chip: [[509.34,285.86],[641.01,283.14],[657.84,420.63],[524.24,427.83]]
};
/* Dove sta l'etichetta di ogni elettrodo: lato, altezza (e x per quelle in alto) */
const SLOTS = {
  wide: [['l', 100], ['r', 94], ['l', 414], ['r', 150], ['r', 440], ['l', 496], ['t', 86, 214], ['r', 326], ['r', 496], ['l', 140]],
  near: [['l', 190], ['r', 96], ['l', 418], null, ['r', 476], ['l', 500], ['t', 20, 180], null, null, null]
};
const ICE = [.12, .62, 1], AMBER = [1, .36, .03], RED = [1, .03, .10];

const Stage = (() => {
  const canvas = document.querySelector('#stage'), lines = document.querySelector('#lines');
  const gl = canvas.getContext('webgl2', { alpha: false, antialias: false, powerPreference: 'low-power' });
  const V = { z: 0, scan: 0, dim: 0, amb: 0, cx: null, cy: 0, s: 1, chip: 0, tint: [0, 0, 0], leds: Array.from({ length: 10 }, () => ({ k: 0, c: [...ICE], flash: 0 })), beam: 0, tx: 0, ty: 0, mx: 0, my: 0 };
  const tex = {}, SIZE = 512, face = document.createElement('canvas'); face.width = face.height = SIZE;
  let prog = null, U = {}, ready = false;

  const VS = `#version 300 es
  in vec2 p; void main(){ gl_Position = vec4(p, 0., 1.); }`;
  const FS = `#version 300 es
  precision highp float;
  uniform sampler2D tVuota, tNotte, tAmbra, tLuci, tVicino, tVicinoluci, tFace;
  uniform vec2 size, wideC, nearC, chipC; uniform float dpr, wideS, nearS, scan, near, amb, dim, soft, chip, noise, beam, right;
  uniform vec2 ledW[10], ledN[10]; uniform vec3 ledC[10], glow; uniform mat3 chipW, chipN;
  out vec4 o;
  const vec2 F = vec2(${FIELD.w}., ${FIELD.h}.);
  vec3 un(vec3 e){ return pow(e, vec3(2.8)) * 8.; }
  vec3 look(sampler2D t, vec2 q, float b){ return un(texture(t, clamp(q / F, .001, .999), b).rgb); }
  // la luce di uno strato divisa fra gli elettrodi in base alla distanza
  vec3 lamps(sampler2D t, vec2 q, vec2 at[10], float b){
    vec3 l = look(t, q, b), c = vec3(0.); float sum = 0.;
    for (int i = 0; i < 10; i++) { vec2 d = q - at[i]; float w = 1. / pow(dot(d, d) + 60., 3.); sum += w; c += ledC[i] * w; }
    return l * c / sum;
  }
  vec3 screen(mat3 m, vec2 q, float px){
    vec3 h = m * vec3(q, 1.); vec2 u = h.xy / h.z, d = abs(u - .5) - (.5 - .165);
    float r = length(max(d, 0.)) + min(max(d.x, d.y), 0.) - .165, a = smoothstep(px, -px, r);
    if (a <= 0. || h.z == 0.) return vec3(0.);
    u.x += (noise > 0. ? (fract(sin(floor(u.y * 34.) * 91.7 + floor(noise * 60.)) * 4375.5) - .5) * .16 * noise : 0.);
    vec3 c = pow(texture(tFace, u).rgb, vec3(2.2));
    c *= .90 + .10 * sin(u.y * 520.);
    if (beam >= 0.) c *= .45 + 1.2 * exp(-pow((u.y - fract(beam * 1.7)) * 7., 2.));
    return c * a * chip * 1.9;
  }
  void main(){
    vec2 s = vec2(gl_FragCoord.x, size.y * dpr - gl_FragCoord.y) / dpr, q = (s - wideC) / wideS + vec2(${FIELD.x}., ${FIELD.y}.), n = (s - nearC) / nearS + vec2(${FIELD.x}., ${FIELD.y}.);
    vec3 a = vec3(0.), c;
    if (scan < 1.) a += look(tVuota, q, soft) * (1. - scan);
    if (scan > 0.) {
      vec3 v = vec3(0.);
      if (near < 1.) {
        c = amb < 1. ? look(tNotte, q, 0.) : vec3(0.);
        if (amb > 0.) c = mix(c, look(tAmbra, q, 0.), amb);
        c *= 1. + glow * 1.6 * exp(-pow(length(q - vec2(553., 355.)) / 78., 2.)) * chip;
        if (beam >= 0.) { float x = (q.x - mix(250., 720., .5 - .5 * cos(beam * 3.1))) / 22.; c += c * vec3(.5, 1.7, 2.4) * exp(-x * x) * step(150., q.y) * smoothstep(560., 480., q.y); }
        c += lamps(tLuci, q, ledW, 0.) + screen(chipW, q, .012);
        v += c * (1. - near);
      }
      if (near > 0.) {
        c = look(tVicino, n, 0.);
        c *= 1. + glow * 1.6 * exp(-pow(length(n - vec2(583., 354.)) / 118., 2.)) * chip;
        c += lamps(tVicinoluci, n, ledN, 0.) + screen(chipN, n, .009);
        v += c * near;
      }
      a += v * scan;
    }
    vec2 u = s / size;
    vec3 hz = mix(vec3(.020, .032, .040), vec3(.050, .024, .009), amb * scan);
    a = a * .97 * (1. - dim) + hz * (.35 + .9 * u.y * u.y);
    vec3 z = a * .62; z = clamp(z * (2.51 * z + .03) / (z * (2.43 * z + .59) + .14), 0., 1.);
    float L = (z.r + z.g + z.b) / 3.;
    z += mix(vec3(-.010, .004, .014), vec3(.012, 0., -.008), amb * scan) * pow(1. - L, 3.); L = (z.r + z.g + z.b) / 3.; z = L + (z - L) * 1.04;
    vec2 e = vec2((s.x - chipC.x) / size.x * 1.15, (u.y - .5) * 1.2);
    z *= 1. - .42 * pow(clamp(length(e) - .32, 0., 1.), 1.3);
    z = pow(clamp(z, 0., 1.), vec3(1. / 2.2));
    vec2 g = floor(gl_FragCoord.xy); float r = fract(sin(dot(g, vec2(12.9898, 78.233))) * 43758.5453) + fract(sin(dot(g, vec2(39.346, 11.135))) * 24634.6345) - 1.;
    o = vec4(z + r * .016 * (1. - .5 * z), 1.);
  }`;

  function build() {
    const make = (type, src) => { const s = gl.createShader(type); gl.shaderSource(s, src); gl.compileShader(s); if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(s)); return s; };
    prog = gl.createProgram(); gl.attachShader(prog, make(gl.VERTEX_SHADER, VS)); gl.attachShader(prog, make(gl.FRAGMENT_SHADER, FS)); gl.linkProgram(prog); gl.useProgram(prog);
    for (let i = 0; i < gl.getProgramParameter(prog, gl.ACTIVE_UNIFORMS); i++) { const n = gl.getActiveUniform(prog, i).name; U[n.replace('[0]', '')] = gl.getUniformLocation(prog, n); }
    gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer()); gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);
    const p = gl.getAttribLocation(prog, 'p'); gl.enableVertexAttribArray(p); gl.vertexAttribPointer(p, 2, gl.FLOAT, false, 0, 0);
  }
  const units = ['vuota', 'notte', 'ambra', 'luci', 'vicino', 'vicinoluci', 'face'];
  function upload(name, img) {
    if (!gl) return;
    gl.activeTexture(gl.TEXTURE0 + units.indexOf(name));
    tex[name] = tex[name] || gl.createTexture(); gl.bindTexture(gl.TEXTURE_2D, tex[name]);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, img); gl.generateMipmap(gl.TEXTURE_2D);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR); gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE); gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
  }
  /* Matrice che porta i quattro angoli dello schermo del chip nel quadrato 0..1 */
  function quad([a, b, c, d]) {
    const dx1 = b[0] - c[0], dx2 = d[0] - c[0], dy1 = b[1] - c[1], dy2 = d[1] - c[1], sx = a[0] - b[0] + c[0] - d[0], sy = a[1] - b[1] + c[1] - d[1], k = dx1 * dy2 - dx2 * dy1;
    const g = (sx * dy2 - dx2 * sy) / k, h = (dx1 * sy - sx * dy1) / k;
    const m = [b[0] - a[0] + g * b[0], d[0] - a[0] + h * d[0], a[0], b[1] - a[1] + g * b[1], d[1] - a[1] + h * d[1], a[1], g, h, 1];
    const [A, B, C, D, E, F, G, H, I] = m, det = A * (E * I - F * H) - B * (D * I - F * G) + C * (D * H - E * G);
    const v = [E * I - F * H, C * H - B * I, B * F - C * E, F * G - D * I, A * I - C * G, C * D - A * F, D * H - E * G, B * G - A * H, A * E - B * D].map(x => x / det);
    return new Float32Array([v[0], v[3], v[6], v[1], v[4], v[7], v[2], v[5], v[8]]);
  }
  const chipW = quad(WIDE.chip), chipN = quad(NEAR.chip);

  /* Lo schermo del chip: l'icona vera dell'app, oppure lo spazio eliminato */
  function setFace(draw) {
    const x = face.getContext('2d', { willReadFrequently: true });
    x.setTransform(1, 0, 0, 1, 0, 0); x.globalAlpha = 1; x.clearRect(0, 0, SIZE, SIZE); draw(x, SIZE);
    const t = document.createElement('canvas'); t.width = t.height = 8; const y = t.getContext('2d', { willReadFrequently: true }); y.drawImage(face, 0, 0, 8, 8);
    const px = y.getImageData(0, 0, 8, 8).data, sum = [0, 0, 0]; for (let i = 0; i < px.length; i += 4) for (let j = 0; j < 3; j++) sum[j] += Math.pow(px[i + j] / 255, 2.2) / 64;
    V.tint = sum; if (ready) upload('face', face);
  }
  function icon(img) {
    setFace((x, n) => {
      // Le icone di macOS hanno un bordo vuoto: se la forma è il solito quadrato la ingrandisco fino a riempire lo schermo
      x.drawImage(img, 0, 0, n, n);
      const solid = (u, v) => x.getImageData(Math.round(u * n), Math.round(v * n), 1, 1).data[3] > 200;
      const full = solid(.13, .5) && solid(.87, .5) && solid(.5, .13) && solid(.5, .87) && solid(.17, .17) && solid(.83, .83);
      const t = document.createElement('canvas'); t.width = t.height = 1; const y = t.getContext('2d'); y.drawImage(face, 0, 0, 1, 1); const [r, g, b] = y.getImageData(0, 0, 1, 1).data;
      x.fillStyle = `rgb(${r * .3 + 8},${g * .3 + 12},${b * .3 + 18})`; x.fillRect(0, 0, n, n);
      const k = full ? 1.25 : 1.02; x.imageSmoothingQuality = 'high'; x.drawImage(img, n * (1 - k) / 2, n * (1 - k) / 2, n * k, n * k);
    });
  }
  function text(big, small) {
    setFace((x, n) => {
      const f = x.createLinearGradient(0, 0, 0, n); f.addColorStop(0, '#0b3f52'); f.addColorStop(1, '#062430'); x.fillStyle = f; x.fillRect(0, 0, n, n);
      x.textAlign = 'center'; x.fillStyle = '#e9fbff'; let px = 190;
      do { x.font = `600 ${px}px Saira, sans-serif`; px -= 6; } while (px > 40 && x.measureText(big).width > n * .82);
      x.fillText(big, n / 2, n * .55); x.fillStyle = '#7fe3ff'; x.font = '500 58px Saira, sans-serif'; x.fillText(small, n / 2, n * .72);
    });
  }

  const ease = (v, to, k, still) => still || Math.abs(to - v) < .002 ? to : v + (to - v) * k;
  /* Un fotogramma. G dice cosa si vuole vedere; torna vero finché qualcosa si muove */
  function draw(G, now) {
    const w = innerWidth, h = innerHeight, d = Math.min(2, devicePixelRatio || 1), still = G.calm, was = JSON.stringify([V.z, V.scan, V.amb, V.cx, V.cy, V.s, V.dim, V.chip, V.mx, V.my]);
    const cx = G.scan ? (w - G.panel) / 2 : w / 2, cy = G.scan ? h / 2 : h * .43;
    const s = Math.max(cx / FIELD.x, (w - cx) / (FIELD.w - FIELD.x), cy / FIELD.y, (h - cy) / (FIELD.h - FIELD.y), Math.min((G.scan ? w - G.panel : w * .62) / 554, h / 580));
    const jump = still || V.cx == null || V.w !== w || V.h !== h; V.w = w; V.h = h;
    V.cx = jump ? cx : Math.abs(cx - V.cx) < .3 ? cx : V.cx + (cx - V.cx) * .11; V.cy = jump ? cy : Math.abs(cy - V.cy) < .3 ? cy : V.cy + (cy - V.cy) * .11; V.s = jump ? s : ease(V.s, s, .11);
    const from = V.scan; V.scan = ease(V.scan, G.scan ? 1 : 0, .085, still); V.z = ease(V.z, G.near ? 1 : 0, .065, still); V.dim = ease(V.dim, G.dim, .12, still); V.chip = ease(V.chip, G.chip, .08, still);
    if (G.scan) V.amb = from < .1 ? +!!G.amb : ease(V.amb, G.amb ? 1 : 0, .1, still);
    V.mx = ease(V.mx, V.tx, .08, still); V.my = ease(V.my, V.ty, .08, still);
    let moving = was !== JSON.stringify([V.z, V.scan, V.amb, V.cx, V.cy, V.s, V.dim, V.chip, V.mx, V.my]) || G.beam || G.noise > 0;
    V.leds.forEach((l, i) => {
      const t = G.leds[i] || { k: 0, c: ICE };
      let k = t.k; if (G.beam && !still) k = Math.max(0, Math.sin(now / 260 - i * 2.1)) ** 6 * .9;
      if (Math.abs(k - l.k) > .004) { l.k = still ? k : l.k + (k - l.k) * .16; moving = true; } else l.k = k;
      for (let j = 0; j < 3; j++) l.c[j] = still ? t.c[j] : l.c[j] + (t.c[j] - l.c[j]) * .2;
      if (l.flash > .01) { l.flash *= .9; moving = true; } else l.flash = 0;
    });
    if (!gl || !ready) return moving;
    const W = Math.round(w * d), H = Math.round(h * d); if (canvas.width !== W || canvas.height !== H) { canvas.width = W; canvas.height = H; }
    gl.viewport(0, 0, W, H);
    // avvicinandosi il chip resta fermo sullo schermo e le due inquadrature si fondono
    const T = view(), f = (n, v) => gl.uniform1f(U[n], v), f2 = (n, x, y) => gl.uniform2f(U[n], x, y);
    f2('size', w, h); f('dpr', d); f2('wideC', ...T.wideC); f('wideS', T.wideS); f2('nearC', ...T.nearC); f('nearS', T.nearS); f2('chipC', V.cx, V.cy);
    f('scan', V.scan); f('near', T.near); f('amb', V.amb); f('dim', V.dim); f('soft', G.soft || 0); f('chip', V.chip); f('noise', still ? 0 : G.noise || 0); f('beam', G.beam && !still ? now / 2600 % 1e4 : -1);
    gl.uniform2fv(U.ledW, WIDE.led.flat()); gl.uniform2fv(U.ledN, NEAR.led.flat()); gl.uniform3fv(U.ledC, V.leds.flatMap(l => l.c.map(c => c * l.k + l.flash * 2.2))); gl.uniform3fv(U.glow, V.tint);
    gl.uniformMatrix3fv(U.chipW, false, chipW); gl.uniformMatrix3fv(U.chipN, false, chipN);
    units.forEach((n, i) => gl.uniform1i(U['t' + n[0].toUpperCase() + n.slice(1)], i));
    gl.drawArrays(gl.TRIANGLES, 0, 3);
    return moving;
  }
  function view() {
    const z = V.z * V.z * (3 - 2 * V.z), k = Math.pow(1.5 - .2 * V.amb, z), x = V.cx + V.mx * 5, y = V.cy + V.my * 4, s = V.s;
    const px = x + (83 + 30 * z) * s, py = y + (-5 - 1 * z) * s, near = V.amb > .5 ? 0 : Math.min(1, Math.max(0, (z - .3) / .5));   // da vicino esiste solo la scena notturna
    return { near, wideS: s * k, wideC: [px - 83 * s * k, py + 5 * s * k], nearS: s * k / 1.5, nearC: [px - 113 * s * k / 1.5, py + 6 * s * k / 1.5] };
  }
  /* Posizione sullo schermo di un elettrodo */
  function at(i, close) {
    const T = view(), [q, c, s] = close ? [NEAR.led[i], T.nearC, T.nearS] : [WIDE.led[i], T.wideC, T.wideS];
    return [c[0] + (q[0] - FIELD.x) * s, c[1] + (q[1] - FIELD.y) * s];
  }
  function load(done) {
    if (!gl) return;
    try { build(); } catch (e) { console.error(e); return; }
    const names = units.slice(0, 6), kept = {}; let left = names.length;
    for (const n of names) { const i = kept[n] = new Image(); i.onload = () => { upload(n, i); delete SCENE[n]; if (!--left) { upload('face', face); ready = true; done(); } }; i.src = SCENE[n]; }
    // se macOS toglie la scheda grafica all'app, si ricomincia da capo senza toccare il resto
    canvas.addEventListener('webglcontextlost', e => { e.preventDefault(); ready = false; });
    canvas.addEventListener('webglcontextrestored', () => { for (const n in tex) delete tex[n]; build(); for (const n of names) upload(n, kept[n]); upload('face', face); ready = true; done(); });
  }
  return { V, draw, at, load, icon, text, view, lines, get ready() { return ready; }, flash: i => { V.leds[i].flash = 1; } };
})();
