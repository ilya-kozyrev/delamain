// S3 parity (METAL-PORT.md, sections 4.2 S3 and 5.1): painter.js in a Node vm against the Swift port, per pass.
// The JS side is the page's painter.js under a recording WebGL stub: after the scenario, `upload()` hands over the
// vertex data and `draw(1)` / `draw(0)` issue the glow and the main batches; their drawArrays ranges, in order, are the
// soft and the sharp stream. Adjacent ranges with the same texture and blend are one batch, as the port batches.
// The Swift side is `s3-scenario dump`. Checked per stream: vertex count, every float within 1e-4, batches (start,
// count, image, lighter) equal; the number of batches is the number of texture/blend changes inside the stream.
// Usage: node viz/saver/tests/s3-painter-parity.mjs --bin <s3-scenario> [--scenario <json>] [--random <seed>]...
//   --scenario: a scenario file (default tests/s3-scenario.json). --random <seed> (repeatable): also a generated
//   scenario of 400 calls from that seed (degenerate ribbons, transforms, nested save/restore, every style form).
// Exit 0 when every scenario passes; the first divergence (stream, vertex, field, values) is printed on a failure.
import {execFileSync} from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {ensureVmModules, createPage} from '../metal/stub-webgl.mjs';
import {play} from './s3-play.mjs';

ensureVmModules();
const here = path.dirname(fileURLToPath(import.meta.url));
const args = process.argv.slice(2);
const opt = k => { const i = args.indexOf(k); return i >= 0 ? args[i + 1] : null; };
const all = k => args.flatMap((a, i) => a === k ? [args[i + 1]] : []);
const bin = opt('--bin');
if (!bin) { console.error('usage: s3-painter-parity.mjs --bin <s3-scenario> [--scenario <json>] [--random <seed>]...'); process.exit(2); }
const TOL = 1e-4;
const FIELDS = ['x', 'y', 'z', 'r', 'g', 'b', 'a', 'u', 'v', 'mode'];

// ---- painter.js under a recording GL ---------------------------------------------------------------------------------
const page = createPage();
const {createPainter} = await page.import(path.join(here, '../../assets/gl/painter.js'));
function recordingGL() {
  const rec = {data: null, draws: [], texName: new Map(), bound: null, dst: null};
  const K = {ONE: 1, SRC_ALPHA: 0x302, ONE_MINUS_SRC_ALPHA: 0x303, TEXTURE_2D: 0x0de1, ARRAY_BUFFER: 0x8892};
  let next = 1;
  const methods = {
    createTexture: () => ({tex: next++}),
    bindTexture(target, t) { rec.bound = t; },
    texImage2D(...a) { rec.texName.set(rec.bound, a[a.length - 1].name); },
    blendFunc(s, d) { rec.dst = d; },
    bufferSubData(target, offset, data) { rec.data = Float32Array.from(data); },
    drawArrays(mode, first, count) {
      rec.draws.push({first, count, image: rec.bound ? rec.texName.get(rec.bound) : null, lighter: rec.dst === K.ONE});
    },
  };
  let named = 0x10000;
  const gl = new Proxy({}, {get(_, p) {
    if (p in K) return K[p];
    if (p in methods) return methods[p];
    if (typeof p === 'string' && /^[A-Z0-9_]+$/.test(p)) return named++;
    return () => ({});
  }});
  return {gl, rec};
}
const H = {program: () => ({}), transform: '', camera() {}, uniform() {}};

function jsStreams(scenario) {
  const {gl, rec} = recordingGL();
  const g = createPainter(gl, H);
  const images = Object.fromEntries(Object.entries(scenario.images || {}).map(([name, [width, height]]) => [name, {name, width, height}]));
  g.reset();
  play(g, scenario, images);
  g.upload();
  const out = {};
  for (const [name, emission] of [['soft', 1], ['sharp', 0]]) {
    rec.draws = [];
    g.draw(emission);
    const vertices = [], batches = [];
    for (const d of rec.draws) {
      for (let k = d.first * 10; k < (d.first + d.count) * 10; k++) vertices.push(rec.data[k]);
      const last = batches.at(-1), start = vertices.length / 10 - d.count;
      if (last && last.image === d.image && last.lighter === d.lighter) last.count += d.count;
      else batches.push({start, count: d.count, image: d.image, lighter: d.lighter});
    }
    out[name] = {vertices, batches, drawCalls: rec.draws.length};
  }
  out.total = g.vertices;
  return out;
}

// ---- a random scenario ---------------------------------------------------------------------------------------------------
function randomScenario(seed, n = 400) {
  let s = seed >>> 0;
  const rnd = () => { s = (s + 0x6d2b79f5) >>> 0; let t = s; t = Math.imul(t ^ (t >>> 15), t | 1); t ^= t + Math.imul(t ^ (t >>> 7), t | 61); return ((t ^ (t >>> 14)) >>> 0) / 4294967296; };
  const R = (a, b) => +(a + rnd() * (b - a)).toFixed(3), I = (a, b) => Math.floor(a + rnd() * (b - a + 1)), pick = a => a[I(0, a.length - 1)];
  const hex = () => '#' + (rnd() < .5 ? [0, 0, 0].map(() => I(0, 15).toString(16)).join('') : [0, 0, 0].map(() => I(0, 255).toString(16).padStart(2, '0')).join(''));
  const colour = () => pick([hex, () => `rgba(${I(0, 255)},${I(0, 255)},${I(0, 255)},${R(0, 1)})`, () => `rgb(${I(0, 255)}, ${I(0, 255)}, ${I(0, 255)})`,
    () => [R(0, 1), R(0, 1), R(0, 1), R(0, 1)]])();
  const pts = (k, closed) => {
    const p = [[R(100, 1700), R(50, 730)]];
    for (let i = 1; i < k; i++) {
      const q = p[i - 1], kind = rnd();
      p.push(kind < .1 ? [...q] : kind < .25 ? [q[0] + (q[0] - (p[i - 2] || q)[0]), q[1] + (q[1] - (p[i - 2] || q)[1])] : [q[0] + R(-80, 80), q[1] + R(-60, 60)]);
    }
    if (closed) p.push([...p[0]]);
    return p;
  };
  const calls = [], images = {'c-a-l': [256, 256], 'c-b-m': [256, 256]};
  let depth = 0, grads = 0;
  for (let i = 0; i < n; i++) {
    const r = rnd();
    if (r < .06) calls.push(['set', pick(['fillStyle', 'strokeStyle']), colour()]);
    else if (r < .10) calls.push(['set', 'lineWidth', pick([0.5, 1, 1.1, 2, 2.5, 3, 6, 9, 16])]);
    else if (r < .13) calls.push(['set', 'globalAlpha', R(0.1, 1)]);
    else if (r < .16) calls.push(['set', 'globalCompositeOperation', pick(['lighter', 'source-over'])]);
    else if (r < .18) calls.push(['set', 'depth', pick([-0.97, 0.934, 0.2])]);
    else if (r < .22) { calls.push(['save']); depth++; }
    else if (r < .26 && depth > 0) { calls.push(['restore']); depth--; }
    else if (r < .30) calls.push(pick([['translate', R(-50, 50), R(-50, 50)], ['scale', R(0.5, 2), R(0.5, 2)], ['rotate', R(-3, 3)]]));
    else if (r < .40) {
      calls.push(['beginPath']);
      const k = I(1, 3);
      for (let j = 0; j < k; j++) {
        const t = rnd(), x = R(150, 1650), y = R(60, 720);
        // closePath only after 2+ lineTo: a closed 2-point path is a hairpin whose middle tangent is 0/0, and painter.js turns
        // the last-bit noise of V8's sin/cos there into a full half-width (libm differs in that bit: no port can match it)
        if (t < .35) { calls.push(['moveTo', x, y]); const k = I(1, 5); for (let q = k; q > 0; q--) calls.push(['lineTo', x + R(-90, 90), y + R(-70, 70)]); if (k > 1 && rnd() < .5) calls.push(['closePath']); }
        else if (t < .6) calls.push(['arc', x, y, R(1, 60), 0, 6.283185]);
        else if (t < .8) calls.push(['ellipse', x, y, R(2, 70), R(2, 40), pick([0, R(-1, 1)]), R(-1, 1), R(0, 7)]);
        else calls.push(['arc', x, y, R(5, 50), R(0, 3), R(3, 6)]);
      }
      if (rnd() < .3) { const id = 'g' + grads++; const kind = rnd() < .5;
        calls.push(kind ? ['radial', id, 0, 0, 0, R(200, 1600), R(100, 700), R(20, 200)] : ['linear', id, R(200, 1600), R(100, 700), R(200, 1600), R(100, 700)]);
        for (let q = I(1, 3); q > 0; q--) calls.push(['stop', id, R(0, 1), colour()]);
        calls.push(['set', 'fillStyle', {gradient: id}]); }
      calls.push(rnd() < .5 ? ['fill'] : rnd() < .6 ? ['stroke'] : ['stroke', pick([8, 9])]);
      if (calls.at(-1)[0] === 'stroke' || rnd() < .3) calls.push(['set', 'fillStyle', colour()]);
    }
    else if (r < .50) { const k = I(2, 8), closed = k > 2 && rnd() < .3; calls.push(['ribbon', pts(k, closed), colour(), Array.from({length: k + closed}, () => R(0, 12)), Array.from({length: k + closed}, () => R(0, 1)), pick([8, 9, 0])]); }
    else if (r < .62) calls.push(['trail', pts(I(2, 14), false), colour(), R(0.5, 4)]);
    else if (r < .70) { const p = pts(4, false); calls.push(['uplight', p, [I(0, 255), I(0, 255), I(0, 255)], R(0, 2), rnd() < .5 ? null : [R(0, 2), R(0, 2), R(0, 2), R(0, 2)]]); }
    else if (r < .80) { const id = 'g' + grads++; const kind = rnd() < .5;
      calls.push(kind ? ['radial', id, 0, 0, 0, R(200, 1600), R(100, 700), R(20, 200)] : ['linear', id, R(200, 1600), R(100, 700), R(200, 1600), R(100, 700)]);
      for (let q = I(1, 3); q > 0; q--) calls.push(['stop', id, R(0, 1), colour()]);
      calls.push(['set', 'fillStyle', {gradient: id}], ['fillRect', R(100, 1600), R(50, 700), R(-100, 200), R(-80, 150)]); }
    else if (r < .88) calls.push(rnd() < .7 ? ['drawImage', pick(['c-a-l', 'c-b-m']), R(100, 1600), R(50, 700), R(5, 60), R(5, 60)] : ['drawImage', 'c-a-l', R(-300, 300), R(-300, 300)]);
    else calls.push(['fillRect', R(100, 1600), R(50, 700), R(-100, 200), R(-80, 150)]);
  }
  while (depth-- > 0) calls.push(['restore']);
  return {about: `random seed ${seed}`, images, calls};
}

// ---- compare -------------------------------------------------------------------------------------------------------------
function swiftStreams(file) {
  const out = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 's3-parity-')), 'dump.json');
  execFileSync(bin, ['dump', file, out], {stdio: ['ignore', 'inherit', 'inherit']});
  return JSON.parse(fs.readFileSync(out, 'utf8'));
}

let failed = 0;
function check(label, scenarioFile) {
  const scenario = JSON.parse(fs.readFileSync(scenarioFile, 'utf8'));
  const js = jsStreams(scenario), sw = swiftStreams(scenarioFile);
  const bad = m => { failed++; console.log(`FAIL ${label}: ${m}`); };
  let ok = true;
  for (const name of ['soft', 'sharp']) {
    const a = js[name], b = sw[name];
    if (a.vertices.length !== b.vertices.length) { bad(`${name}: ${b.vertices.length / 10} vertices, JS ${a.vertices.length / 10}`); ok = false; }
    let worst = 0, first = null;
    for (let k = 0; k < Math.min(a.vertices.length, b.vertices.length); k++) {
      const x = a.vertices[k], y = b.vertices[k] ?? NaN;
      const d = Number.isNaN(x) && Number.isNaN(y) ? 0 : Math.abs(x - y);
      if (!(d <= TOL) && !first) first = {k, x, y};
      if (d > worst || Number.isNaN(d)) worst = Number.isNaN(d) ? Infinity : d;
    }
    if (first) { bad(`${name}: vertex ${Math.floor(first.k / 10)} ${FIELDS[first.k % 10]} = ${first.y}, JS ${first.x} (max |d| ${worst})`); ok = false; }
    const bj = JSON.stringify(a.batches), bs = JSON.stringify(b.batches.map(x => ({start: x.start, count: x.count, image: x.image ?? null, lighter: x.lighter})));
    if (bj !== bs) {
      const i = a.batches.findIndex((x, i) => JSON.stringify(x) !== JSON.stringify(b.batches[i] && {start: b.batches[i].start, count: b.batches[i].count, image: b.batches[i].image ?? null, lighter: b.batches[i].lighter}));
      bad(`${name}: batches differ at ${i}: ${JSON.stringify(b.batches[i])}, JS ${JSON.stringify(a.batches[i])} (${b.batches.length} vs ${a.batches.length})`); ok = false;
    }
    if (ok) console.log(`PASS ${label} ${name}: ${a.vertices.length / 10} vertices, max |d| ${worst.toExponential(2)}, ${a.batches.length} batches (web: ${a.drawCalls} draw calls)`);
  }
  if (sw.total !== js.total) bad(`vertices total ${sw.total}, JS ${js.total}`);
  return ok;
}

check('scenario', opt('--scenario') || path.join(here, 's3-scenario.json'));
for (const seed of all('--random')) {
  const f = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 's3-random-')), `random-${seed}.json`);
  fs.writeFileSync(f, JSON.stringify(randomScenario(Number(seed))));
  check(`random ${seed}`, f);
}
console.log(failed ? `FAIL ${failed} check(s)` : 'PASS all painter streams match');
process.exit(failed ? 1 : 0);
