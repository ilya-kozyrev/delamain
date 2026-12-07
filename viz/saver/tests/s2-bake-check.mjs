// S2 bake check (METAL-PORT.md, sections 1.10, 2.2, 5.1): city.bin and sim.json carry exactly the buffers the browser
// builds, in the frozen format. Reads the file with its own parser (not bake.mjs's writer) and compares every section's
// bytes with a fresh capture of main.js under stub-webgl.mjs.
// Usage: node viz/saver/tests/s2-bake-check.mjs [--assets viz/assets/gl] [--dir <dir with city.bin + sim.json>]
// Without --dir it bakes in memory. Exit 0 when every check passes; a WARN (the GLSL of main.js or hologram.js moved
// past the hash in Static.metal's PORTED_FROM header, section 3.7) reports drift without failing the build.
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {ensureVmModules, loadCity, signature} from '../metal/stub-webgl.mjs';

ensureVmModules();
const here = path.dirname(fileURLToPath(import.meta.url));
const arg = name => { const i = process.argv.indexOf(name); return i > 0 ? process.argv[i + 1] : null; };
const assets = path.resolve(arg('--assets') || path.join(here, '../../assets/gl'));
let fails = 0, passes = 0;
const check = (name, fn) => { try { fn(); passes++; console.log('PASS', name); } catch (e) { fails++; console.log('FAIL', name, '-', String(e.message).split('\n')[0]); } };

// The frozen format (SceneData.swift CityBin): name -> stride. Sizes from METAL-PORT.md section 1.10.
const FORMAT = {terrain: 24, city: 24, cityLift: 8, roads: 36, reflect: 40, fog: 32, winQuad: 8, winInst: 28, winState0: 16,
  winTiming: 12, winLift: 16, ads: 20, adMeta: 8, holo: 8};
const SIZES = {terrain: 10179936, roads: 8304768, city: 2418048, winInst: 177324, winState0: 101328, winTiming: 75996,
  reflect: 10080, fog: 2112, ads: 1320};
const INPUTS = ['scene.json', 'growth-plots.json', 'live-data.json', 'main.js', 'growth.js', 'vendor/earcut.js', 'hologram.js'];

let bin, simText;
const dir = arg('--dir');
if (dir) {
  bin = fs.readFileSync(path.join(dir, 'city.bin')); simText = fs.readFileSync(path.join(dir, 'sim.json'), 'utf8');
} else {
  const {bake} = await import('../metal/bake.mjs');
  const r = await bake(assets); bin = r.cityBin; simText = r.sim;
}

// ---- parse city.bin ----
const sections = {};
check('city.bin header: DLMC, version 2, input hashes', () => {
  assert.equal(bin.toString('latin1', 0, 4), 'DLMC');
  assert.equal(bin.readUInt32LE(4), 2);
  INPUTS.forEach((f, i) => assert.equal(bin.toString('hex', 16 + i * 32, 48 + i * 32),
    crypto.createHash('sha256').update(fs.readFileSync(path.join(assets, f))).digest('hex'), `sha256 of ${f}`));
  const n = bin.readUInt32LE(8);
  for (let i = 0; i < n; i++) {
    const at = 16 + 32 * INPUTS.length + i * 40, name = bin.toString('latin1', at, at + 16).replace(/\0+$/, '');
    const offset = Number(bin.readBigUInt64LE(at + 16)), length = Number(bin.readBigUInt64LE(at + 24));
    const stride = bin.readUInt32LE(at + 32), count = bin.readUInt32LE(at + 36);
    assert.equal(offset % 16, 0, `${name} aligned`); assert.ok(offset + length <= bin.length, `${name} inside the file`);
    assert.equal(stride * count, length, `${name} stride x count`);
    sections[name] = {offset, length, stride, count, data: bin.subarray(offset, offset + length)};
  }
});
check('city.bin sections and strides are the frozen format', () => {
  assert.deepEqual(Object.fromEntries(Object.entries(sections).map(([k, s]) => [k, s.stride])), FORMAT);
});
check('section sizes reproduce METAL-PORT.md 1.10', () => {
  for (const [k, bytes] of Object.entries(SIZES)) assert.equal(sections[k]?.length, bytes, k);
  assert.equal(sections.winInst.count, 6333); assert.equal(sections.cityLift.count, sections.city.count);
  assert.equal(sections.winLift.count, 6333); assert.equal(sections.adMeta.count * 6, sections.ads.count);
  assert.equal(sections.winQuad.count, 6); assert.equal(sections.holo.count, 1);
});
const triangles = () => (sections.terrain.count + sections.city.count + sections.roads.count) / 3;
check('251 868 static triangles, about 21.3 MB of buffers', () => {
  assert.equal(triangles(), 251868);
  const mb = Object.keys(SIZES).reduce((a, k) => a + sections[k].length, 0) / 1e6;
  assert.ok(mb > 21.2 && mb < 21.4, `${mb.toFixed(2)} MB`);
});

// ---- the same bytes as a fresh capture ----
const {page, api} = await loadCity(assets);
const recorded = page.gl.buffers.filter(b => b.attribs.length), sig = s => recorded.filter(b => signature(b) === s);
const hash = b => crypto.createHash('sha256').update(b).digest('hex');
check('every GPU section is byte-identical to the captured browser buffer', () => {
  const capture = {terrain: sig('0:3@0,1:3@12/24')[1], city: sig('0:3@0,1:3@12/24')[2], roads: sig('0:3@0,1:3@12,2:1@24,3:2@28/36')[0],
    reflect: sig('0:3@0,1:2@12,2:3@20,3:2@32/40')[0], fog: sig('0:3@0,1:2@12,2:3@20/32')[0], winQuad: sig('0:2@0/0')[0],
    winInst: sig('2:3@0:d1,3:4@12:d1/28')[0], winState0: sig('4:4@0:d1/16')[0], winTiming: sig('5:3@0:d1/12')[0]};
  for (const [k, b] of Object.entries(capture)) assert.equal(hash(sections[k].data), hash(b.data), k);
  assert.equal(hash(sections.ads.data), hash(Buffer.concat(sig('0:3@0,1:2@12/20').map(b => b.data))), 'ads');
});

// ---- lift streams: growth.liftPoint is linear in the lift, so base x lift reproduces it ----
const growth = await page.import(path.join(assets, 'growth.js'));
const S = api.scene, buildings = new Map(S.buildings.map(b => [b.id, b]));
const f32 = s => new Float32Array(s.data.buffer.slice(s.data.byteOffset, s.data.byteOffset + s.length));
check('cityLift: base x lift equals growth.liftPoint on 2000 vertices', () => {
  const city = f32(sections.city), L = sections.cityLift.data;
  let lifted = 0;
  for (let i = 0; i < 2000; i++) {
    const v = Math.floor(i * sections.city.count / 2000), id = L.readUInt16LE(v * 8);
    if (id === 0xffff) continue;
    const p = [city[v * 6], city[v * 6 + 1]], want = growth.liftPoint(buildings.get(id), p, .27)[1];
    assert.ok(Math.abs(p[1] - L.readFloatLE(v * 8 + 4) * .27 - want) < 1e-3, `vertex ${v}`); lifted++;
  }
  assert.ok(lifted > 1500, `${lifted} vertices with a building`);
});
check('winLift: the three corners follow growth.liftPoint', () => {
  const inst = f32(sections.winInst), L = sections.winLift.data;
  for (let i = 0; i < 6333; i += 7) {
    const id = L.readUInt16LE(i * 16); if (id === 0xffff) continue;
    const o = [inst[i * 7], inst[i * 7 + 1]];
    assert.ok(Math.abs(o[1] - L.readFloatLE(i * 16 + 4) * .5 - growth.liftPoint(buildings.get(id), o, .5)[1]) < 1e-3, `window ${i}`);
  }
});

// ---- sim.json ----
const sim = JSON.parse(simText);
const KEYS = ['version', 'sources', 'w', 'h', 'maxLayer', 'projection', 'sq', 'hero', 'owner', 'owners', 'signLayers', 'buildings',
  'fixedBuildings', 'pads', 'prototypeRoofs', 'prototypePads', 'roofFaces', 'landingPads', 'roadPaths', 'streetPaths', 'roadLengths',
  'shore', 'windows', 'districtNames', 'districtTints', 'liveWins', 'liveKwins', 'plots',
  'ads'];   // sim.json version 2 (S7): the ad quads district-work.js keeps facade windows out of
check('sim.json has the frozen keys', () => assert.deepEqual(Object.keys(sim), KEYS));
check('sim.json counts', () => {
  assert.equal(sim.buildings.length, 3937); assert.equal(sim.windows.length, 6333); assert.equal(sim.streetPaths.length, 308);
  assert.equal(sim.roadPaths.length, 165); assert.equal(sim.landingPads.length, 58); assert.equal(sim.pads.length, 1156);
  assert.equal(sim.owners.length, sim.maxLayer + 1); assert.equal(sim.districtNames.length, 9); assert.equal(sim.plots.length, 3889);
  assert.equal(sim.roadLengths.length, 308);
  for (const [k, v] of Object.entries(S.owners)) if (sim.owners[k] !== v) throw Error(`owners[${k}]`);
  const w = sim.windows[2585]; assert.deepEqual(Object.keys(w), ['quad', 'rgb', 'layer', 'district', 'optional', 'key']); assert.equal(w.optional, true);
});
check('roofFaces give main.js roofDepth', () => {
  const depth = l => .75 - 1.5 * l / sim.maxLayer;
  for (const pad of sim.landingPads.concat(sim.pads.slice(0, 200).map(p => ({roof: [p.x * .75, p.y * .75 - 40]})))) {
    const [x, y] = pad.roof;
    let best = null; for (const r of sim.roofFaces) { const d = Math.hypot(r[0] - x, r[1] - y); if (!best || d < best.d) best = {r, d}; }
    assert.equal(depth(best.r[2] + .25), api.roofDepth(x, y));
  }
});

// ---- shader drift (section 3.7): Static.metal carries the sha256 of the GLSL it was ported from ----
// The GLSL is every template literal of main.js and hologram.js that names a vec type (the shader texts and the shared
// `transform`), hashed as "<file>\n<literal>\n..." in file order. A mismatch warns: the port is behind, the build still works.
const glsl = file => (fs.readFileSync(path.join(assets, file), 'utf8').match(/`[^`]*`/g) || []).filter(t => /\bvec[234]\b/.test(t));
const shaderHash = crypto.createHash('sha256');
let literals = 0;
for (const file of ['main.js', 'hologram.js']) { const t = glsl(file); literals += t.length; shaderHash.update(`${file}\n${t.join('\n')}\n`); }
const shaderNow = shaderHash.digest('hex');
const portedFrom = fs.readFileSync(path.join(here, '../metal/Static.metal'), 'utf8').match(/PORTED_FROM .* sha256:([0-9a-f]{64})/)?.[1];
let warnings = 0;
if (portedFrom === shaderNow) console.log('PASS', `Static.metal is ported from the current GLSL of main.js and hologram.js (${literals} literals)`);
else {
  warnings++;
  console.log('WARN', `Static.metal ${portedFrom ? `is ported from GLSL sha256:${portedFrom}` : 'has no PORTED_FROM header'}; main.js and ` +
    `hologram.js now hash to sha256:${shaderNow} (${literals} literals). Port the shader change to Static.metal, then update the header.`);
}

console.log(`${passes} passed, ${fails} failed${warnings ? `, ${warnings} warning` : ''}; ${triangles?.() ?? '?'} triangles, city.bin ${bin.length} B, sim.json ${simText.length} B`);
process.exit(fails ? 1 : 0);
