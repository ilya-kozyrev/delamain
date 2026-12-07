// S6 parity (METAL-PORT.md, sections 4.2 and 5.1): hubs.js, growth.js and main.js `hubHeights`, the page's own code in Node,
// against Growth.swift / Hubs.swift on the same inputs. Pure functions on seeded random inputs and on the scene's buildings,
// `lift[]` against `growth.point` for all 3937 buildings (the fixture /city, then the same city with levels, then with hub
// factors), the height animation over a scripted context sequence (the real `hubHeights` cut out of main.js), and the call
// stream of `HubLights.draw` against `createHubLights().draw`. Tolerance 1e-9 everywhere.
// Usage: node viz/saver/tests/s6-parity.mjs --bin <s6-dump> [--res <Resources dir with sim.json>] [--perturb factor|lift|heights|clearance|draw|colour]
// Exit 0 when every check passes. A perturbation is applied on the Swift side only and must make its check fail; s6-offscreen.sh
// also builds mutated copies of the port (--bin) that must fail.
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const viz = path.resolve(here, '../..');
const args = process.argv.slice(2);
const opt = k => { const i = args.indexOf(k); return i >= 0 ? args[i + 1] : null; };
const bin = opt('--bin');
const res = opt('--res') || path.join(viz, 'build/DelamainLive.saver/Contents/Resources');
const perturb = opt('--perturb') || '';
if (!bin) { console.error('usage: s6-parity.mjs --bin <s6-dump> [--res <dir>] [--perturb name]'); process.exit(2); }
const read = p => fs.readFileSync(path.join(viz, p), 'utf8');
const json = p => JSON.parse(read(p));

// The page's modules: ES modules, imported as they are. hubs.js asks for matchMedia when it creates the lights.
const media = { reduced: false };
globalThis.matchMedia = () => ({ matches: media.reduced });
const { hubSignal, hubGeometry, hubHeightFactor, scalableHub, scaledBuilding, raiseClearance, createHubLights } = await import(path.join(viz, 'assets/gl/hubs.js'));
const { displayColour, liftPoint, createGrowthModel } = await import(path.join(viz, 'assets/gl/growth.js'));
const { createFlightPlanner, settle } = await import(path.join(viz, 'assets/gl/flight.js'));

const S = json('assets/gl/scene.json'), live = json('assets/gl/live-data.json'), plotsGeometry = json('assets/gl/growth-plots.json');
const city = json('saver/tests/fixtures/city.json');
const main = read('assets/gl/main.js');

// ---- inputs ----------------------------------------------------------------------------------------------------------------
let seed = 20261130;
const rnd = () => { seed = (seed + 0x6D2B79F5) | 0; let t = Math.imul(seed ^ (seed >>> 15), 1 | seed); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296; };
const pick = a => a[Math.floor(rnd() * a.length)];
const at = (x, y) => S.buildings.reduce((a, b) => Math.hypot(b.ground[0] - x, b.ground[1] - y) < Math.hypot(a.ground[0] - x, a.ground[1] - y) ? b : a, S.buildings[0]);
const wallHeight = b => Math.max(0, ...b.surfaces.filter(f => f.kind === 'wall').map(f => f.points[1][1] - f.points[2][1]));
const padBuildings = [...new Map(live.pads.map(p => { const b = at(...p.g); return [b.id, b]; })).values()];
const scalable = S.buildings.filter(scalableHub), hubBuildings = padBuildings.filter(scalableHub);
const ownerPad = S.pads.filter(p => p[3] === 'hero').sort((a, b) => b[4] - a[4])[0];
const ownerHeight = wallHeight(at(ownerPad[5][0] * .75, ownerPad[5][1] * .75 - 40));
const tall = [...hubBuildings].sort((a, b) => wallHeight(b) - wallHeight(a));   // the owner cap bites on the tall ones
// a house the owner cap holds below even a fresh hub's 1.5x (0.9 x owner height / its own)
const capped = scalable.find(b => { const f = hubHeightFactor(350000, { height: wallHeight(b), ownerHeight }); return f > 1 && f < 1.5; });
if (!capped) throw Error('no capped hub house in the scene');

const input = { res: {}, factor: [], signal: [], colour: [], liftPoints: [], scaled: [], clearance: [], lifts: [], heights: [], draw: [] };

// hubHeightFactor: the context grid including every rounding tie, heights and owner caps, closed hubs
for (let j = 0; j <= 90; j++) input.factor.push({ ctx: 350000 * j / 90, open: true, height: 20, owner: null });
for (let m = 15; m <= 24; m++) for (const e of [-1e-6, 0, 1e-6]) input.factor.push({ ctx: 350000 * (m + .5 - 15) / 9 + e * 350000, open: true, height: 20, owner: null });
for (const ctx of [-5, 0, 1, 349999, 350000, 350001, 900000]) for (const open of [true, false]) input.factor.push({ ctx, open, height: 30, owner: ownerHeight });
for (const b of tall.slice(0, 6)) for (const ctx of [0, 175000, 350000]) input.factor.push({ ctx, open: true, height: wallHeight(b), owner: ownerHeight });
for (let i = 0; i < 300; i++) { const h = 3 + rnd() * 250; input.factor.push({ ctx: Math.floor(rnd() * 400000), open: rnd() > .1, height: h, owner: rnd() < .3 ? null : h * (1 + rnd() * 3) }); }
for (let i = 0; i < 200; i++) input.signal.push({ q: Math.floor(rnd() * 3), now: rnd() * 3.6e6, reduced: rnd() < .25 });
for (const now of [0, 250, 500, 750, 1000, 1500, 3000]) for (const q of [0, 1]) input.signal.push({ q, now, reduced: false });
const hex = () => '#' + Array.from({ length: 6 }, () => '0123456789abcdef'[Math.floor(rnd() * 16)]).join('');
for (let i = 0; i < 300; i++) input.colour.push(i % 7 === 0 ? hex().toUpperCase().replace('#', '#') : hex());
input.colour.push('#000000', '#ffffff', '#ff0000', '#00ff00', '#0000ff', '#ffff00', '#8bb0b4', '#9614ad', '#47667a', '#644c08', 'red', '', '#12345', '#1234567', '#12345g', '#AbCdEf');
for (const p of city.projects) input.colour.push(p.colour);
// liftPoint: the building's own vertices (every branch of the wall search) and points around them
for (let i = 0; i < 400; i++) {
  const b = pick(S.buildings), f = pick(b.surfaces), p = pick(f.points);
  const jitter = i % 2 ? [0, 0] : [(rnd() - .5) * 6, (rnd() - .5) * 40];
  input.liftPoints.push({ b: b.id, lift: i % 5 === 0 ? 0 : (rnd() - .2) * 2.2, p: [p[0] + jitter[0], p[1] + jitter[1]] });
}
for (let i = 0; i < 300; i++) { const b = pick(S.buildings), f = pick(b.surfaces); input.liftPoints.push({ b: b.id, lift: .09 * (i % 4), p: f.points[i % f.points.length] }); }
for (let i = 0; i < 200; i++) input.scaled.push({ b: pick(scalable).id, k: i % 6 === 0 ? 1 : 1 + Math.round(rnd() * 14) / 10 });
for (const b of hubBuildings) for (const k of [1.5, 2, 2.4]) input.scaled.push({ b: b.id, k });
// clearance: patch the obstacles of random houses in sequence, some twice
for (let i = 0; i < 120; i++) input.clearance.push({ b: (i % 4 === 3 ? input.clearance[i - 1].b : pick(scalable).id), k: [1.5, 2, 2.4, 1, 1.7, 1.2][i % 6] });
// lift[]: the fixture city; the same city with levels 0..4 and some reserved plots; and with hub factors on top
const owned = city.projects.map(p => p.id);   // the fixture city owns few plots; here most plots belong to a project, a few to nobody known
const levelled = structuredClone(city.plotOwners).map((o, i) => ({ ...o, owner: i % 11 === 0 ? '/nobody' : owned[i % owned.length], level: (i * 7 + 3) % 5, reserved: i % 53 === 0 ? true : o.reserved }));
const hubScaleCase = [...hubBuildings.slice(0, 20), ...scalable.slice(0, 20)].map((b, i) => [b.id, [1, 1.5, 2, 2.4, 1.3][i % 5]]);
hubScaleCase.push([padBuildings.find(b => !scalableHub(b)).id, 1.4]);
input.lifts = [
  { name: 'fixture /city', plotOwners: city.plotOwners, projects: city.projects.map(p => p.id), hubScales: [] },
  { name: 'levels 0..4, reserved plots', plotOwners: levelled, projects: city.projects.map(p => p.id), hubScales: [] },
  { name: 'levels and hub factors', plotOwners: levelled, projects: city.projects.map(p => p.id), hubScales: hubScaleCase },
];
// hubHeights: 80 s at 1/60 s from t0; the lists change at the steps given, so every branch of the animation runs
{
  const [A, B, C, D, E, F, G] = hubBuildings.slice(0, 7), plain = padBuildings.find(b => !scalableHub(b));
  const L = (...e) => e.map(([b, ctx, open]) => ({ building: b.id, ctx, open: open !== false }));
  const events = [
    [0, L([A, 0], [B, 175000], [C, 350000], [plain, 350000])],                              // first sight: the height at once; a landmark ignored
    [60 * 4, L([A, 350000], [B, 175000], [C, 350000])],                                      // 4 s: A asks for more, the 10 s gap holds it
    [60 * 11.5, L([A, 350000], [B, 0], [C, 350000])],                                       // A rises at 11 s; B falls
    [60 * 13, L([A, 0], [B, 0], [C, 350000], [D, 90000])],                                  // A turns back mid-rise (held); D placed later: fresh
    [60 * 20, L([A, 0], [B, 0], [C, 350000], [D, 90000], [E, 350000], [E, 100000])],        // two entries for one building: the larger wins
    [60 * 24, L([A, 120000], [B, 0], [C, 350000], [D, 90000], [E, 350000])],
    [60 * 31, L([A, 120000], [B, 350000], [D, 90000], [E, 350000])],                        // C closed: back to the plain house
    [60 * 36, L([A, 120000], [B, 350000], [C, 20000], [D, 90000], [E, 350000], [F, 350000])],
    [60 * 41, L([A, 350000], [B, 350000], [C, 20000], [D, 90000], [E, 349999], [F, 350000], [G, 175000])],
    [60 * 52, L([A, 350000], [B, 175000], [C, 350000], [D, 0], [E, 0], [F, 0, false], [G, 175000])],  // F closed but listed: factor 1
    [60 * 60, L([A, 0], [B, 0], [C, 0], [D, 0], [E, 0], [G, 350000])],
    [60 * 66, L([G, 350000])],                                                              // everything else closed
  ];
  for (const reduced of [false, true]) input.heights.push({ reduced, t0: 1000, dtMs: 1000 / 60, steps: 60 * 80, events });
  // a tall house: the owner cap holds the factor below even the fresh 1.5
  input.heights.push({ reduced: false, t0: 5000, dtMs: 1000 / 60, steps: 60 * 30, events: [[0, L([capped, 0])], [60 * 11, L([capped, 350000])]] });
}
// HubLights.draw: open hubs of every kind, with and without questions, grown and plain, both motion settings
for (const [i, c] of [[0, false], [250, false], [500, false], [777, false], [1500.5, false], [2999, false], [31337, true], [0, true]].entries()) {
  const hubs = hubBuildings.slice(0, 5).map((b, j) => ({ building: b.id, colour: city.projects[(i + j) % city.projects.length].colour, questions: (i + j) % 3 === 0 ? 2 : 0 }));
  hubs.push({ building: S.buildings[5].id, colour: 'not-a-colour', questions: 1 }, { building: padBuildings.find(b => !scalableHub(b)).id, colour: '#ffffff', questions: 0 });
  input.draw.push({ hubs, hubScales: i % 2 ? hubBuildings.slice(0, 5).map((b, j) => [b.id, [2.4, 1.5, 1, 2, 1.8][j]]) : [], now: c[0], reduced: c[1] });
}

// HubsModule on the S4 fixture: the same city, state and viewport the S4 parity runs (scenario.json cityPatch), no events
{
  const scenario = json('saver/tests/fixtures/scenario.json'), cityData = json('saver/tests/fixtures/city.json');
  cityData.projects.push(...scenario.cityPatch.projects);
  input.module = { gl: path.join(viz, 'assets/gl'), src: 'http://fixture', city: cityData, state: json('saver/tests/fixtures/state.json'),
    viewport: scenario.viewport, t0: 20000, dtMs: 1000 / 60, steps: 60 * 20 };
}

// ---- the page's side ------------------------------------------------------------------------------------------------------
const flat = pts => pts.flat();
const geom = G => G && [G.id, G.height, G.layer, flat(G.roof), G.centre, G.width, G.base, G.tip, G.spire, G.column, G.walls.map(f => [f.layer, flat(f.points)]), G.ground, G.radius];
function growthModel(c, hubScales) {
  const g = createGrowthModel(S, plotsGeometry);
  g.set({ plotOwners: c.plotOwners, projects: city.projects.filter(p => c.projects.includes(p.id)) }, false, false);
  for (const [id, k] of hubScales) g.setHubScale(id, k);
  return g;
}
function recorder() {
  const ev = []; let gid = 0;
  const style = v => Array.isArray(v) ? ['rgba', ...v] : ['grad', v.id];
  const g = {};
  for (const k of ['depth', 'lineWidth', 'globalAlpha', 'globalCompositeOperation']) Object.defineProperty(g, k, { set(v) { ev.push([k, v]); }, get() { return 0; } });
  for (const k of ['fillStyle', 'strokeStyle']) Object.defineProperty(g, k, { set(v) { ev.push([k, ...style(v)]); }, get() { return null; } });
  for (const m of ['save', 'restore', 'beginPath', 'closePath', 'fill', 'stroke']) g[m] = () => ev.push([m]);
  for (const m of ['moveTo', 'lineTo', 'ellipse', 'fillRect']) g[m] = (...a) => ev.push([m, ...a]);
  g.uplight = (pts, c, gain, gains) => ev.push(['uplight', flat(pts), [...c], gain, gains ?? null]);
  for (const [m, tag] of [['createRadialGradient', 'createRadial'], ['createLinearGradient', 'createLinear']])
    g[m] = (...a) => { const id = gid++; ev.push([tag, id, ...a]); return { id, addColorStop: (t, c) => ev.push(['stop', id, t, ...c]) }; };
  return { g, ev };
}
// main.js hubHeights and the lines it stands on, cut out of the page's source and run with the page's own modules
const slice = main.slice(main.indexOf('const HUB_RISE_MS='), main.indexOf('function growthGround('));
if (!slice.includes('function hubHeights(')) throw Error('hubHeights not found in main.js');
const buildingAtLine = /^const buildingAt=.*$/m.exec(main)[0];
let lastGrowth = null;
function runHeights(spec) {
  const growth = lastGrowth = spec.plain ? growthModel({ plotOwners: [], projects: [] }, []) : growthModel({ plotOwners: city.plotOwners, projects: city.projects.map(p => p.id) }, []);
  const flight = createFlightPlanner(S.buildings), log = { clr: [], walls: 0, moved: 0 };
  const motion = { matches: spec.reduced };
  const body = `let wallsFn=null;const windows=[],instanceBuffer=null,depth=()=>0;${buildingAtLine}\n${slice}\nreturn {hubHeights,hubState,hubLifts,clearK};`;
  const names = ['S', 'growth', 'flight', 'raiseClearance', 'scaledBuilding', 'scalableHub', 'hubHeightFactor', 'settle', 'createArrivalWalls', 'matchMedia', 'performance',
    'hubLights', 'gl', 'buildCityMesh', 'buildHubMesh', 'indexCommands', 'freeMesh', 'commandIndex', 'selectedCache'];
  let perf = 0;
  const values = [S, growth, flight, (o, b, k) => { log.clr.push([b.id, k]); return raiseClearance(o, b, k); }, scaledBuilding, scalableHub, hubHeightFactor, settle,
    () => { log.walls = 1; return () => {}; }, () => motion, { now: () => perf++ }, { reset() { log.moved = 1; } }, new Proxy({}, { get: () => () => {} }), () => {}, () => {}, () => {},
    m => null, { windows: new Map(), commands: new Map() }, new Map()];
  const page = new Function(...names, body)(...values);
  const out = [];
  let list = [];
  for (let n = 0; n < spec.steps; n++) {
    for (const [from, l] of spec.events) if (from === n) list = l;
    log.clr = []; log.walls = 0; log.moved = 0;
    page.hubHeights(list.map(h => ({ ...h })), spec.t0 + n * spec.dtMs);
    out.push({ s: [...page.hubState].map(([id, s]) => [id, s.k, s.from, s.to, s.start, s.changed]), l: [...page.hubLifts].sort((a, b) => a[0] - b[0]),
      c: [...page.clearK].sort((a, b) => a[0] - b[0]), clr: log.clr.slice(), w: log.walls, m: log.moved, hs: [...page.hubState.keys()].map(id => growth.hubScale(id)) });
  }
  return out;
}
const buildingById = new Map(S.buildings.map(b => [b.id, b]));
const t0 = Date.now();
const expected = {
  factor: input.factor.map(c => hubHeightFactor(c.ctx, { open: c.open, height: c.height, ownerHeight: c.owner ?? Infinity })),
  signal: input.signal.map(c => { const s = hubSignal(c.q, c.now, c.reduced); return [s.gold ? 1 : 0, s.k]; }),
  colour: input.colour.map(displayColour),
  scalable: S.buildings.filter(scalableHub).map(b => b.id),
  geometry: S.buildings.map(b => geom(hubGeometry(b))),
  liftPoints: input.liftPoints.map(c => liftPoint(buildingById.get(c.b), c.p, c.lift)),
  scaled: input.scaled.map(c => scaledBuilding(buildingById.get(c.b), c.k).surfaces.map(f => flat(f.points))),
  ownerHeight,
};
{
  const obstacles = createFlightPlanner(S.buildings).obstacles, snap = () => obstacles.map(o => [o.id, o.height, flat(o.polygon)]);
  const before = snap(), counts = input.clearance.map(c => raiseClearance(obstacles, buildingById.get(c.b), c.k));
  expected.clearance = { before, counts, after: snap() };
}
expected.lifts = input.lifts.map(c => {
  const g = growthModel(c, c.hubScales);
  return S.buildings.map(b => b.surfaces.map(f => flat(f.points.map(p => g.point(b.id, p)))));
});
expected.heights = input.heights.map(runHeights);
expected.draw = input.draw.map(c => {
  media.reduced = c.reduced;
  const growth = growthModel({ plotOwners: city.plotOwners, projects: city.projects.map(p => p.id) }, c.hubScales);
  const lights = createHubLights({ depth: l => .75 - 1.5 * l / S.maxLayer, buildings: S.buildings, point: (id, p) => growth.point(id, p) });
  lights.set(c.hubs);
  const { g, ev } = recorder();
  lights.draw(g, c.now);
  return { events: ev, signs: c.hubs.map(h => geom(lights.geometry(h.building))) };
});
console.log(`JS side computed in ${((Date.now() - t0) / 1000).toFixed(1)} s`);

// ---- the Swift side ----------------------------------------------------------------------------------------------------------
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 's6-parity-'));
fs.writeFileSync(path.join(tmp, 'input.json'), JSON.stringify(input));
const swift = Date.now();
execFileSync(bin, [res, path.join(tmp, 'input.json'), path.join(tmp, 'output.json')], { stdio: 'inherit', env: { ...process.env, S6_PERTURB: perturb } });
const actual = JSON.parse(fs.readFileSync(path.join(tmp, 'output.json'), 'utf8'));
console.log(`Swift side ran in ${((Date.now() - swift) / 1000).toFixed(1)} s`);
fs.rmSync(tmp, { recursive: true, force: true });

// ---- comparing -----------------------------------------------------------------------------------------------------------------
const TOL = 1e-9;
let failures = 0;
/** The first difference between a and b: numbers within TOL, everything else exact. */
function firstDiff(a, b, where = '') {
  if (typeof a === 'number' && typeof b === 'number') return Math.abs(a - b) <= TOL ? null : `${where}: ${a} vs ${b} (|d| ${Math.abs(a - b).toExponential(2)})`;
  if (Array.isArray(a) && Array.isArray(b)) {
    if (a.length !== b.length) return `${where}: length ${a.length} vs ${b.length}`;
    for (let i = 0; i < a.length; i++) { const d = firstDiff(a[i], b[i], `${where}[${i}]`); if (d) return d; }
    return null;
  }
  if (a && b && typeof a === 'object' && typeof b === 'object') {
    for (const k of new Set([...Object.keys(a), ...Object.keys(b)])) { const d = firstDiff(a[k], b[k], `${where}.${k}`); if (d) return d; }
    return null;
  }
  return a === b ? null : `${where}: ${JSON.stringify(a)} vs ${JSON.stringify(b)}`;
}
function check(name, diff) {
  if (diff) { failures++; console.log(`FAIL ${name}: ${diff}`); } else console.log(`PASS ${name}`);
}
check(`owner tower height ${ownerHeight.toFixed(2)} (main.js ownerHeight)`, firstDiff(expected.ownerHeight, actual.ownerHeight, 'ownerHeight'));
check(`hubHeightFactor: ${input.factor.length} cases (context grid, rounding ties, caps, closed)`, firstDiff(expected.factor, actual.factor, 'factor'));
check(`hubSignal: ${input.signal.length} cases`, firstDiff(expected.signal, actual.signal, 'signal'));
check(`displayColour: ${input.colour.length} colours`, firstDiff(expected.colour.map(h => h), actual.colour, 'colour'));
check(`scalableHub: ${S.buildings.length} buildings, ${expected.scalable.length} scalable`, firstDiff(expected.scalable, actual.scalable, 'scalable'));
check(`hubGeometry: ${S.buildings.length} buildings`, firstDiff(expected.geometry, actual.geometry, 'geometry'));
check(`liftPoint: ${input.liftPoints.length} points`, firstDiff(expected.liftPoints, actual.liftPoints, 'liftPoints'));
check(`scaledBuilding: ${input.scaled.length} buildings at factor k`, firstDiff(expected.scaled, actual.scaled, 'scaled'));
check(`raiseClearance: ${expected.clearance.before.length} obstacles, ${input.clearance.length} patches`, firstDiff(expected.clearance, actual.clearance, 'clearance'));
for (const [i, c] of input.lifts.entries()) {
  check(`lift[] against growth.point, all ${S.buildings.length} buildings: ${c.name}`, firstDiff(expected.lifts[i], actual.lifts[i].points, `lifts[${i}]`));
}
// Swift-internal consistency, not a JS comparison: fillLift writes Float(liftCoefficient) and growth.point equals liftPoint with that coefficient
check('Swift-internal: lift[] is Float(liftCoefficient) and growth.point agrees with liftPoint (not compared with JS)', actual.lifts.every(l => l.consistent) ? null : 'fillLift / growth.point / liftPoint disagree');
for (const [i, c] of input.heights.entries()) {
  const label = `hubHeights ${i < 2 ? (c.reduced ? 'reduced motion' : '3 s rise, 10 s gap') : 'owner cap'}, ${c.steps} steps`;
  check(`${label}: factor, lift, clearance calls, walls rebuilds`, firstDiff(expected.heights[i], actual.heights[i], `heights[${i}]`));
}
for (const [i, c] of input.draw.entries()) check(`HubLights.draw ${i} (now ${c.now}, ${c.reduced ? 'reduced' : 'motion'}): ${expected.draw[i].events.length} painter calls, hub geometry`, firstDiff(expected.draw[i], actual.draw[i], `draw[${i}]`));

// HubsModule on the fixture LiveState: the page's heights and growth, from the hub list the module itself reached (that list is
// compared with live.js draw() by s4-state-parity.mjs, which s6-offscreen.sh runs against this port)
{
  const mod = actual.module, depth = l => .75 - 1.5 * l / S.maxLayer;
  const run = runHeights({ reduced: false, plain: true, t0: input.module.t0, dtMs: input.module.dtMs, steps: input.module.steps, events: [[0, mod.heights]] });
  const growth = lastGrowth, lights = createHubLights({ depth, buildings: S.buildings, point: (id, p) => growth.point(id, p) });
  media.reduced = false;
  lights.set(mod.set);
  const anchors = mod.set.map(h => { const G = lights.geometry(h.building); return G ? [G.base[0], G.base[1], G.spire] : null; });
  const factors = run.at(-1).s.map(([id, k]) => [id, k]).sort((a, b) => a[0] - b[0]);
  check(`HubsModule: the lights hold the hub list the module listed (${mod.set.length} hubs)`, firstDiff(mod.set, mod.lights, 'lights'));
  check('HubsModule: hub factors after 20 s equal main.js hubHeights on the same list', firstDiff(factors, mod.factors, 'factors'));
  check('HubsModule: signAnchor follows growth (growth.point + hubs.js geometry), 1e-9', firstDiff(anchors, mod.anchors, 'anchors'));
  const moved = mod.anchors.filter((a, i) => a && mod.sceneAnchors[i] && Math.hypot(a[0] - mod.sceneAnchors[i][0], a[1] - mod.sceneAnchors[i][1]) > 1).length;
  for (const [name, ok] of [[`module: ${mod.set.length} hubs listed`, mod.set.length >= 2], [`module: ${factors.filter(f => f[1] > 1).length} hubs raised`, factors.some(f => f[1] > 1)],
    [`module: ${moved} sign anchors differ from the scene.json anchor (the growth path is the one read)`, moved >= 1]]) { if (!ok) failures++; console.log(`${ok ? 'PASS' : 'FAIL'} coverage: ${name}`); }
}

// coverage: the scenario must exercise what the checks claim
const cov = [];
const lvl = expected.lifts[1], plain = expected.lifts[0];
const raised = lvl.filter((b, i) => b.some((f, j) => f.some((v, k) => v !== plain[i][j][k]))).length;
cov.push([`levels lift buildings (${raised})`, raised > 1000]);
const hubLift = expected.lifts[2].filter((b, i) => b.some((f, j) => f.some((v, k) => v !== lvl[i][j][k]))).length;
cov.push([`hub factors change buildings (${hubLift})`, hubLift >= 20]);
const h0 = expected.heights[0];
const sum = (r, f) => r.reduce((n, x) => n + f(x), 0);
cov.push([`animated run: clearance calls (${sum(h0, x => x.clr.length)}), walls rebuilds (${sum(h0, x => x.w)})`, sum(h0, x => x.clr.length) >= 8 && sum(h0, x => x.w) >= 6]);
cov.push([`animated run: a rise and a fall in flight`, h0.some(x => x.s.some(s => s[4] !== 0 && s[3] > s[2])) && h0.some(x => x.s.some(s => s[4] !== 0 && s[3] < s[2]))]);
cov.push([`animated run: a change held back by the 10 s gap`, h0.some((x, n) => n > 240 && n < 660 && x.s.some(s => s[0] === input.heights[0].events[0][1][0].building && s[1] === s[2] && s[3] === s[2]))]);
cov.push([`reduced run: no rise in flight`, expected.heights[1].every(x => x.s.every(s => s[4] === 0))]);
const capK = expected.heights[2].at(-1).s[0];
cov.push([`owner cap: the tall hub is held at ${capK[1]}, below the fresh 1.5`, capK[1] > 1 && capK[1] < 1.5 && capK[1] === expected.heights[2][0].s[0][1]]);
cov.push([`draw: gold and project beacons, grown and plain hubs`, expected.draw.some(d => d.events.some(e => e[0] === 'fillStyle' && e[2] === 255 / 255 && e[3] === 215 / 255))]);
for (const [name, ok] of cov) { if (!ok) failures++; console.log(`${ok ? 'PASS' : 'FAIL'} coverage: ${name}`); }

console.log(failures ? `S6 PARITY: ${failures} FAILED` : 'S6 PARITY: ALL PASS');
process.exit(failures ? 1 : 0);
