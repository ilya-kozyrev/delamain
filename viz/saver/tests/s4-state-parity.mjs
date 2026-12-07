// S4 parity (METAL-PORT.md, sections 4.2 and 5.1): the page's own code in a Node vm against the Swift port, on the
// recorded fixture and its scenario. The JS side is the page's source text: viz.html declarations are cut out by name,
// live.js, aquarium.js, render.js, model.js and alerts.js load whole, mapcity.js makeBox and main.js window state and
// buildingAt are cut out too; only the browser, WebGL and the aquarium runtime (S5) are stubs.
// The scenario runs once per phase (scenario.json `phases`: the same events with wallStart shifted, so a cold city is
// covered too), each phase in a fresh vm and a fresh Swift process.
// Usage: node viz/saver/tests/s4-state-parity.mjs [--perturb state|heat|windows|camera|alerts|project] [--bin <s4-dump>] [--keep]
// Exit 0 when every check passes. A perturbation is applied on the Swift side only and must make its check fail;
// s4-offscreen.sh also builds mutated copies of the port (--bin) that must fail. Coverage checks fail when the scenario
// stops exercising clampCamera, alerts restored from /history or the tower-window rate below 1.
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const viz = path.resolve(here, '../..');
const args = process.argv.slice(2);
const opt = k => { const i = args.indexOf(k); return i >= 0 ? args[i + 1] : null; };
const perturb = opt('--perturb') || '';
const read = p => fs.readFileSync(path.join(viz, p), 'utf8');
const json = p => JSON.parse(read(p));

// ---- cutting declarations out of the page's source ---------------------------------------------------------------------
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

const html = read('viz.html');
const page = html.slice(html.indexOf('<script>') + 8, html.lastIndexOf('</script>'));
const VIZ = ['qs', 'MAP', 'LIVE', 'UI', 'SOURCES', 'ASSET', 'STRINGS', 'ruPlural', 'LANG', 'T', 'C', 'cv', 'W', 'hash', 'mulberry', 'CX', 'DISTRICTS', 'DIST',
  'TINT', 'REPO_HOME', 'SPARE', 'G', 'machines', 'towers', 'cabs', 'beams', 'owner', 'repoDistrict', 'lastLive', 'keyOf', 'engineColor',
  'districtFor', 'ensureStage', 'placeHubs', 'ensureCab', 'land', 'sweepLanded', 'applyState', 'cam', 'K', 'FOLLOW_KEY', 'followOn',
  'followPref', 'manual', 'ZMIN', 'clamp', 'isoRaw', 'P', 'unit', 'focus', 'pinned', 'demoCabs', 'onMap', 'clampCam', 'moveCamera', 'resolve', 'worldOf',
  'hover', 'layerCity', 'fly', 'cityProject', 'loadCity', 'counts', 'hud'];
const mapcity = read('assets/map/mapcity.js');
const MAPCITY = ['toSource', 'world', 'project', 'fade', 'path', 'makeBox'].map(n => grab(mapcity, n, true)).join('\n');
const main = read('assets/gl/main.js');
const windowsCode = main.slice(main.indexOf('const windows=[...S.windows'), main.indexOf('const winVao='));
const runtime = read('assets/gl/runtime.js');
const runtimeLine = n => { const m = new RegExp(`^const ${n}=.*$`, 'm').exec(runtime); if (!m) throw Error(`runtime.js ${n}`); return m[0]; };

// ---- the browser, as far as these modules touch it -----------------------------------------------------------------------
const element = () => ({ style: {}, classList: { toggle() {}, add() {}, remove() {}, contains: () => false }, setAttribute() {}, appendChild() {},
  append() {}, before() {}, addEventListener() {}, removeChild() {}, children: [], getContext: () => ({}), getClientRects: () => [], textContent: '', innerHTML: '' });
const gl = path.join(viz, 'assets/gl');
const liveData = json('assets/gl/live-data.json'), scene = json('assets/gl/scene.json');
const fixture = n => json(`saver/tests/fixtures/${n}`);
const scenario = fixture('scenario.json');
const cityData = fixture('city.json');
cityData.projects.push(...scenario.cityPatch.projects);
const SRC = 'http://fixture';
function makeContext(responses) {
const sandbox = {
  console, URLSearchParams, structuredClone,
  document: { getElementById: element, createElement: element, querySelector: element, documentElement: { lang: '', style: { setProperty() {} } }, head: element() },
  location: { search: '?map=1&live=1&lang=ru&follow=1', origin: SRC },
  navigator: { languages: ['ru'], language: 'ru' }, localStorage: { getItem: () => null, setItem() {} },
  matchMedia: () => ({ matches: false, addEventListener() {} }), addEventListener() {}, dispatchEvent() {}, CustomEvent: class {},
  Image: class { decode() { return Promise.resolve(); } }, Path2D: class { moveTo() {} lineTo() {} closePath() {} },
  setInterval() {}, setTimeout() {}, requestAnimationFrame() {}, performance: { now: () => 0 },
  fetch: async url => {
    const body = url.endsWith('/assets/gl/live-data.json') ? structuredClone(liveData) : responses[url];
    if (body === undefined) throw Error('fetch ' + url);
    return { ok: true, status: 200, json: async () => structuredClone(body) };
  },
};
sandbox.globalThis = sandbox;
const context = vm.createContext(sandbox);
vm.runInContext(code, context, { filename: 's4-page.js' });
return context;
}
const glue = `
const __clock={perf:0,wall:0};performance.now=()=>__clock.perf;Date.now=()=>__clock.wall;
let __dispatches=[];const __cov={clampXY:0,clampZ:0,sync:0,rateBelow1:0,rateMin:1,rateMax:0};
class __City{constructor(data,pack){this.data=data;this.pack=pack;this.scale=pack.scale;this.ca=Math.cos(data.g*Math.PI/180);this.sa=Math.sin(data.g*Math.PI/180);}
${MAPCITY}
placeHubs(){return this.live.placeHubs();} fly(){} applyState(){} }
function gpuAquarium(live,C,images){const N=C.names.length;
${runtimeLine('byD')}
${runtimeLine('owner')}
${runtimeLine('mainPad')}
const heat=new Array(N).fill(0);
return {mainPad,owner,heat,fl:[],dispatch(d,now,role,key){__dispatches.push([d,role??null,key??null]);},
  update(now,dt){for(let i=0;i<N;i++)heat[i]=live.model.heat(C.names[i].toLowerCase());
    const r=Math.min(1,.3+heat.reduce((a,b)=>a+b,0)/N*1.4);if(r<1)__cov.rateBelow1++;__cov.rateMin=Math.min(__cov.rateMin,r);__cov.rateMax=Math.max(__cov.rateMax,r);
    live.updateWindows(now,dt,heat);},draw(){},clear(){}};}
function __gpu(S){const depth=l=>.75-1.5*l/S.maxLayer;
${windowsCode}
${grab(main, 'buildingAt')}
// S6: what live.js draw() hands to the hub lights and to hubHeights is recorded, nothing else of the hubs runs here (S6 owns its parity)
const __hubs={set:[],heights:[]};
return {painter:{preload(){}},roadPaths:[],scene:S,windowState:new Float32Array(states),baseWindowCount:S.windows.length,buildingAt,
  hubs:{set(l){__hubs.set=l.map(h=>({building:h.building,colour:h.colour,questions:h.questions}));}},hubHeights(l){__hubs.heights=l.map(h=>({building:h.building,ctx:h.ctx,open:h.open}));},select(){},__hubs};}
async function __run(I){
  W=I.viewport[0];H=I.viewport[1];__clock.perf=0;__clock.wall=I.wallStart;
  const src=SOURCES[0],gpu=__gpu(I.scene);
  const base=Array.from(gpu.windowState);
  machines.set(src,{name:src,stages:new Map(),online:false,idx:0});
  const city=new __City(I.mapData,I.pack);layerCity=city;
  const live=city.live=new GPUCityLive(city,I.config);
  const rand0=live.rand;let rc=0;live.rand=()=>{rc++;return rand0();};
  const clamp0=live.clampCamera.bind(live);
  live.clampCamera=sync=>{const b=[cam.x,cam.y,cam.z];clamp0(sync);if(cam.x!==b[0]||cam.y!==b[1])__cov.clampXY++;if(cam.z!==b[2])__cov.clampZ++;if(sync)__cov.sync++;};
  await live.prepare(async()=>gpu);
  await loadCity(src);applyState(src,I.state0);await live.initialize();
  const probes=[['codex-backlog-20261023',''],['codex-backlog-20261023','alpha-scan'],['codex-backlog-20261023','beta-fix'],['codex-backlog-20261023','gamma'],['fixture-1','alpha-scan'],['nowhere','']];
  const snap=f=>{const m=machines.get(src);return{frame:f,rand:rc,
    stages:[...m.stages.values()].map(st=>({name:st.name,open:st.open??null,repo:st.repo,gone:!!st.gone,workers:[...st.workers.keys()]})),
    hubs:[...towers.values()].map(t=>({key:t.key,stage:t.stage,open:t.open??null,title:t.title??'',ctx:t.ctx??0,questions:t.questions??0,
      project:t.lot?t.project:null,district:t.lot?t.district:null,building:t.lot?gpu.buildingAt(...t.lot.pad.g).id:null,
      lot:t.lot?{x:t.lot.x,y:t.lot.y,lift:t.lot.lift,pad:{p:t.lot.pad.p,g:t.lot.pad.g,d:t.lot.pad.d,k:t.lot.pad.k,h:t.lot.pad.h}}:null})),
    hubDraw:(()=>{live.draw();return {set:gpu.__hubs.set,heights:gpu.__hubs.heights};})(),
    cabs:[...cabs.values()].map(c=>({key:c.key,role:c.role,engine:c.engine,model:c.model??null,working:c.working??null,leaving:!!c.leaving,x:c.x,y:c.y})),
    heat:Object.fromEntries(DISTRICTS.map(d=>[d.id,live.model.heat(d.id)])),
    hubHeat:Object.fromEntries([...live.hubHeat].map(([k,v])=>[k,[v.h,v.at]])),
    alerts:[...live.alerts.entries.values()].map(e=>({src:e.src,stage:e.stage,d:e.d,t0:e.t0,items:e.items.map(q=>({role:q.role,kind:q.kind,text:q.text,at:q.at}))})),
    counts:counts(),projects:probes.map(([s,t])=>cityProject(src,s,t)?.id??null),dispatches:__dispatches.splice(0),
    celebrations:(m.celebrations||[]).map(c=>c.id),atLoad:[...(m.celebratedAtLoad||[])].sort(),
    view:live.cameraView(),K,base:[BASE.x,BASE.y],pulses:live.pulses.length,windows:Array.from(gpu.windowState)};};
  const out={frames:[snap(-1)],cams:[],base,cov:__cov};
  const dt=1/60;
  for(let f=0;f<I.frames;f++){
    __clock.perf=f*1000/60;__clock.wall=I.wallStart+__clock.perf;
    for(const e of I.events)if(e.frame===f){
      if(e.line)live.event(src,e.line,false);
      else if(e.state)applyState(src,e.state);
      else if(e.cascade)live.cascade(e.cascade[0],__clock.perf,e.cascade[1],e.cascade[2],e.cascade[3],e.cascade[4]);
      else if(e.camera){if(e.camera.z!=null)cam.z=e.camera.z;cam.x+=e.camera.dx||0;cam.y+=e.camera.dy||0;clampCam();}}
    moveCamera(__clock.perf,dt);live.step(__clock.perf,dt);for(const m of machines.values())sweepLanded(m);
    out.cams.push([cam.x,cam.y,cam.z,cam.tx,cam.ty,cam.tz,cam.until]);
    if(f%I.checkEvery===0||f===I.frames-1)out.frames.push(snap(f));}
  return out;}
`;
const code = [VIZ.map(n => grab(page, n)).join('\n'), read('assets/live/model.js'), read('assets/live/alerts.js'), read('assets/live/render.js'),
  read('assets/live/aquarium.js'), read('assets/gl/live.js'), glue].join('\n;\n');

// ---- the scenario: resolved once per phase, fed to both sides -----------------------------------------------------------
const clone = o => structuredClone(o);
function patch(s, p) {
  s = clone(s);
  for (const q of p.stages || []) {
    const st = s.stages.find(x => x.name === q.name);
    if (q.set) Object.assign(st, clone(q.set));
    if (q.dropWorkers) st.workers = st.workers.filter(w => !q.dropWorkers.includes(w.role));
    if (q.setWorker) Object.assign(st.workers.find(w => w.role === q.setWorker.role), q.setWorker);
  }
  if (p.addStages) s.stages.push(...clone(p.addStages));
  if (p.removeStages) s.stages = s.stages.filter(x => !p.removeStages.includes(x.name));
  if (p.celebrations) s.celebrations = clone(p.celebrations);
  return s;
}
function resolve(wallStart) {
  let state = fixture('state.json');
  const events = scenario.events.map(e => {
    if (e.line) return { frame: e.frame, line: { ...e.line, at: new Date(wallStart + e.frame * 1000 / 60).toISOString() } };
    if (e.state) { state = patch(state, scenario.patches[e.state]); return { frame: e.frame, state }; }
    return e;
  });
  const history = fixture('history.json');
  for (const h of scenario.historyPatch?.lines || [])
    history.lines.push({ ...h.line, at: h.at ?? new Date(wallStart - h.agoSeconds * 1000).toISOString() });
  return { src: SRC, viewport: scenario.viewport, wallStart, frames: scenario.frames, checkEvery: scenario.checkEvery,
    config: json('assets/live/config.json'), state0: fixture('state.json'), city: cityData, history, events,
    mapData: json('assets/map/city.json'), pack: json('assets/map/pack.json'), scene };
}

const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 's4-parity-'));
let bin = opt('--bin');
if (!bin) {
  bin = path.join(tmp, 's4-dump');
  const files = [...fs.readdirSync(path.join(viz, 'saver')).filter(f => f.endsWith('.swift')).map(f => `saver/${f}`),
    ...fs.readdirSync(path.join(viz, 'saver/metal')).filter(f => f.endsWith('.swift')).map(f => `saver/metal/${f}`), 'saver/tests/s4-dump.swift'];
  execFileSync('swiftc', ['-O', '-swift-version', '5', '-parse-as-library', '-target', `${os.arch() === 'arm64' ? 'arm64' : 'x86_64'}-apple-macos13`,
    '-module-name', 'DelamainLive', ...['ScreenSaver', 'QuartzCore', 'AppKit', 'CoreImage', 'IOKit', 'Metal'].flatMap(f => ['-framework', f]),
    ...files, '-o', bin], { cwd: viz, stdio: 'inherit' });
}

// ---- comparing -------------------------------------------------------------------------------------------------------------
let failures = 0;
const results = [];
function check(name, firstDiff) {
  results.push(name);
  if (firstDiff) { failures++; console.log(`FAIL ${name}: ${firstDiff}`); } else console.log(`PASS ${name}`);
}
/** The first difference between a and b: exact for strings, booleans, null and integers that are keys; numbers within tol. */
function diff(a, b, tol, at = '') {
  if (typeof a === 'number' && typeof b === 'number') {
    if (Number.isNaN(a) && Number.isNaN(b)) return null;
    return Math.abs(a - b) <= tol ? null : `${at}: JS ${a} vs Swift ${b} (|Δ| ${Math.abs(a - b).toExponential(2)})`;
  }
  if (Array.isArray(a) || Array.isArray(b)) {
    if (!Array.isArray(a) || !Array.isArray(b) || a.length !== b.length) return `${at}: JS ${JSON.stringify(a)?.slice(0, 200)} vs Swift ${JSON.stringify(b)?.slice(0, 200)}`;
    for (let i = 0; i < a.length; i++) { const d = diff(a[i], b[i], tol, `${at}[${i}]`); if (d) return d; }
    return null;
  }
  if (a && b && typeof a === 'object' && typeof b === 'object') {
    const keys = [...new Set([...Object.keys(a), ...Object.keys(b)])].sort();
    for (const k of keys) { const d = diff(a[k], b[k], tol, `${at}.${k}`); if (d) return d; }
    return null;
  }
  return a === b ? null : `${at}: JS ${JSON.stringify(a)} vs Swift ${JSON.stringify(b)}`;
}
const pick = (frames, keys) => frames.map(f => Object.fromEntries(keys.map(k => [k, f[k]])));

const phases = scenario.phases || [{ name: 'hot', wallShiftMinutes: 0 }];
const coverage = {};
for (const phase of phases) {
  const input = resolve(Date.parse(scenario.wallStart) + phase.wallShiftMinutes * 60000);
  const responses = { [`${SRC}/city`]: cityData, [`${SRC}/history?hours=168`]: input.history };
  const t0 = Date.now();
  const js = await makeContext(responses).__run(input);
  console.log(`INFO ${phase.name}: JS side ${scenario.frames} frames in ${Date.now() - t0} ms, ${js.frames.length} checkpoints, ` +
    `${js.frames.at(-1).rand} rand() calls; clamp moved x/y on ${js.cov.clampXY} calls, z on ${js.cov.clampZ}, ${js.cov.sync} sync calls; ` +
    `tower-window rate ${js.cov.rateMin.toFixed(3)}..${js.cov.rateMax.toFixed(3)}, below 1 on ${js.cov.rateBelow1} frames; ` +
    `alerts restored from history: ${js.frames[0].alerts.flatMap(e => e.items.map(q => `${e.stage}/${q.role}/${q.kind}`)).join(', ') || 'none'}`);
  coverage[phase.name] = js;

  // ---- the Swift side ------------------------------------------------------------------------------------------------------
  const swiftInput = { ...input, baseState: js.base, gl };
  delete swiftInput.mapData; delete swiftInput.scene; delete swiftInput.pack; delete swiftInput.config;
  fs.writeFileSync(path.join(tmp, `input-${phase.name}.json`), JSON.stringify(swiftInput));
  execFileSync(bin, [path.join(tmp, `input-${phase.name}.json`), path.join(tmp, `swift-${phase.name}.json`)],
    { stdio: 'inherit', env: { ...process.env, S4_PERTURB: perturb } });
  const sw = JSON.parse(fs.readFileSync(path.join(tmp, `swift-${phase.name}.json`), 'utf8'));

  const firstFrame = (keys, tol) => {
    if (js.frames.length !== sw.frames.length) return `checkpoints: JS ${js.frames.length} vs Swift ${sw.frames.length}`;
    for (let i = 0; i < js.frames.length; i++) {
      const d = diff(pick([js.frames[i]], keys)[0], pick([sw.frames[i]], keys)[0], tol);
      if (d) return `frame ${js.frames[i].frame}${d}`;
    }
    return null;
  };
  const p = phase.name + ': ';
  check(p + 'stages, hubs (building, ctx, questions, place), cabs, counts, celebrations (exact; positions 1e-9)', firstFrame(['stages', 'hubs', 'cabs', 'counts', 'celebrations', 'atLoad'], 1e-9));
  check(p + 'hub list handed to hubs.set and hubHeights by live.js draw(): building, colour, questions, ctx (exact; S6)', firstFrame(['hubDraw'], 0));
  check(p + 'project of a stage, including codex-backlog-20261023 by tag prefix (exact)', firstFrame(['projects'], 0));
  check(p + 'district heat and hub heat (1e-9)', firstFrame(['heat', 'hubHeat'], 1e-9));
  check(p + 'open alerts: restored from /history, QUESTION / BLOCKED / failed EXIT and their answers (exact)', firstFrame(['alerts'], 0));
  check(p + 'lines handed to aq.dispatch: district, role, cab (exact)', firstFrame(['dispatches'], 0));
  check(p + 'live.rand() calls (exact)', firstFrame(['rand'], 0));
  check(p + 'window state after updateWindows/cascade at 1/60 s (|Δ| <= 1e-6)', firstFrame(['windows', 'pulses'], 1e-6));
  check(p + 'camera: fit, cameraView at checkpoints (1e-9)', firstFrame(['view', 'K', 'base'], 1e-9));
  const camDiff = (() => {
    if (js.cams.length !== sw.cams.length) return `frames: JS ${js.cams.length} vs Swift ${sw.cams.length}`;
    for (let i = 0; i < js.cams.length; i++) { const d = diff(js.cams[i], sw.cams[i], 1e-9, '[x,y,z,tx,ty,tz,until]'); if (d) return `frame ${i}${d}`; }
    return null;
  })();
  check(p + 'camera: focus, moveCamera, clampCamera on every frame of the event script (1e-9)', camDiff);
}

// ---- coverage: what the scenario must keep exercising for the checks above to mean something ------------------------------
const restored = Object.values(coverage).map(js => js.frames[0].alerts.flatMap(e => e.items.map(q => q.kind)));
check('coverage: clampCamera moves x/y and clamps z, with a sync call, in every phase',
  Object.entries(coverage).map(([n, js]) => js.cov.clampXY && js.cov.clampZ && js.cov.sync ? null : `${n}: x/y ${js.cov.clampXY}, z ${js.cov.clampZ}, sync ${js.cov.sync}`).find(Boolean) ?? null);
check('coverage: alerts restored from /history (a QUESTION and a failed EXIT) in every phase',
  restored.every(k => k.includes('QUESTION') && k.includes('STOP')) ? null : JSON.stringify(restored));
check('coverage: the tower-window rate is below 1 on some frames of the cold phase',
  coverage.cold && coverage.cold.cov.rateBelow1 > 0 ? null : `cold rate ${coverage.cold?.cov.rateMin}..${coverage.cold?.cov.rateMax}`);

check('coverage: live.js draw() lists hubs with ctx > 0 and with open questions in every phase (S6)',
  Object.entries(coverage).map(([n, js]) => { const l = js.frames.flatMap(f => f.hubDraw.heights.map(h => h.ctx)), q = js.frames.flatMap(f => f.hubDraw.set.map(h => h.questions));
    return l.some(c => c > 0) && q.some(c => c > 0) ? null : `${n}: ctx>0 ${l.some(c => c > 0)}, questions>0 ${q.some(c => c > 0)} in ${l.length} listed hubs`; }).find(Boolean) ?? null);

// sources the port follows: a changed hash means the port is behind, not that the build is broken
for (const file of ['LiveState.swift', 'Camera.swift', 'Windows.swift']) {
  const text = fs.readFileSync(path.join(viz, 'saver/metal', file), 'utf8');
  for (const [, src, sha] of text.matchAll(/PORTED_FROM (\S+) sha256:([0-9a-f]{64})/g)) {
    const now = createHash('sha256').update(fs.readFileSync(path.resolve(viz, '..', src))).digest('hex');
    if (now !== sha) console.log(`WARN ${file}: ${src} changed since the port (sha256 ${now.slice(0, 12)}…, port has ${sha.slice(0, 12)}…)`);
  }
}
if (!args.includes('--keep')) fs.rmSync(tmp, { recursive: true, force: true }); else console.log('kept: ' + tmp);
console.log(failures ? `S4 PARITY: ${failures} FAILED${perturb ? ` (perturb=${perturb})` : ''}` : `S4 PARITY: ALL ${results.length} PASS`);
process.exit(failures ? 1 : 0);
