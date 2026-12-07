// S5 parity (METAL-PORT.md, sections 4.2 S5 and 5.1): the page's own runtime.js, flight.js and lighting.js against the
// Swift port (Aquarium.swift, Flight.swift, Lighting.swift).
//   1. Pure functions on 200 seeded random inputs each (1e-9): flight plan / sample / ceiling / canLand / settle,
//      updateRoadTraffic, createArrivalWalls, arrivalFrame, landing.admit / frame / envelope, and the V8 sort order the
//      port reproduces for `sort(() => live.rand() - .5)`.
//   2. The fixture scenario: 30 workers, 60 journal lines, 120 s at 1/60 s. The JS side is the real main.js (under
//      stub-webgl.mjs, as bake.mjs runs it), the page's viz.html declarations and live modules (as s4-state-parity.mjs
//      cuts them out) and the real runtime.js; only the browser, WebGL drawing, the capture response, celebrations and
//      district work (S7) are stubs. Compared every step: live.rand() calls, overflow, queue, each taxi's state, cargo,
//      position (1e-6) and slot; every 30th step the painter call stream (name + arguments, 1e-4) and traffic[308];
//      landing moments (±1 step). The first divergence is printed.
//      Review round 1: owned landing slots (patrol) on two territories, a closed and a dim project, a /city refresh at
//      step 3600 (one more project closed, one dimmed), streams at steps 0 and 7 mod 30.
//   --reduce runs the scenario alone with reduced motion: matchMedia('(prefers-reduced-motion: reduce)') matches on the
//      JS side, LiveState reduceMotion is true on the Swift side.
// Usage: node viz/saver/tests/s5-sim-parity.mjs [--bin <s5-dump>] [--perturb plan|arrival|line|sign] [--reduce] [--keep]
// Exit 0 when every check passes. A perturbation changes one input on the Swift side and must make a check fail;
// s5-offscreen.sh also builds mutated copies of the port (--bin) that must fail.
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';
import { ensureVmModules, loadCity } from '../metal/stub-webgl.mjs';

// The page runs in Chrome, whose sort (V8 array-sort.tq as of Chrome 158) takes fewer than 16 elements through a binary
// insertion from the second element, without Node's natural-run pass; from 16 to 63 both agree (S8 sort check). A random
// comparator (bolts) makes the difference visible in live.rand(), so the page's vm and the sort check sort short arrays so.
// Chrome itself is checked against the saver's v8Sort by s8-sort-check (s8-offscreen.sh), not here: this suite runs Node only.
function chromeShortSort(a, compare) {
  for (let start = 1; start < a.length; start++) {
    const pivot = a[start]; let left = 0, right = start;
    while (left < right) { const mid = left + ((right - left) >> 1); if (+compare(pivot, a[mid]) < 0) right = mid; else left = mid + 1; }
    for (let p = start; p > left; p--) a[p] = a[p - 1];
    a[left] = pivot;
  }
  return a;
}

ensureVmModules();
const here = path.dirname(fileURLToPath(import.meta.url));
const viz = path.resolve(here, '../..');
const args = process.argv.slice(2);
const opt = k => { const i = args.indexOf(k); return i >= 0 ? args[i + 1] : null; };
const perturb = opt('--perturb') || '', reduce = args.includes('--reduce');
const read = p => fs.readFileSync(path.join(viz, p), 'utf8');
const json = p => JSON.parse(read(p));
const gl = path.join(viz, 'assets/gl');
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 's5-parity-'));

// ---- the Swift binary and sim.json ------------------------------------------------------------------------------------
let bin = opt('--bin');
if (!bin) {
  bin = path.join(tmp, 's5-dump');
  const files = [...fs.readdirSync(path.join(viz, 'saver')).filter(f => f.endsWith('.swift')).map(f => `saver/${f}`),
    ...fs.readdirSync(path.join(viz, 'saver/metal')).filter(f => f.endsWith('.swift')).map(f => `saver/metal/${f}`), 'saver/tests/s5-dump.swift'];
  execFileSync('swiftc', ['-O', '-swift-version', '5', '-parse-as-library', '-target', `${os.arch() === 'arm64' ? 'arm64' : 'x86_64'}-apple-macos13`,
    '-module-name', 'DelamainLive', ...['ScreenSaver', 'QuartzCore', 'AppKit', 'CoreImage', 'IOKit', 'Metal'].flatMap(f => ['-framework', f]),
    ...files, '-o', bin], { cwd: viz, stdio: 'inherit' });
}
execFileSync(process.execPath, [path.join(viz, 'saver/metal/bake.mjs'), gl, tmp], { stdio: ['ignore', 'ignore', 'inherit'] });
const simPath = path.join(tmp, 'sim.json');

// ---- comparing ---------------------------------------------------------------------------------------------------------
let failures = 0;
const results = [];
function check(name, firstDiff) {
  if (reduce) name = 'reduced motion: ' + name;
  results.push(name);
  if (firstDiff) { failures++; console.log(`FAIL ${name}: ${firstDiff}`); } else console.log(`PASS ${name}`);
}
/** Numbers as the Swift side writes them: NaN and the infinities as strings. */
const N = v => Number.isNaN(v) ? 'NaN' : v === Infinity ? 'Inf' : v === -Infinity ? '-Inf' : v;
function diff(a, b, tol, at = '') {
  if (typeof a === 'number' && typeof b === 'number') return Math.abs(a - b) <= tol ? null : `${at}: JS ${a} vs Swift ${b} (|Δ| ${Math.abs(a - b).toExponential(2)})`;
  if (Array.isArray(a) || Array.isArray(b)) {
    if (!Array.isArray(a) || !Array.isArray(b) || a.length !== b.length) return `${at}: JS ${JSON.stringify(a)?.slice(0, 240)} vs Swift ${JSON.stringify(b)?.slice(0, 240)}`;
    for (let i = 0; i < a.length; i++) { const d = diff(a[i], b[i], tol, `${at}[${i}]`); if (d) return d; }
    return null;
  }
  if (a && b && typeof a === 'object' && typeof b === 'object') {
    for (const k of [...new Set([...Object.keys(a), ...Object.keys(b)])].sort()) { const d = diff(a[k], b[k], tol, `${at}.${k}`); if (d) return d; }
    return null;
  }
  return a === b ? null : `${at}: JS ${JSON.stringify(a)} vs Swift ${JSON.stringify(b)}`;
}
const run = (mode, input) => {
  const i = path.join(tmp, `${mode}-in.json`), o = path.join(tmp, `${mode}-swift.json`);
  fs.writeFileSync(i, JSON.stringify(input));
  execFileSync(bin, [mode, i, o], { stdio: 'inherit', env: { ...process.env, S5_PERTURB: perturb } });
  return JSON.parse(fs.readFileSync(o, 'utf8'));
};

// ---- the page: main.js under the WebGL stub, then viz.html + live modules + runtime.js in a vm -------------------------
const shared = { perf: 0, wall: 0 };
const city = await loadCity(gl, { now: () => shared.perf });
const api = city.api, S = api.scene;
const { createFlightPlanner, sampleFlight, settle } = await city.page.import(path.join(gl, 'flight.js'));
const lighting = await city.page.import(path.join(gl, 'lighting.js'));

// =========================================================================================================================
// 1. pure functions
// =========================================================================================================================
const html = read('viz.html');
const page = html.slice(html.indexOf('<script>') + 8, html.lastIndexOf('</script>'));
function grab(src, name, method = false) {
  const re = method ? new RegExp(`^[ \\t]+${name}\\s*\\([^)]*\\)\\s*\\{`, 'm')
    : new RegExp(`^(?:async\\s+)?(?:function\\s+${name}\\s*\\(|(?:const|let|var)\\s+${name}\\b)`, 'm');
  const m = re.exec(src);
  if (!m) throw Error(`declaration ${name} not found`);
  const fn = method || /function/.test(m[0]);
  let depth = 0, braced = false;
  for (let i = m.index; i < src.length; i++) {
    const c = src[i];
    if (c === '/' && src[i + 1] === '/') { i = src.indexOf('\n', i) - 1; continue; }
    if (c === '/' && src[i + 1] === '*') { i = src.indexOf('*/', i) + 1; continue; }
    if (c === '"' || c === "'" || c === '`') { let j = i + 1; while (src[j] !== c) { if (src[j] === '\\') j++; j++; } i = j; continue; }
    if ('([{'.includes(c)) { depth++; if (c === '{') braced = true; }
    else if (')]}'.includes(c)) { depth--; if (fn && depth === 0 && c === '}' && braced) return src.slice(m.index, i + 1).trim(); }
    else if (c === ';' && depth === 0 && !fn) return src.slice(m.index, i + 1);
  }
  throw Error(`declaration ${name} has no end`);
}
const mulberry = new Function(`${grab(page, 'mulberry')}; return mulberry;`)();
if (!reduce) {
  const r = mulberry(5005), U = (a, b) => a + r() * (b - a), I = n => r() * n | 0, pick = L => L[I(L.length)];
  const pads = S.pads.map(p => [p[5][0], p[5][1]]), n = 200;
  const flight = api.flight;
  const input = { sim: simPath, plan: [], ceiling: [], canLand: [], settle: [], traffic: [], walls: [], arrival: [], landing: [], sort: [], atan2: [] };
  for (let i = 0; i < n; i++) {
    const near = r() < .6, from = near ? pick(pads) : [U(0, 1800), U(0, 780)], to = near ? pick(pads) : [U(0, 1800), U(0, 780)];
    input.plan.push({ from, to, height: U(0, 40), targetHeight: U(0, 40), speed: U(38, 150), heading: r() < .25 ? U(-Math.PI, Math.PI) : null,
      initialSpeed: r() < .3 ? U(0, 140) : 0, progress: [0, 1, ...Array.from({ length: 9 }, () => U(-.1, 1.1))] });
    const p = r() < .5 ? pick(pads) : [U(0, 1800), U(0, 780)];
    input.ceiling.push([[p[0], p[1] * 2 + U(-6, 6)], [null, 0, 4, U(0, 20)][I(4)]]);
    input.canLand.push([pick(pads), U(0, 40)]);
    input.settle.push(U(-.5, 1.5));
    input.traffic.push({ values: Array.from(new Float32Array(Array.from({ length: 308 }, () => r()))), counts: Array.from({ length: 308 }, () => I(6)),
      lengths: Array.from({ length: 308 }, () => r() < .1 ? 0 : U(1, 600)), dt: [U(0, .1), 1 / 60, -.01, 0][I(4)] });
    input.walls.push(I(S.buildings.length));
    const beams = Array.from({ length: 1 + I(5) }, () => { const b = I(S.buildings.length), walls = api.arrivalWalls(S.buildings[b]);
      return { walls: walls.map(f => ({ gains: f.gains, buildingId: f.buildingId })), building: r() < .9 ? b : null, t: U(0, 3000),
        strength: [.55, .3, 1, null][I(4)], rise: [null, 650, 170][I(3)], pulse: r() < .7 }; });
    input.arrival.push({ beams, now: Array.from({ length: 6 }, () => U(-200, 3500)).sort((a, b) => a - b) });
    let t = 0;
    input.landing.push({ ops: Array.from({ length: 12 }, () => { t += U(0, 400); return r() < .6 ? { now: t, admit: ['delivery', 'return', 'patrol'][I(3)] } : { now: t }; }) });
    input.sort.push([I(2 ** 31), I(64)]);
    const e = () => [0, -0, 1, -1, Infinity, -Infinity, NaN, 1e-300, 1e300][I(9)], v = () => r() < .1 ? e() : (r() - .5) * 10 ** (I(13) - 6);
    for (let k = 0; k < 50; k++) input.atan2.push([v(), v()]);
  }
  const js = { plan: [], ceiling: [], canLand: [], settle: [], traffic: [], walls: [], arrival: [], landing: [], sort: [] };
  for (const c of input.plan) {
    const R = flight.plan(c.from, c.to, { height: c.height, targetHeight: c.targetHeight, speed: c.speed, heading: c.heading, initialSpeed: c.initialSpeed });
    js.plan.push({ route: { points: R.points.map(p => p.map(N)), samples: R.samples.flatMap(q => [N(q.t), N(q.s)]), length: N(R.length), altitude: N(R.altitude),
      cost: N(R.cost), from: N(R.from), to: N(R.to), climb: N(R.climb), approach: N(R.approach), duration: N(R.duration), initialVelocity: N(R.initialVelocity) },
      sample: c.progress.map(u => { const s = flight.sample(R, u); return [s.x, s.y, s.z, s.heading].map(N); }) });
  }
  js.ceiling = input.ceiling.map(([p, c]) => N(c == null ? flight.ceiling(p) : flight.ceiling(p, c)));
  js.canLand = input.canLand.map(([p, z]) => flight.canLand(p, z));
  js.settle = input.settle.map(u => N(settle(u)));
  js.traffic = input.traffic.map(c => { const v = new Float32Array(c.values); lighting.updateRoadTraffic(v, c.counts, c.lengths, c.dt); return Array.from(v, N); });
  js.walls = input.walls.map(i => api.arrivalWalls(S.buildings[i]).map(f => [f.points.flat().map(N), N(f.layer), f.gains.map(N), f.buildingId]));
  js.arrival = input.arrival.map(c => {
    const list = c.beams.map(b => ({ ...b, walls: b.walls, building: b.building == null ? null : S.buildings[b.building], strength: b.strength ?? undefined, rise: b.rise ?? undefined }));
    return { frames: c.now.map(now => { const m = lighting.arrivalFrame(list, now);
      return { scales: [...m].sort((a, b) => a[0] - b[0]).map(([id, s]) => [id, N(s)]), beams: list.map(b => [b.gain, b.pulseU, b.wall, b.pulseLight].map(N)) }; }) };
  });
  js.landing = input.landing.map(c => {
    let list = [];
    return c.ops.map(op => {
      if (op.admit) list = lighting.landing.admit(list, { t: op.now, scale: lighting.landing.scale(op.admit), kind: op.admit }, op.now);
      const k = lighting.landing.frame(list, op.now);
      return [N(k), list.map(e => [N(e.t), e.kind, e.fade == null ? null : N(e.fade), N(e.env), N(e.k), N(lighting.landing.envelope(e, op.now + 37))])];
    });
  });
  js.sort = input.sort.map(([seed, len]) => { const rng = mulberry(seed); let calls = 0; const a = Array.from({ length: len }, (_, i) => i);
    const compare = () => { calls++; return rng() - .5; };
    if (a.length < 16) chromeShortSort(a, compare); else a.sort(compare);
    return [a, calls]; });
  // bit patterns both ways: Foundation's JSON parser can round a 17-digit decimal to the neighbouring double
  const bits = v => { const d = new DataView(new ArrayBuffer(8)); d.setFloat64(0, v); return d.getBigUint64(0).toString(16).padStart(16, '0'); };
  js.atan2 = input.atan2.map(([y, x]) => bits(Math.atan2(y, x)));
  input.atan2 = input.atan2.map(p => p.map(bits));
  // runtime.js patrol(): the page's own function (with D2, byNear, mainOf, toward) on random territories, heat and draws
  const rt = read('assets/gl/runtime.js');
  const patrolOf = new Function('live', 'hot', `${grab(rt, 'D2')}\n${grab(rt, 'mainOf')}\n${grab(rt, 'toward')}\n${grab(rt, 'patrol')}\nreturn patrol;`);
  input.patrol = []; js.patrol = [];
  for (let i = 0; i < 5000; i++) {
    const c = [U(0, 1800), U(0, 780)], near = () => [c[0] + U(-260, 260), c[1] + U(-130, 130)];
    const slots = Array.from({ length: 1 + I(8) }, () => ({ g: near() })), m = near(), now = U(0, 400000);
    const H = Array.from({ length: I(13) }, () => ({ g: near(), t: now - U(0, 300000) })), r0 = r(), cur = r() < .7 ? slots[I(slots.length)] : null;
    const L = slots.filter(P => P !== cur);
    if (!L.length) continue;
    const t = patrolOf({ rand: () => r0 }, new Map([['t', H]]))({ slot: cur && { par: cur } }, { id: 't', p: { stages: [] }, main: { g: m }, slots }, now);
    input.patrol.push({ L: L.map(P => P.g), m, H: H.map(h => [h.g, h.t]), now, r: r0 });
    js.patrol.push(L.indexOf(t.pads[0]));
  }
  const sw = run('func', input);
  check('flight.plan: route, climb/approach arcs, duration on 200 random trips (1e-9)', diff(js.plan.map(p => p.route), sw.plan.map(p => p.route), 1e-9, 'plan'));
  check('flight.sample: x, y, z, heading at 11 progress values per route (1e-9)', diff(js.plan.map(p => p.sample), sw.plan.map(p => p.sample), 1e-9, 'sample'));
  check('flight.ceiling (200 points, clearance default/0/4/random) and canLand (200 pads) (1e-9, exact)', diff([js.ceiling, js.canLand], [sw.ceiling, sw.canLand], 1e-9));
  check('flight.settle on [-0.5, 1.5] (1e-9)', diff(js.settle, sw.settle, 1e-9, 'settle'));
  check('lighting.updateRoadTraffic: 200 x 308 roads in float32 (1e-9)', diff(js.traffic, sw.traffic, 1e-9, 'traffic'));
  check('lighting.createArrivalWalls on 200 buildings: faces, layers, gains (1e-9)', diff(js.walls, sw.walls, 1e-9, 'walls'));
  check('lighting.arrivalFrame: per-building scale and each beam gain/pulse/wall/pulseLight, 200 sets x 6 times (1e-9)', diff(js.arrival, sw.arrival, 1e-9, 'arrival'));
  check('lighting.landing admit/frame/envelope: 200 sequences of 12 operations (1e-9)', diff(js.landing, sw.landing, 1e-9, 'landing'));
  check('Math.atan2 as V8 (fdlibm) on 10 000 pairs with zeros, infinities, NaN (exact bits)', diff(js.atan2, sw.atan2, 0, 'atan2'));
  check(`runtime.js patrol: weights by distance and heat, the pick, on ${js.patrol.length} random territories (exact index)`, diff(js.patrol, sw.patrol, 0, 'patrol'));
  check('V8 Array.prototype.sort with a random comparator, 200 arrays of 0..63: order and comparator calls (exact)', diff(js.sort, sw.sort, 0, 'sort'));
}

// =========================================================================================================================
// 2. the fixture scenario
// =========================================================================================================================
const VIZ = ['qs', 'MAP', 'LIVE', 'UI', 'SOURCES', 'ASSET', 'STRINGS', 'ruPlural', 'LANG', 'T', 'C', 'cv', 'W', 'hash', 'mulberry', 'CX', 'DISTRICTS', 'DIST',
  'TINT', 'REPO_HOME', 'SPARE', 'G', 'machines', 'towers', 'cabs', 'beams', 'owner', 'repoDistrict', 'lastLive', 'keyOf', 'engineColor',
  'districtFor', 'ensureStage', 'placeHubs', 'ensureCab', 'land', 'sweepLanded', 'applyState', 'cam', 'K', 'FOLLOW_KEY', 'followOn',
  'followPref', 'manual', 'ZMIN', 'clamp', 'isoRaw', 'P', 'unit', 'focus', 'pinned', 'hover', 'demoCabs', 'onMap', 'clampCam', 'moveCamera', 'resolve', 'worldOf',
  'layerCity', 'fly', 'cityProject', 'loadCity', 'counts', 'hud'];
const mapcity = read('assets/map/mapcity.js');
const MAPCITY = ['toSource', 'world', 'project', 'fade', 'path', 'makeBox'].map(n => grab(mapcity, n, true)).join('\n');
const fixture = n => json(`saver/tests/fixtures/${n}`);
const scenario = fixture('scenario.json');
const cityData = fixture('city.json');
cityData.projects.push(...scenario.cityPatch.projects);
// Review round 1 (hand-written, the recorded files stay as they are): four territories own the plots under landing pads,
// more slots than cabs, so a patrol's pick decides where a cab flies (with fewer, every pick met a taken slot and the
// patrol weights went unchecked): fixture-1 riviera pads 30, 31, 33, 35, 36; fixture-4 riviera 32, 34, 37 and smelter
// 42, 43; fixture-6 core 0-3, 6, 8-10; fixture-3 heights 49-55. A reserved plot (core pad 4) is nobody's slot. One project
// is closed (no territory), one dim (light .1: silent, slower turnaround). At CITY_FRAME a new /city object dims fixture-3
// (a patrolling territory) and closes fixture-5's project (its stage closed by patch-2, its cabs still in town): both
// sides must rebuild their territories. The page throws (ensureCab, worldOf: st.hub.lot is null) when /state or a journal
// line reaches a stage whose hub lost its lot to a closed project, so the closed projects are those nothing reaches later:
// backlog-alpha (its stage's hub stands on backlog-beta's plot; alpha- lines get no territory) and fixture-5's.
const proj = (c, id) => c.projects.find(p => p.id === id);
const own = (c, owner, ids, reserved = false) => { for (const o of c.plotOwners) if (ids.includes(o.id)) Object.assign(o, { owner, reserved }); };
own(cityData, '/fixture/claude-agent-hub', [403, 408, 2061, 1925, 351]); own(cityData, '/fixture/claude-agent-hub', [2177], true);
own(cityData, '/fixture/raft-ceo-workspace', [2036, 1817, 1830, 2722, 1757]);
own(cityData, '/fixture/project-estimator', [480, 2556, 2736, 2655, 2154, 2698, 2692, 425]);
own(cityData, '/fixture/dolya', [2740, 3010, 2728, 3012, 3584, 3023, 3704]);
proj(cityData, '/fixture/backlog-alpha').closed = true; proj(cityData, '/fixture/personal-fin-assistant').light = .1;
const cityLater = structuredClone(cityData), CITY_FRAME = 3600;
proj(cityLater, '/fixture/dolya').light = .1; proj(cityLater, '/fixture/personal-fin-assistant').closed = true;
const SRC = 'http://fixture';

/** The painter's call stream: the name and the arguments, styles as numbers (rgba 0..255 and alpha; gradients with stops). */
const style = s => {
  if (s && typeof s === 'object' && s.stops) return ['grad', s.kind, ...s.stops.flatMap(([t, c]) => [N(t), ...style(c)])];
  if (Array.isArray(s)) return [...s.map(N), 1];
  let m = /^rgba\(([^,]+),([^,]+),([^,]+),([^)]+)\)$/.exec(s);
  if (m) return m.slice(1, 5).map(Number).map(N);
  m = /^#([\da-f]{2})([\da-f]{2})([\da-f]{2})$/i.exec(s);
  if (m) return [...m.slice(1, 4).map(h => parseInt(h, 16)), 1];
  return ['css', String(s)];
};
const imageName = im => /c-[ab]-[sml]/.exec(String(im.src))?.[0] ?? '?';
function recordingPainter() {
  const P = { log: null };
  const rec = (...a) => { if (P.log) P.log.push(a.map(v => typeof v === 'number' ? N(v) : v)); };
  const pts = L => L.flatMap(p => [N(p[0]), N(p[1])]);
  for (const [k, name] of [['depth', 'depth'], ['lineWidth', 'lineWidth'], ['globalAlpha', 'alpha']])
    Object.defineProperty(P, k, { set(v) { rec(name, v); }, get() { return 0; } });
  for (const k of ['fillStyle', 'strokeStyle']) Object.defineProperty(P, k, { set(v) { if (P.log) P.log.push([k, ...style(v)]); }, get() { return null; } });
  Object.defineProperty(P, 'globalCompositeOperation', { set(v) { rec('gco', v); }, get() { return 'source-over'; } });
  for (const k of ['lineCap', 'lineJoin']) Object.defineProperty(P, k, { set() {}, get() { return 'round'; } });   // painter.js stores them and never reads them
  for (const k of ['reset', 'save', 'restore', 'beginPath', 'closePath', 'fill']) P[k] = () => rec(k);
  for (const k of ['translate', 'scale', 'rotate', 'moveTo', 'lineTo', 'arc', 'ellipse', 'fillRect']) P[k] = (...a) => rec(k, ...a);
  P.stroke = mode => rec('stroke', mode ?? null);
  const gradient = kind => ({ kind, stops: [], addColorStop(t, c) { this.stops.push([t, c]); } });
  P.createRadialGradient = (...a) => { rec('radial', ...a); return gradient(1); };
  P.createLinearGradient = (...a) => { rec('linear', ...a); return gradient(2); };
  P.trail = (p, c, w) => { if (P.log) P.log.push(['trail', pts(p), style(c), N(w)]); };
  P.ribbon = (p, c, w, a, mode = 9) => { if (P.log) P.log.push(['ribbon', pts(p), style(c), w.map(N), a.map(N), mode]); };
  P.uplight = (p, c, gain, gains) => { if (P.log) P.log.push(['uplight', pts(p), c.map(N), N(gain), gains ? gains.map(N) : null]); };
  P.drawImage = (im, x, y, w, h) => rec('drawImage', imageName(im), x, y, w, h);
  P.drawImageOutline = (im, x, y, w, h, c) => { if (P.log) P.log.push(['outline', imageName(im), N(x), N(y), N(w), N(h), ...style(c)]); };
  P.preload = () => {};
  return P;
}

// the gpu the page sees: main.js's own, with the painter recorded, drawing skipped and S7's modules stubbed
const painter = recordingPainter(), landings = [];
const gpu = Object.create(api, {
  painter: { value: painter, writable: true }, render: { value() {} },
  landing: { value: { ...api.landing, admit(list, e, now) { landings.push([e.kind, N(e.t), N(e.x), N(e.y)]); return api.landing.admit(list, e, now); } } },
  createCaptureResponse: { value: () => ({ update() {}, draw() {}, clear() {}, stats: {}, events: [], smokeSites: [] }) },
  createCelebrations: { value: () => ({ update() {}, draw() {}, takeFrame: () => null }) },
  createDistrictWork: { value: () => ({ update() {}, draw() {} }) },
});

const element = () => ({ style: {}, classList: { toggle() {}, add() {}, remove() {}, contains: () => false }, setAttribute() {}, appendChild() {},
  append() {}, before() {}, addEventListener() {}, removeChild() {}, children: [], getContext: () => ({}), getClientRects: () => [], textContent: '', innerHTML: '' });
const liveData = json('assets/gl/live-data.json');
function makeContext(responses) {
  const sandbox = {
    console, URLSearchParams, structuredClone, __shared: shared, __gpu: gpu, __setCity: c => { responses[`${SRC}/city`] = c; },
    document: { getElementById: element, createElement: element, querySelector: element, documentElement: { lang: '', style: { setProperty() {} } }, head: element() },
    location: { search: '?map=1&live=1&lang=ru&follow=1', origin: SRC },
    navigator: { languages: ['ru'], language: 'ru' }, localStorage: { getItem: () => null, setItem() {} },
    matchMedia: q => ({ matches: reduce && /prefers-reduced-motion:\s*reduce/.test(q), addEventListener() {} }), addEventListener() {}, dispatchEvent() {}, CustomEvent: class {},
    Image: class { decode() { return Promise.resolve(); } }, Path2D: class { moveTo() {} lineTo() {} closePath() {} },
    setInterval() {}, setTimeout() {}, requestAnimationFrame() {}, performance: { now: () => shared.perf },
    fetch: async url => {
      const body = url.endsWith('/assets/gl/live-data.json') ? structuredClone(liveData) : responses[url];
      if (body === undefined) throw Error('fetch ' + url);
      return { ok: true, status: 200, json: async () => structuredClone(body) };
    },
  };
  sandbox.globalThis = sandbox;
  const context = vm.createContext(sandbox);
  vm.runInContext(`{const native = Array.prototype.sort, short = ${chromeShortSort};
    Array.prototype.sort = function (compare) {
      return typeof compare === 'function' && Array.isArray(this) && this.length < 16 ? short(this, compare) : native.call(this, compare); };}`, context);
  vm.runInContext(code, context, { filename: 's5-page.js' });
  return context;
}
const glue = `
Date.now=()=>__shared.wall;
class __City{constructor(data,pack){this.data=data;this.pack=pack;this.scale=pack.scale;this.ca=Math.cos(data.g*Math.PI/180);this.sa=Math.sin(data.g*Math.PI/180);}
${MAPCITY}
placeHubs(){return this.live.placeHubs();} fly(){} applyState(){} }
async function __run(I,painter){
  W=I.viewport[0];H=I.viewport[1];cv.clientWidth=W;cv.clientHeight=H;__shared.perf=0;__shared.wall=I.wallStart;
  const src=SOURCES[0];
  machines.set(src,{name:src,stages:new Map(),online:false,idx:0});
  const city=new __City(I.mapData,I.pack);layerCity=city;
  const live=city.live=new GPUCityLive(city,I.config);
  const rand0=live.rand;let rc=0;live.rand=()=>{rc++;return rand0();};
  await live.prepare(async()=>__gpu);
  await loadCity(src);applyState(src,I.state0);await live.initialize();
  const aq=live.aq,LP=aq.LP,ids=new Map(),id=f=>{if(!ids.has(f))ids.set(f,ids.size);return ids.get(f);};
  const N=v=>Number.isNaN(v)?'NaN':v===Infinity?'Inf':v===-Infinity?'-Inf':v;
  const slot=s=>!s?null:s.par&&LP.indexOf(s.par)>=0?[LP.indexOf(s.par),s.part==='all'?-1:s.part]:'other';
  const terrs=()=>machines.get(src).cityData.projects.map(p=>aq.territory(src,p)).filter(Boolean);
  const out={frames:[],streams:[],LP:LP.length,base:Array.from(live.baseState),slots:terrs().map(T=>T.slots.length),ownSlots:terrs().flatMap(T=>T.slots.map(P=>[N(P.p[0]),N(P.p[1])]))};
  const dt=1/60;
  for(let f=0;f<I.frames;f++){
    __shared.perf=f*1000/60;__shared.wall=I.wallStart+__shared.perf;
    for(const e of I.events)if(e.frame===f){
      if(e.line)live.event(src,e.line,false);
      else if(e.state)applyState(src,e.state);
      else if(e.city){__setCity(e.city);await loadCity(src);}
      else if(e.cascade)live.cascade(e.cascade[0],__shared.perf,e.cascade[1],e.cascade[2],e.cascade[3],e.cascade[4]);
      else if(e.camera){if(e.camera.z!=null)cam.z=e.camera.z;cam.x+=e.camera.dx||0;cam.y+=e.camera.dy||0;clampCam();}}
    moveCamera(__shared.perf,dt);live.step(__shared.perf,dt);for(const m of machines.values())sweepLanded(m);
    // the hub signs (S4's HUD sets t.sign): the same synthetic rule on both sides, every other placed hub
    const v=live.cameraView(),px=Math.max(W/1800,H/780)*v.z;
    [...towers.values()].forEach((t,i)=>{t.sign=t.lot&&i%2===0?{x:(t.lot.pad.p[0]-v.x)*px,top:(t.lot.pad.p[1]-40-v.y)*px,icon:40+4*(i%3)}:null;});
    const checkFrame=I.checkOffsets.includes(f%I.checkEvery);painter.log=checkFrame?[]:null;
    aq.draw(__shared.perf);
    out.frames.push({rand:rc,overflow:live.overflow,queue:aq.queue.length,fl:aq.fl.map(q=>[id(q),q.state,N(q.x),N(q.y),N(q.z),q.cargo,slot(q.slot)])});
    if(checkFrame)out.streams.push({frame:f,calls:painter.log,traffic:Array.from(__gpu.roadTraffic,N)});
  }
  out.slotsEnd=terrs().map(T=>T.slots.length);painter.log=null;return out;}
`;
const code = [VIZ.map(n => grab(page, n)).join('\n'), read('assets/live/model.js'), read('assets/live/alerts.js'), read('assets/live/render.js'),
  read('assets/live/aquarium.js'), read('assets/gl/live.js'), read('assets/gl/runtime.js'), glue].join('\n;\n');

// the scenario: S4's events (frames < 1000), then journal lines generated from a fixed seed up to 60 lines over 120 s
function patch(s, p) {
  s = structuredClone(s);
  for (const q of p.stages || []) {
    const st = s.stages.find(x => x.name === q.name);
    if (q.set) Object.assign(st, structuredClone(q.set));
    if (q.dropWorkers) st.workers = st.workers.filter(w => !q.dropWorkers.includes(w.role));
    if (q.setWorker) Object.assign(st.workers.find(w => w.role === q.setWorker.role), q.setWorker);
  }
  if (p.addStages) s.stages.push(...structuredClone(p.addStages));
  if (p.removeStages) s.stages = s.stages.filter(x => !p.removeStages.includes(x.name));
  if (p.celebrations) s.celebrations = structuredClone(p.celebrations);
  return s;
}
const FRAMES = 7200, LINES = 60;
function events() {
  const base = scenario.events.filter(e => e.frame < 1000), r = mulberry(5150), lines = [];
  const stages = { 'fixture-1': ['bike', 'plain', 'sport', 'van'], 'fixture-3': ['bike', 'limo', 'plain', 'sport'], 'fixture-4': ['bike', 'limo', 'plain', 'sport'],
    'fixture-6': ['bike', 'limo', 'plain', 'sport'], 'codex-backlog-20261023': ['alpha-scan', 'beta-fix'] };
  const repos = { 'fixture-1': 'claude-agent-hub', 'fixture-3': 'dolya', 'fixture-4': 'raft-ceo-workspace', 'fixture-6': 'project-estimator', 'codex-backlog-20261023': '' };
  // Lines of a stage without a tower, while nothing flies yet: the legacy zone flight, whose target has no pad list, so
  // slotFor draws among several equal slots (the random pick the slot-pick mutation must change).
  for (const frame of [3, 8, 13]) lines.push({ frame, line: { stage: 'nowhere', repo: '', tag: 'ghost', text: `ghost ${frame}`, at: '', from: ['nowhere', 'ghost'], engine: 'claude' } });
  const names = Object.keys(stages), need = LINES - base.filter(e => e.line).length - lines.length;
  for (let i = 0; i < need; i++) {
    const frame = 1000 + Math.floor(i * (FRAMES - 1300) / need + r() * 60), stage = names[r() * names.length | 0], roles = stages[stage], role = roles[r() * roles.length | 0];
    const k = r(), other = roles.filter(x => x !== role)[r() * (roles.length - 1) | 0];
    const to = k < .3 ? [[stage, 'hub']] : k < .42 ? [[stage, 'owner']] : k < .62 ? [[stage, other]] : k < .72 ? [[names[r() * names.length | 0], 'hub']] : null;
    const line = { stage, repo: repos[stage], tag: role, text: `${role}: step ${i + 1} done`, at: '', from: [stage, role], engine: /beta|bike|sport/.test(role) ? 'claude' : 'codex' };
    if (to) line.to = to;
    lines.push({ frame, line });
  }
  return [...base, ...lines, { frame: CITY_FRAME, city: cityLater }].sort((a, b) => a.frame - b.frame);
}
function resolveScenario(wallStart) {
  let state = fixture('state.json');
  const evs = events().map(e => {
    if (e.line) return { frame: e.frame, line: { ...e.line, at: new Date(wallStart + e.frame * 1000 / 60).toISOString() } };
    if (e.state) { state = patch(state, scenario.patches[e.state]); return { frame: e.frame, state }; }
    return e;
  });
  const history = fixture('history.json');
  for (const h of scenario.historyPatch?.lines || [])
    history.lines.push({ ...h.line, at: h.at ?? new Date(wallStart - h.agoSeconds * 1000).toISOString() });
  return { src: SRC, viewport: scenario.viewport, wallStart, frames: FRAMES, checkEvery: 30, checkOffsets: [0, 7],
    config: json('assets/live/config.json'), state0: fixture('state.json'), city: cityData, history, events: evs,
    mapData: json('assets/map/city.json'), pack: json('assets/map/pack.json') };
}

{
  const input = resolveScenario(Date.parse(scenario.wallStart));
  const responses = { [`${SRC}/city`]: cityData, [`${SRC}/history?hours=168`]: input.history };
  const t0 = Date.now();
  const context = makeContext(responses);
  const js = await context.__run(input, painter);
  js.landings = landings;
  const workers = input.state0.stages.reduce((n, s) => n + s.workers.length, 0), nLines = input.events.filter(e => e.line).length;
  console.log(`INFO scenario: ${workers} workers, ${nLines} journal lines, ${FRAMES} steps of 1/60 s; JS side in ${Date.now() - t0} ms, ` +
    `${js.frames.at(-1).rand} rand() calls, ${js.landings.length} landings (${['delivery', 'return', 'patrol'].map(k => `${k} ${js.landings.filter(l => l[0] === k).length}`).join(', ')}), ` +
    `max queue ${Math.max(...js.frames.map(f => f.queue))}, overflow ${js.frames.at(-1).overflow}, max taxis ${Math.max(...js.frames.map(f => f.fl.length))}, ` +
    `max flying ${Math.max(...js.frames.map(f => f.fl.filter(q => q[1] !== 'park').length))}`);

  const swiftInput = { ...input, baseState: js.base, gl, sim: simPath, reduceMotion: reduce };
  delete swiftInput.mapData; delete swiftInput.pack; delete swiftInput.config;
  const t1 = Date.now();
  const sw = run('sim', swiftInput);
  console.log(`INFO Swift side in ${Date.now() - t1} ms (with JSON), ${sw.frames.at(-1)?.rand} rand() calls, ${sw.landings.length} landings`);

  const firstStep = (key, tol) => {
    const n = Math.min(js.frames.length, sw.frames.length);
    for (let f = 0; f < n; f++) { const d = diff(js.frames[f][key], sw.frames[f][key], tol, key); if (d) return `step ${f}${d}`; }
    return js.frames.length === sw.frames.length ? null : `steps: JS ${js.frames.length} vs Swift ${sw.frames.length}`;
  };
  check('live.rand() calls after every step (exact)', firstStep('rand', 0));
  check('overflow and queue length after every step (exact)', firstStep('overflow', 0) ?? firstStep('queue', 0));
  const flAt = (keep, tol) => {
    for (let f = 0; f < Math.min(js.frames.length, sw.frames.length); f++) {
      const a = js.frames[f].fl.map(keep), b = sw.frames[f].fl.map(keep), d = diff(a, b, tol, 'fl');
      if (d) return `step ${f}${d}`;
    }
    return null;
  };
  check('taxis: set, state and cargo after every step (exact)', flAt(q => [q[0], q[1], q[5]], 0));
  check('taxis: positions x, y, z after every step (1e-6)', flAt(q => [q[2], q[3], q[4]], 1e-6));
  check('slot occupancy: each taxi\'s slot (pad, half) after every step (exact)', flAt(q => [q[0], q[6]], 0));
  const landingDiff = (() => {
    if (js.landings.length !== sw.landings.length) return `landings: JS ${js.landings.length} vs Swift ${sw.landings.length}; first JS ${JSON.stringify(js.landings.slice(0, 3))}`;
    for (let i = 0; i < js.landings.length; i++) {
      const a = js.landings[i], b = sw.landings[i];
      if (a[0] !== b[0] || Math.abs(a[1] - b[1]) > 1000 / 60 + 1e-9 || Math.abs(a[2] - b[2]) > 1e-6 || Math.abs(a[3] - b[3]) > 1e-6) return `landing ${i}: JS ${JSON.stringify(a)} vs Swift ${JSON.stringify(b)}`;
    }
    return null;
  })();
  check('landing moments: kind, pad and time (±1 step)', landingDiff);
  const streamDiff = (key, tol) => {
    if (js.streams.length !== sw.streams.length) return `streams: JS ${js.streams.length} vs Swift ${sw.streams.length}`;
    for (let i = 0; i < js.streams.length; i++) {
      const a = js.streams[i][key], b = sw.streams[i][key];
      if (key === 'calls' && a.length !== b.length) {
        const k = a.findIndex((c, j) => !b[j] || diff(c, b[j], tol));
        return `step ${js.streams[i].frame}: ${a.length} JS calls vs ${b.length} Swift; first difference at call ${k}: JS ${JSON.stringify(a[k])?.slice(0, 200)} vs Swift ${JSON.stringify(b[k])?.slice(0, 200)}`;
      }
      const d = diff(a, b, tol, key);
      if (d) return `step ${js.streams[i].frame}${d}`;
    }
    return null;
  };
  check('painter call streams at steps 0 and 7 mod 30: names and arguments (1e-4)', streamDiff('calls', 1e-4));
  check('road traffic[308] at steps 0 and 7 mod 30 (1e-9)', streamDiff('traffic', 1e-9));
  // coverage: what the scenario must keep exercising for the checks above to mean something
  const kinds = new Set(js.landings.map(l => l[0])), calls = new Set(js.streams.flatMap(s => s.calls.map(c => c[0])));
  check('coverage: 30 workers and 60 journal lines; landings of every kind (delivery, return, patrol)',
    workers === 30 && nLines === LINES && ['delivery', 'return', 'patrol'].every(k => kinds.has(k)) ? null : `${workers} workers, ${nLines} lines, kinds ${[...kinds]}`);
  check('coverage: checked streams draw cars, pads, rings, snakes, beams (uplight), landings, taxis (drawImage, outline, trail)',
    ['trail', 'arc', 'uplight', 'drawImage', 'outline', 'linear', 'radial', 'fillRect'].every(k => calls.has(k)) ? null : `calls seen: ${[...calls].join(' ')}`);
  // drawAlerts' ring around the glyph: ellipse(0, 1, 25, 8, 0, a, a + 4.5) in the alert's own transform
  const alerts = js.streams.filter(s => s.calls.some(c => c[0] === 'ellipse' && c[1] === 0 && c[2] === 1 && c[3] === 25 && c[4] === 8)).length;
  check(`coverage: alerts on the hub signs drawn in ${alerts} of ${js.streams.length} checked streams`, alerts >= 10 ? null : `${alerts} streams with an alert`);
  const ownSlot = new Set(js.ownSlots.map(String)), patrols = js.landings.filter(l => l[0] === 'patrol' && ownSlot.has(String([l[2], l[3]]))).length;
  check(`coverage: territories with owned slots ${JSON.stringify(js.slots)} -> after the /city refresh ${JSON.stringify(js.slotsEnd)}; ${patrols} patrol landings on owned slots`,
    js.slots.filter(n => n >= 2).length >= 2 && patrols > 0 ? null : 'fewer than two territories with 2 or more owned slots, or no patrol landing on one');
  check('coverage: the V8 sort model held (no random-comparator sort of 64 or more elements)', sw.longRandomSorts === 0 ? null : `${sw.longRandomSorts} long sorts`);
}

// sources the port follows: a changed hash means the port is behind, not that the build is broken
for (const file of ['Aquarium.swift', 'Flight.swift', 'Lighting.swift']) {
  const text = fs.readFileSync(path.join(viz, 'saver/metal', file), 'utf8');
  for (const [, src, sha] of text.matchAll(/PORTED_FROM (\S+) sha256:([0-9a-f]{64})/g)) {
    const now = createHash('sha256').update(fs.readFileSync(path.resolve(viz, '..', src))).digest('hex');
    if (now !== sha) console.log(`WARN ${file}: ${src} changed since the port (sha256 ${now.slice(0, 12)}…, port has ${sha.slice(0, 12)}…)`);
  }
}
if (!args.includes('--keep')) fs.rmSync(tmp, { recursive: true, force: true }); else console.log('kept: ' + tmp);
const mode = reduce ? ' (reduced motion)' : '';
console.log(failures ? `S5 PARITY${mode}: ${failures} FAILED${perturb ? ` (perturb=${perturb})` : ''}` : `S5 PARITY${mode}: ALL ${results.length} PASS`);
process.exit(failures ? 1 : 0);
