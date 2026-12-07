// S7 parity (METAL-PORT.md, sections 4.2 and 5.1): celebrations.js and district-work.js, the page's own modules in a Node vm
// under stub-webgl.mjs, against the Swift port (tests/s7-dump.swift) on the same inputs.
//   1. pure functions: schedule, passGain, centralPlots, durationOf, levelOf, at, pick, stream, facadeWindows, displayColour
//      (|Δ| ≤ 1e-9·max(1,|x|)); `particles` through the shells of every started event (same tolerance).
//   2. a scenario on the recorded /city fixture, 26 s at 1/60 s, three phases (live, reduced motion, lifted buildings):
//      PR, merge and release events appearing in the feed (plus stale, unknown, future and malformed ones), working agents
//      at levels 0-3 with fade-outs and a /city reload. Checked: the window state after both updates (|Δ| ≤ 1e-6), the
//      work-window instances (setWorkWindows) and states (writeWorkWindows) (|Δ| ≤ 1e-6), the painter call streams of
//      both modules through a recording painter (call names, argument counts, |Δ| ≤ 1e-4) and the particle budget.
//   3. the page as it is still writes NaN into the release window alpha (Q-METAL-006): the port's DEVIATION is measured
//      against a copy of celebrations.js with that one expression corrected to the window's centre.
// Usage: node viz/saver/tests/s7-parity.mjs --bin <s7-dump> [--keep] [--out <dir>]; exit 0 when every check passes.
import {execFileSync} from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {ensureVmModules, loadCity} from '../metal/stub-webgl.mjs';

ensureVmModules();
const here = path.dirname(fileURLToPath(import.meta.url));
const viz = path.resolve(here, '../..');
const args = process.argv.slice(2);
const opt = k => { const i = args.indexOf(k); return i >= 0 ? args[i + 1] : null; };
const bin = opt('--bin');
if (!bin) { console.error('usage: s7-parity.mjs --bin <s7-dump> [--keep] [--out dir]'); process.exit(2); }
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 's7-parity-'));
const keep = args.includes('--keep');
let fails = 0;
const pass = m => console.log('PASS ' + m), fail = m => { console.log('FAIL ' + m); fails++; };

// ---- the page's modules: a copy of assets/gl with the Q-METAL-006 expression corrected ----------------------------------
const assets = path.join(viz, 'assets/gl'), gl = path.join(tmp, 'assets/gl');
fs.cpSync(assets, gl, {recursive: true});
fs.copyFileSync(path.join(viz, 'assets/holo.png'), path.join(tmp, 'assets/holo.png'));   // hologram.js: ../holo.png
const celebrationsSrc = fs.readFileSync(path.join(gl, 'celebrations.js'), 'utf8');
const WRONG = 'groundDistance(w,e.ground)';
const RIGHT = 'groundDistance([(w[0][0][0]+w[0][1][0]+w[0][2][0]+w[0][3][0])/4,(w[0][0][1]+w[0][1][1]+w[0][2][1]+w[0][3][1])/4],e.ground)';
if (celebrationsSrc.split(WRONG).length !== 2) { fail('celebrations.js still has the one `groundDistance(w,e.ground)` of Q-METAL-006 (the page moved: update the port and this test)'); process.exit(1); }
fs.writeFileSync(path.join(gl, 'celebrations.js'), celebrationsSrc.replace(WRONG, RIGHT));

// the baked sim.json the Swift side reads (from the original assets)
const res = path.join(tmp, 'res');
execFileSync(process.execPath, [path.join(viz, 'saver/metal/bake.mjs'), assets, res], {stdio: ['ignore', 'ignore', 'inherit']});

const {page, api} = await loadCity(gl, {globals: {URLSearchParams}});
const C = await page.import(path.join(gl, 'celebrations.js'));
const D = await page.import(path.join(gl, 'district-work.js'));
const G = await page.import(path.join(gl, 'growth.js'));
const ctx = page.context;
fs.writeFileSync(path.join(tmp, 'clock.js'), 'Date.now=()=>globalThis.__wall;');
page.script(path.join(tmp, 'clock.js'));

// ---- deterministic inputs ---------------------------------------------------------------------------------------------
const mulberry = a => () => { a = a + 0x6D2B79F5 | 0; let t = Math.imul(a ^ a >>> 15, 1 | a); t = t + Math.imul(t ^ t >>> 7, 61 | t) ^ t; return ((t ^ t >>> 14) >>> 0) / 4294967296; };
const R = mulberry(7007), U = (a, b) => a + (b - a) * R(), I = (a, b) => Math.floor(U(a, b + 1));
const KINDS = ['pr-opened', 'pr-merged', 'release', 'deploy'];
const city0 = JSON.parse(fs.readFileSync(path.join(here, 'fixtures/city.json'), 'utf8'));
// a synthetic near-black project (the vivid() fallback) on three unowned plots near each other
const plots = api.growth.plots, owned = new Set(city0.plotOwners.filter(o => o.owner).map(o => o.id));
const free = city0.plotOwners.filter(o => !o.owner && !o.reserved && plots.get(o.id)?.building != null && plots.get(o.id).ground);
// its seat: a building whose facade windows an ad partly covers, so district-work's `covered` decides real windows (F2)
const adCovers = p => api.scene.ads.some(([a]) => { const ux = a[1][0] - a[0][0], uy = a[1][1] - a[0][1], vx = a[3][0] - a[0][0], vy = a[3][1] - a[0][1], det = ux * vy - uy * vx,
  dx = p[0] - a[0][0], dy = p[1] - a[0][1], u = (dx * vy - dy * vx) / det, v = (ux * dy - uy * dx) / det; return u >= 0 && u <= 1 && v >= 0 && v <= 1; });
const underAd = id => { const b = api.growth.buildings.get(plots.get(id).building);
  return (b?.surfaces || []).filter(f => f.kind === 'wall' && f.points.length >= 4).reduce((n, f) => n + D.facadeWindows(f.points).filter(([p]) => adCovers(p)).length, 0); };
const seat = free.find(o => underAd(o.id) > 0) ?? free[Math.floor(free.length / 3)], sg = plots.get(seat.id).ground;
const near = free.filter(o => o !== seat).map(o => ({o, d: Math.hypot(plots.get(o.id).ground[0] - sg[0], plots.get(o.id).ground[1] - sg[1])})).sort((a, b) => a.d - b.d).slice(0, 2);
for (const {o} of [{o: seat}, ...near]) o.owner = '/fixture/dark';
const darkUnderAd = [...new Map([seat, ...near.map(x => x.o)].map(o => [plots.get(o.id).building, o.id])).values()].reduce((n, id) => n + underAd(id), 0);
city0.projects.push({id: '/fixture/dark', stages: ['fixture-dark'], tagPrefixes: [], zone: 'riviera', tower: -1, colour: '#0a0b10', plots: [], light: 1, closed: false, area: 1,
  mainPlot: {id: seat.id, X: 0, Y: 0, h: 1}});
if (owned.has(seat.id)) throw Error('seat is owned');
const P = id => `/fixture/${id}`;
const [A, B, Cc, Dd, E, F, X] = ['claude-agent-hub', 'dolya', 'personal-fin-assistant', 'project-estimator', 'raft-ceo-workspace', 'santinel', 'dark'].map(P);

const pure = {
  schedule: KINDS.flatMap(kind => Array.from({length: 25}, () => ({kind, seq: Array.from({length: 48}, () => R())}))),
  passGain: Array.from({length: 400}, () => [KINDS[I(0, 3)], U(0, 200), U(0, 150), U(-500, 4500)])
    // each pass's edge: d just inside and outside share * reach, at the front's rise, peak and mid-decay
    .concat(['pr-merged', 'release'].flatMap(k => C.PASSES[k].flatMap(p => [40, 120].flatMap(r => [0.995, 1.005].flatMap(f => {
      const d = p.share * r * f, on = p.at + d / C.WAVE.speed * 1000;
      return [on + C.WAVE.rise / 2, on + C.WAVE.rise, on + C.WAVE.rise + C.WAVE.decay / 2].map(a => [k, d, r, a]);
    }))))),
  durationOf: Array.from({length: 120}, () => [KINDS[I(0, 3)], U(0, 160), U(0, 3000)]),
  centralPlots: KINDS.flatMap(kind => [...city0.projects.map(p => ({kind, project: p.id, mainPlot: p.mainPlot?.id ?? -1})), {kind, project: '/nowhere', mainPlot: 987654}]),
  levelOf: [null, -2, 0, 0.4, 1, 1.99, 2, 3, 3.5, 12, -0.5],
  at: ['share', 'road', 'cover', 'core', 'twinkles', 'speed'].flatMap(n => [-1, 0, 0.3, 1, 1.5, 2, 2.7, 3, 4, U(0, 3)].map(s => [n, s])),
  pick: ['a', P('dolya') + '|twinkle', 'x|y', 'ü€😀'].flatMap(seed => [0, 1, 3, 50].map(n => [seed, Array.from({length: I(0, 30)}, () => I(0, 4000)), n])),
  stream: Array.from({length: 200}, () => [U(0, 60000), U(-5000, 20000), [0, -1, 0.6, 1.8, 3.2, U(0, 5)][I(0, 5)], [1400, 3600, U(100, 5000)][I(0, 2)]]),
  facadeWalls: api.scene.buildings.flatMap(b => b.surfaces.filter(f => f.kind === 'wall' && f.points.length >= 4).map(f => f.points)).filter((_, i) => i % 37 === 0).slice(0, 300),
  displayColour: ['#8bb0b4', '#101010', '#000000', '', '#zzzzzz', '#4fe3ff', '#644c08', '#0a0b10', 'abc', '#FFAA00', '#cffd2f'],
};
const TABLES = {share: D.GLOW.share, road: D.GLOW.road, cover: D.GLOW.cover, core: D.GLOW.core, twinkles: D.GLOW.twinkles, speed: D.BLINK.speed};
const sched = s => [s.type, s.launch, s.burst, s.lean ?? null, s.rise ?? null, s.tint ?? null, s.finale ? 1 : 0];
const pureJS = {
  schedule: pure.schedule.map(({kind, seq}) => { let i = 0; const out = C.schedule(kind, () => seq[i++]); return [i, ...out.map(sched)]; }),
  passGain: pure.passGain.map(([k, d, r, a]) => C.passGain(k, d, r, a)),
  durationOf: pure.durationOf.map(([k, r, a]) => C.durationOf(k, r, a)),
  centralPlots: pure.centralPlots.map(({kind, project, mainPlot}) => C.centralPlots(kind, {id: project, mainPlot: {id: mainPlot}}, city0.plotOwners, id => plots.get(id)?.ground ?? null).map(c => [c.id, c.d, c.main ? 1 : 0])),
  levelOf: pure.levelOf.map(D.levelOf),
  at: pure.at.map(([n, s]) => D.at(TABLES[n], s)),
  pick: pure.pick.map(([seed, ids, n]) => D.pick(seed, ids, n)),
  stream: pure.stream.map(([now, since, rate, life]) => D.stream(now, since, rate, life).flatMap(e => [e.i, e.age])),
  facadeWalls: pure.facadeWalls.map(pts => D.facadeWindows(pts).flat(2)),
  displayColour: pure.displayColour.map(c => G.displayColour(c)),
};

// ---- the scenario --------------------------------------------------------------------------------------------------------
const wall0 = Date.parse('2026-11-30T12:00:00Z');
const iso = ms => new Date(ms).toISOString();
const scenario = {
  steps: 26 * 60, sampleEvery: 30, drawEvery: 45, wall0, reloadAt: 10000, closeOnReload: F,
  celebrations: [
    {at: 0, items: [{id: 'c-old', kind: 'release', project: A, ts: iso(wall0 - 5000)}]},
    {at: 400, items: [{id: 'c1', kind: 'pr-opened', project: B, ts: iso(wall0 + 400 - 800)}]},
    {at: 1200, items: [{id: 'c2', kind: 'pr-merged', project: Cc, ts: iso(wall0 + 1200 - 300)}]},
    {at: 2500, items: [{id: 'c3', kind: 'release', project: A, ts: iso(wall0 + 2500)}]},
    {at: 3000, items: [{id: 'c4', kind: 'release', project: E, ts: iso(wall0 + 2900)}, {id: 'c5', kind: 'release', project: F, ts: iso(wall0 + 3000)},
      {id: 'c6', kind: 'pr-merged', project: X, ts: iso(wall0 + 3000)}, {id: 'c-stale', kind: 'release', project: B, ts: iso(wall0 + 3000 - 600000)},
      {id: 'c-nop', kind: 'release', project: '/nope', ts: iso(wall0 + 3000)}, {id: 'c-kind', kind: 'deploy', project: B, ts: iso(wall0 + 3000)},
      {id: 'c-future', kind: 'pr-opened', project: Dd, ts: iso(wall0 + 3000 + 30000)}, {id: 'c-bad', kind: 'pr-opened', project: Dd, ts: 'not a date'}]},
    {at: 9000, items: [{id: 'c7', kind: 'release', project: Dd, ts: iso(wall0 + 9000)}]},
  ],
  working: [
    {at: 0, ids: [B]},
    {at: 1500, ids: [B, B, B, A, A, X]},
    {at: 6000, ids: [B, B, B, Dd]},
    {at: 12000, ids: [B, E, E, E, E, F]},
    {at: 18000, ids: []},
  ],
};
const phases = [{name: 'live', reduce: false, lift: 0}, {name: 'reduced', reduce: true, lift: 0}, {name: 'lifted', reduce: false, lift: 0.75}];

// The recording painter: what celebrations.js and district-work.js call, flattened (Swift's RecordingPainter writes the same).
function recorder() {
  let calls = [];
  const style = s => Array.isArray(s) ? ['rgba', ...s] : s && s.grad ? ['grad', s.kind, ...s.args, s.stops.length, ...s.stops.flatMap(([t, c]) => [t, ...style(c)])] : ['css', String(s)];
  const pts = p => [p.length, ...p.flat()];
  const props = {depth: v => [v], fillStyle: v => style(v), strokeStyle: v => style(v), lineWidth: v => [v], globalAlpha: v => [v], globalCompositeOperation: v => [v]};
  const g = {
    save() { calls.push(['save']); }, restore() { calls.push(['restore']); }, beginPath() { calls.push(['beginPath']); }, closePath() { calls.push(['closePath']); },
    fill() { calls.push(['fill']); }, stroke() { calls.push(['stroke']); },
    translate(x, y) { calls.push(['translate', x, y]); }, scale(x, y) { calls.push(['scale', x, y]); }, rotate(a) { calls.push(['rotate', a]); },
    moveTo(x, y) { calls.push(['moveTo', x, y]); }, lineTo(x, y) { calls.push(['lineTo', x, y]); },
    ellipse(...a) { calls.push(['ellipse', ...a]); }, arc(...a) { calls.push(['arc', ...a]); }, fillRect(...a) { calls.push(['fillRect', ...a]); },
    ribbon(p, c, w, a, mode = 9) { calls.push(['ribbon', ...pts(p), ...style(c), ...w, ...a, mode]); },
    trail(p, c, w) { calls.push(['trail', ...pts(p), ...style(c), w]); },
    uplight(p, c, gain, gains) { calls.push(['uplight', ...pts(p), ...c, gain, gains == null ? 'null' : 'gains']); },
    createRadialGradient(...a) { const q = {grad: true, kind: 1, args: a, stops: []}; q.addColorStop = (t, c) => q.stops.push([t, c]); return q; },
    createLinearGradient(...a) { const q = {grad: true, kind: 2, args: a, stops: []}; q.addColorStop = (t, c) => q.stops.push([t, c]); return q; },
    take() { const c = calls; calls = []; return c; },
  };
  return new Proxy(g, {set(o, k, v) { if (props[k]) calls.push([k, ...props[k](v)]); else o[k] = v; return true; }});
}

function runJS({reduce, lift}) {
  const rec = recorder();
  const base = new Float32Array(api.windowState), state = new Float32Array(base.length);
  let city = structuredClone(city0), wall = wall0;
  const work = {sets: [], states: null, count: 0};
  const gpu = {painter: rec, scene: api.scene, depth: api.depth, shore: api.shore, windowState: state, baseWindowCount: api.baseWindowCount,
    streetPaths: api.streetPaths, roadPaths: api.roadPaths,
    growth: {plots: api.growth.plots, buildings: api.growth.buildings, get snapshot() { return city; }, point: (id, p) => lift ? [p[0], p[1] - (id % 5) * lift] : p, hubScale: () => 1},
    setWorkWindows(inst) { work.count = inst.length / 7; if (!work.count) return; work.pending = Array.from(inst); work.states = new Float32Array(work.count * 4); },
    writeWorkWindows(s) { if (!work.count) return; work.states.set(s); },
  };
  let celebrationsFeed = [];
  const motion = {matches: reduce};
  const cel = C.createCelebrations({gpu, replaying: false, baseState: base}, {feed: () => [{src: 'fx', celebrations: celebrationsFeed, projects: city.projects}], reduce: motion, search: ''});
  let working = [];
  const dw = D.createDistrictWork({gpu}, {feed: () => [{city, working}], reduce: motion, search: ''});
  const out = {events: [], samples: [], sets: [], draws: []};
  const started = new Set();
  for (let step = 0; step <= scenario.steps; step++) {
    const now = step * 1000 / 60;
    wall = wall0 + now; ctx.__wall = wall;
    if (step === Math.round(scenario.reloadAt * 60 / 1000)) {
      city = structuredClone(city0);
      for (const p of city.projects) if (p.id === scenario.closeOnReload) p.closed = true;
    }
    celebrationsFeed = scenario.celebrations.filter(c => c.at <= now).flatMap(c => c.items);
    working = scenario.working.filter(w => w.at <= now).at(-1).ids;
    state.set(base);
    work.pending = null;
    dw.update(now);
    if (work.pending) out.sets.push({step, inst: work.pending});
    cel.update(now);
    for (const e of cel.events) if (!started.has(e.id)) { started.add(e.id); out.events.push(eventJS(e)); }
    if (step % scenario.sampleEvery === 0) {
      const diff = [];
      for (let i = 0; i < state.length; i++) if (state[i] !== base[i] || Number.isNaN(state[i])) diff.push(i, state[i]);
      const ws = [];
      if (work.count) for (let j = 0; j < work.states.length; j++) if (work.states[j] !== 0) ws.push(j, work.states[j]);
      out.samples.push({step, state: diff, work: ws, count: work.count, lit: dw.stats().windows, live: cel.events.length});
    }
    if (step % scenario.drawEvery === 0) {
      rec.take();
      dw.draw(now);
      cel.draw(now);
      out.draws.push({step, calls: rec.take(), particles: cel.stats.particles, budget: cel.events.reduce((a, e) => a + e.count, 0)});
    }
  }
  out.stats = {queued: cel.stats.queued, started: cel.stats.started, skipped: cel.stats.skipped, maxLive: cel.stats.maxLive, maxParticles: cel.stats.maxParticles};
  return out;
}
const water = w => w ? [w.y, w.span, w.q] : null;
function eventJS(e) {
  return {id: e.id, kind: e.kind, colour: e.colour, anchor: e.anchor, ground: e.ground, sky: e.sky, reach: e.reach, waveAt: e.waveAt, duration: e.duration,
    count: e.count, windows: e.windows, water: water(e.water), buildings: e.buildings.flatMap(b => [b.b.id, b.d, b.main ? 1 : 0]),
    shells: e.shells.map(s => [...sched(s), s.R, ...s.from, ...s.at, water(s.water), s.particles.length, ...s.particles.flatMap(p => [...p.v, ...p.colour, p.life])])};
}

const js = {pure: pureJS, phases: phases.map(p => ({name: p.name, ...runJS(p)}))};
const input = {pure, city: city0, scenario, phases};
fs.writeFileSync(path.join(tmp, 'input.json'), JSON.stringify(input));
execFileSync(bin, [res, path.join(tmp, 'input.json'), path.join(tmp, 'swift.json')], {stdio: ['ignore', 'inherit', 'inherit'], maxBuffer: 1 << 30});
const sw = JSON.parse(fs.readFileSync(path.join(tmp, 'swift.json'), 'utf8'));

// ---- comparison -----------------------------------------------------------------------------------------------------------
// The first difference between two nested values: numbers within tol (abs, or relative above 1 when rel), the rest equal.
function diff(a, b, tol, rel, where = '') {
  if (typeof a === 'number' && typeof b === 'number') {
    if (Number.isNaN(a) || Number.isNaN(b)) return Number.isNaN(a) && Number.isNaN(b) ? null : `${where}: ${a} vs ${b}`;
    return Math.abs(a - b) <= tol * (rel ? Math.max(1, Math.abs(a)) : 1) ? null : `${where}: ${a} vs ${b} (Δ ${Math.abs(a - b).toExponential(2)})`;
  }
  if (Array.isArray(a) && Array.isArray(b)) {
    if (a.length !== b.length) return `${where}: length ${a.length} vs ${b.length}`;
    for (let i = 0; i < a.length; i++) { const d = diff(a[i], b[i], tol, rel, `${where}[${i}]`); if (d) return d; }
    return null;
  }
  if (a && b && typeof a === 'object' && typeof b === 'object') {
    for (const k of new Set([...Object.keys(a), ...Object.keys(b)])) { const d = diff(a[k], b[k], tol, rel, `${where}.${k}`); if (d) return d; }
    return null;
  }
  return a === b ? null : `${where}: ${JSON.stringify(a)?.slice(0, 80)} vs ${JSON.stringify(b)?.slice(0, 80)}`;
}
const check = (name, a, b, tol, rel = false) => { const d = diff(a, b, tol, rel); if (d) fail(`${name} ${d}`); else pass(`${name} (${Array.isArray(a) ? a.length + ' cases' : 'ok'}, tol ${tol}${rel ? ' rel' : ''})`); };

for (const k of Object.keys(pureJS)) check(`pure ${k}`, pureJS[k], sw.pure[k], 1e-9, true);
for (const [i, p] of js.phases.entries()) {
  const s = sw.phases[i], n = p.name;
  if (!s) { fail(`phase ${n}: no Swift output`); continue; }
  check(`${n} particles (events started: ${p.events.map(e => e.id).join(' ')})`, p.events, s.events, 1e-9, true);
  check(`${n} stats`, p.stats, s.stats, 0);
  // window state: compare as maps over every index either side changed
  let bad = null;
  for (const [k, a] of p.samples.entries()) {
    const b = s.samples[k];
    if (!b || a.step !== b.step) { bad = `sample ${k} missing`; break; }
    const ma = new Map(), mb = new Map();
    for (let j = 0; j < a.state.length; j += 2) ma.set(a.state[j], a.state[j + 1]);
    for (let j = 0; j < b.state.length; j += 2) mb.set(b.state[j], b.state[j + 1]);
    const base = sw.baseState;
    for (const i of new Set([...ma.keys(), ...mb.keys()])) { const x = ma.get(i) ?? base[i], y = mb.get(i) ?? base[i]; if (!(Math.abs(x - y) <= 1e-6)) { bad = `step ${a.step} window ${i >> 2}.${i & 3}: ${x} vs ${y}`; break; } }
    if (bad) break;
    const d = diff([a.work, a.count, a.lit, a.live], [b.work, b.count, b.lit, b.live], 1e-6, false, `step ${a.step} work`);
    if (d) { bad = d; break; }
  }
  if (bad) fail(`${n} window and work states ${bad}`);
  else pass(`${n} window and work states (${p.samples.length} samples, ${p.samples.reduce((a, x) => a + x.state.length / 2, 0)} changed windows, ${p.samples.reduce((a, x) => a + x.work.length / 2, 0)} lit work values, tol 1e-6)`);
  check(`${n} setWorkWindows (${p.sets.length} sets, ${p.sets.reduce((a, x) => a + x.inst.length / 7, 0)} windows)`, p.sets, s.sets, 1e-6);
  let first = null, calls = 0;
  for (const [k, a] of p.draws.entries()) {
    const b = s.draws[k];
    calls += a.calls.length;
    const d = diff(a, b, 1e-4, false, `step ${a.step}`);
    if (d) { first = d; break; }
  }
  if (first) fail(`${n} painter streams ${first}`); else pass(`${n} painter streams (${p.draws.length} frames, ${calls} calls, tol 1e-4)`);
  const peak = Math.max(...p.draws.map(d => d.particles)), budget = Math.max(...p.draws.map(d => d.budget));
  // PARTICLE_BUDGET: the stars drawn per frame stay under it; the counted budget is soft in the page itself (a trimmed show keeps
  // at least 20 % and 4 stars per shell), so the live count may pass 1500 by that floor: the same on both sides (particles above).
  const trimmedOver = p.events.some(e => e.shells.some(s => s[13] === 4));
  if (peak <= 1500 && (budget <= 1500 || trimmedOver)) pass(`${n} particle budget: drawn per frame ≤ ${peak} (≤ 1500); counted live ≤ ${budget}${budget > 1500 ? ' (the page floor of 4 stars per trimmed shell)' : ''}`);
  else fail(`${n} particle budget: drawn ${peak}, counted live ${budget}`);
}
// coverage: the scenario must keep exercising what it claims
const live = js.phases[0];
const cover = [
  ['all three kinds started', ['pr-opened', 'pr-merged', 'release'].every(k => live.events.some(e => e.kind === k))],
  ['the particle budget trimmed a release', live.events.some(e => e.shells.some(s => s[13] < {peony: 46, ring: 36, willow: 40, crossette: 8, palm: 7, spark: 18, small: 10}[s[0]]))],
  ['MAX_LIVE held an event in the queue', live.stats.maxLive === 4],
  ['stale, unknown, other-kind and malformed events never started', live.stats.skipped >= 1 && !live.events.some(e => ['c-old', 'c-stale', 'c-nop', 'c-kind', 'c-bad'].includes(e.id))],
  ['release windows flashed', live.samples.some(s => s.state.some((v, j) => j % 2 === 1 && Math.abs(v - 0.9) < 1e-6))],
  ['district windows dimmed and work windows lit at level 3', live.samples.some(s => s.lit > 0) && live.sets.length >= 3],
  ['the near-black project fell back to its display colour', live.events.some(e => e.id === 'c6')],
  [`an ad covers facade windows of a working territory (${darkUnderAd} windows of /fixture/dark, seated on plot ${seat.id})`, darkUnderAd >= 1 && scenario.working.some(w => w.ids.includes(X))],
];
for (const [what, ok] of cover) if (ok) pass(`coverage: ${what}`); else fail(`coverage: ${what}`);

// ---- Q-METAL-006: the page as it is ---------------------------------------------------------------------------------------
{
  const orig = await loadCity(assets, {globals: {URLSearchParams}});
  const C0 = await orig.page.import(path.join(assets, 'celebrations.js'));
  orig.page.script(path.join(tmp, 'clock.js'));
  orig.page.context.__wall = wall0;
  const state = orig.api.windowState, base = new Float32Array(state);
  let feed = [];
  const cel = C0.createCelebrations({gpu: orig.api, replaying: false, baseState: base}, {feed: () => [{src: 'fx', celebrations: feed, projects: city0.projects}], reduce: {matches: false}, search: ''});
  orig.api.setGrowth(city0, false, false);
  cel.update(0);
  feed = [{id: 'nan', kind: 'release', project: E, ts: iso(wall0)}];   // E's main plot carries a building with scene windows
  cel.update(1);
  const e = cel.events[0];
  state.set(base); orig.page.context.__wall = wall0 + 2500; cel.update(2500);
  const nan = e ? e.windows.filter(i => Number.isNaN(state[i * 4 + 3])).length : -1;
  if (e && nan > 0) pass(`Q-METAL-006: the page writes NaN into ${nan} of ${e.windows.length} release windows' alpha (the port uses the window centre: DEVIATION)`);
  else fail(`Q-METAL-006: expected NaN window alpha from the page's release flash, got ${nan}`);
}

if (opt('--out')) { fs.mkdirSync(opt('--out'), {recursive: true}); fs.copyFileSync(path.join(tmp, 'input.json'), path.join(opt('--out'), 's7-input.json')); }
if (!keep) fs.rmSync(tmp, {recursive: true, force: true}); else console.log('kept', tmp);
console.log(fails ? `S7 PARITY: ${fails} FAILED` : 'S7 PARITY: ALL PASS');
process.exit(fails ? 1 : 0);
