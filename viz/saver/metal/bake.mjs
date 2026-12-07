// Bakes the static city for the Metal saver (METAL-PORT.md, section 2.2): runs the real main.js under the recording
// WebGL2 stub and writes city.bin (the GPU buffers byte for byte, plus the building-lift streams) and sim.json (the
// tables the simulation reads). Fails with a clear message when main.js changes a buffer format.
// Usage: node viz/saver/metal/bake.mjs <viz/assets/gl> <output dir>
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import {pathToFileURL} from 'node:url';
import {ensureVmModules, loadCity, signature} from './stub-webgl.mjs';

ensureVmModules();

export const VERSION = 2;       // sim.json; 2: `ads` (the 11 ad quads, district-work.js leaves facade windows under them out: S7)
export const BIN_VERSION = 2;   // city.bin; 2: hologram.js joined the input hashes, so the header grew by 32 bytes
export const INPUTS = ['scene.json', 'growth-plots.json', 'live-data.json', 'main.js', 'growth.js', 'vendor/earcut.js', 'hologram.js'];
/// Every buffer bake takes, by format signature: which occurrence, and how many buffers of that format main.js makes.
export const PICK = {
  terrain: {sig: '0:3@0,1:3@12/24', nth: 1, of: 3},          // mesh(): padMesh, terrain, city
  city: {sig: '0:3@0,1:3@12/24', nth: 2, of: 3},
  roads: {sig: '0:3@0,1:3@12,2:1@24,3:2@28/36', nth: 0, of: 1},
  reflect: {sig: '0:3@0,1:2@12,2:3@20,3:2@32/40', nth: 0, of: 2}, // the second is the empty capture-response water
  fog: {sig: '0:3@0,1:2@12,2:3@20/32', nth: 0, of: 1},
  // the window buffers come first; the second of each is the working-district windows' own (workVao, written only
  // while a district works, district-work.js: slice S7), the third quad is the hologram's corners
  winQuad: {sig: '0:2@0/0', nth: 0, of: 3},
  winInst: {sig: '2:3@0:d1,3:4@12:d1/28', nth: 0, of: 2},
  winState0: {sig: '4:4@0:d1/16', nth: 0, of: 2},
  winTiming: {sig: '5:3@0:d1/12', nth: 0, of: 2},
};
export const STRIDE = {terrain: 24, city: 24, cityLift: 8, roads: 36, reflect: 40, fog: 32, winQuad: 8, winInst: 28,
  winState0: 16, winTiming: 12, winLift: 16, ads: 20, adMeta: 8, holo: 8};
const ADS = {sig: '0:3@0,1:2@12/20', of: 11};

const fail = msg => { throw Error(`bake: ${msg}. main.js changed a buffer format or a count; update bake.mjs, SceneData.swift and Static.metal together.`); };

export async function bake(assets) {
  const {page, api, buildMs} = await loadCity(assets);
  const S = api.scene, buffers = page.gl.buffers.filter(b => b.attribs.length);
  const bySig = sig => buffers.filter(b => signature(b) === sig);
  const out = {};
  for (const [name, {sig, nth, of}] of Object.entries(PICK)) {
    const found = bySig(sig);
    if (found.length !== of) fail(`${name}: ${found.length} buffers with format ${sig}, expected ${of}`);
    out[name] = found[nth].data;
  }
  const adBuffers = bySig(ADS.sig);
  if (adBuffers.length !== ADS.of || adBuffers.some(b => b.data.length !== 6 * 20)) fail(`ads: expected ${ADS.of} quads of format ${ADS.sig}`);
  out.ads = Buffer.concat(adBuffers.map(b => b.data));
  // the window quad, not the hologram's corners (the work quad is the same bytes)
  const quad = [0, 0, 1, 0, 0, 1, 0, 1, 1, 0, 1, 1];
  if (!Buffer.from(out.winQuad.buffer, out.winQuad.byteOffset, out.winQuad.length).equals(Buffer.from(new Float32Array(quad).buffer))) fail(`winQuad: expected the unit quad ${quad}`);

  const growth = await page.import(path.join(assets, 'growth.js'));
  const buildings = new Map(S.buildings.map(b => [b.id, b]));
  const NONE = 0xffff;
  const baseOf = (id, x, y) => { const b = buildings.get(id); return b ? y - growth.liftPoint(b, [x, y], 1)[1] : 0; };

  // cityLift: the command behind each city vertex, by count (quad 6, 12-gon 30, a line 6 per kept segment).
  const city = new Float32Array(out.city.buffer.slice(out.city.byteOffset, out.city.byteOffset + out.city.length));
  const cityVertices = city.length / 6, cityLift = Buffer.alloc(cityVertices * 8);
  let v = 0;
  for (const cmd of S.commands) {
    let n;
    if (cmd[0] === 'p') n = (cmd[1].length - 2) * 3;
    else { const pts = cmd[1].filter((p, i) => !i || Math.hypot(p[0] - cmd[1][i - 1][0], p[1] - cmd[1][i - 1][1]) > 1e-8); n = pts.length < 2 ? 0 : (pts.length - 1) * 6; }
    const id = S.owners[cmd[3]], building = buildings.has(id) ? id : NONE;
    for (let k = 0; k < n; k++, v++) {
      if (v >= cityVertices) fail(`city: the commands give more vertices than the ${cityVertices} recorded`);
      cityLift.writeUInt16LE(building, v * 8); cityLift.writeUInt16LE(0, v * 8 + 2);
      cityLift.writeFloatLE(building === NONE ? 0 : baseOf(id, city[v * 6], city[v * 6 + 1]), v * 8 + 4);
    }
  }
  if (v !== cityVertices) fail(`city: the commands give ${v} vertices, the buffer holds ${cityVertices}`);
  out.cityLift = cityLift;

  // windows in main.js order, and winLift: the base of corners q0, q1, q3 (origin and both axes).
  const windows = [...S.windows.map(w => [...w, false, false]), ...S.optional.map(w => [w[0], w[1], w[2], w[3], true, w[4]])];
  for (const [name, stride] of [['winInst', 28], ['winState0', 16], ['winTiming', 12]])
    if (windows.length * stride !== out[name].length) fail(`windows: ${windows.length} in scene.json, ${out[name].length / stride} ${name} records`);
  const winLift = Buffer.alloc(windows.length * 16);
  windows.forEach(([q, , layer], i) => {
    const id = S.owners[Math.floor(layer)], building = buildings.has(id) ? id : NONE;
    winLift.writeUInt16LE(building, i * 16); winLift.writeUInt16LE(0, i * 16 + 2);
    [0, 1, 3].forEach((c, k) => winLift.writeFloatLE(building === NONE ? 0 : baseOf(id, q[c][0], q[c][1]), i * 16 + 4 + k * 4));
  });
  out.winLift = winLift;

  // ads: main.js picks the texture set by the quad's shape and the slot by its index
  const adMeta = Buffer.alloc(S.ads.length * 8);
  S.ads.forEach(([q], i) => {
    const tall = Math.hypot(q[3][0] - q[0][0], q[3][1] - q[0][1]) > Math.hypot(q[1][0] - q[0][0], q[1][1] - q[0][1]);
    adMeta.writeUInt32LE(tall ? 1 : 0, i * 8); adMeta.writeUInt32LE(i, i * 8 + 4);
  });
  out.adMeta = adMeta;
  out.holo = Buffer.from(new Float32Array(S.sq).buffer);

  const hashes = INPUTS.map(f => crypto.createHash('sha256').update(fs.readFileSync(path.join(assets, f))).digest());
  return {cityBin: writeCityBin(out, hashes), sim: simJSON(api, assets, windows, hashes), buildMs, api, page, sections: out};
}

export function writeCityBin(sections, hashes) {
  const names = Object.keys(STRIDE), header = 16 + 32 * INPUTS.length, table = names.length * 40;
  let offset = (header + table + 15) & ~15;
  const entries = names.map(name => {
    const data = sections[name], stride = STRIDE[name];
    if (!data) fail(`no section ${name}`);
    if (data.length % stride) fail(`section ${name}: ${data.length} bytes is not a multiple of stride ${stride}`);
    const e = {name, offset, data, stride};
    offset = (offset + data.length + 15) & ~15;
    return e;
  });
  const bin = Buffer.alloc(offset);
  bin.write('DLMC', 0, 'latin1'); bin.writeUInt32LE(BIN_VERSION, 4); bin.writeUInt32LE(names.length, 8); bin.writeUInt32LE(0, 12);
  hashes.forEach((h, i) => h.copy(bin, 16 + i * 32));
  entries.forEach((e, i) => {
    const at = header + i * 40;
    bin.write(e.name, at, 16, 'latin1');
    bin.writeBigUInt64LE(BigInt(e.offset), at + 16); bin.writeBigUInt64LE(BigInt(e.data.length), at + 24);
    bin.writeUInt32LE(e.stride, at + 32); bin.writeUInt32LE(e.data.length / e.stride, at + 36);
    Buffer.from(e.data.buffer, e.data.byteOffset, e.data.length).copy(bin, e.offset);
  });
  return bin;
}

/// sim.json: the frozen shape of SimData in SceneData.swift.
function simJSON(api, assets, windows, hashes) {
  const S = api.scene, read = f => JSON.parse(fs.readFileSync(path.join(assets, f), 'utf8'));
  const live = read('live-data.json'), plots = read('growth-plots.json').plots;
  const owners = new Array(S.maxLayer + 1).fill(-1);
  for (const [layer, id] of Object.entries(S.owners)) owners[+layer] = id;
  // main.js roofFaces: inset roof quads (edges at slope 1/2), reduced to [cx, cy, layer] as roofDepth measures them
  const roofFaces = S.commands.filter(c => c[0] === 'p' && c[1].length === 4 && c[1].every((a, i) => { const b = c[1][(i + 1) % 4]; return Math.abs(Math.abs((b[1] - a[1]) / (b[0] - a[0])) - .5) < .01; }))
    .map(r => [(r[1][0][0] + r[1][2][0]) / 2, (r[1][0][1] + r[1][2][1]) / 2, r[3]]);
  // growth.js fixed: the building nearest to each scene pad's ground point
  const nearest = (x, y) => S.buildings.reduce((a, b) => Math.hypot(b.ground[0] - x, b.ground[1] - y) < Math.hypot(a.ground[0] - x, a.ground[1] - y) ? b : a).id;
  const fixed = [...new Set(S.pads.map(p => nearest(p[5][0] * .75, p[5][1] * .75 - 40)))].sort((a, b) => a - b);
  const hero = S.pads.filter(p => p[3] === 'hero').sort((a, b) => b[4] - a[4])[0];
  const roadLengths = new Array(308).fill(0);
  for (const r of api.roadPaths) roadLengths[r.gpuId] = Math.fround(r.p.reduce((sum, p, i) => sum + (i ? Math.hypot(p[0] - r.p[i - 1][0], p[1] - r.p[i - 1][1]) : 0), 0));
  const sim = {
    version: VERSION, sources: Object.fromEntries(INPUTS.map((f, i) => [f, hashes[i].toString('hex')])),
    w: S.w, h: S.h, maxLayer: S.maxLayer, projection: S.projection, sq: S.sq, hero: S.hero,
    owner: hero.slice(0, 2).map((v, i) => v * .75 - (i ? 40 : 0)), owners, signLayers: S.signLayers,
    buildings: S.buildings, fixedBuildings: fixed,
    pads: S.pads.map(([x, y, d, kind, h, g, kid]) => ({x, y, d, kind, h, g, kid})),
    prototypeRoofs: S.prototypeRoofs, prototypePads: S.prototypePads, roofFaces, landingPads: api.stats.landingPads,
    roadPaths: api.roadPaths.map(r => ({gpuId: r.gpuId, c: r.c, p: r.p})), streetPaths: api.streetPaths.map(r => ({gpuId: r.gpuId, p: r.p})),
    roadLengths, shore: api.shore,
    windows: windows.map(([quad, rgb, layer, district, optional, key]) => ({quad, rgb, layer, district, optional, key: !!key})),
    districtNames: live.names, districtTints: live.tints, liveWins: live.wins, liveKwins: live.kwins,
    plots: plots.map(p => ({id: p.id, building: p.building ?? null, ground: p.ground, footprint: p.footprint})),
    ads: S.ads.map(([q]) => q),
  };
  return JSON.stringify(sim);
}

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) {
  const [assets, outDir] = process.argv.slice(2);
  if (!assets || !outDir) { console.error('usage: node bake.mjs <viz/assets/gl> <output dir>'); process.exit(2); }
  try {
    const r = await bake(path.resolve(assets));
    fs.mkdirSync(outDir, {recursive: true});
    fs.writeFileSync(path.join(outDir, 'city.bin'), r.cityBin);
    fs.writeFileSync(path.join(outDir, 'sim.json'), r.sim);
    console.log(`baked: city.bin ${r.cityBin.length} B, sim.json ${r.sim.length} B, main.js built in ${Math.round(r.buildMs)} ms`);
  } catch (e) {
    console.error(String(e.message || e));
    process.exit(1);
  }
}
