// S6 reference frames (METAL-PORT.md, sections 4.2 and 5.2): four hubs (fresh, 175k with a question, 350k, closed) as
// hub-height-headless.cjs sets them up, in headless Chrome (ANGLE on Metal), 1728x1117 at DPR 2, one view on each, T = 1000 and
// 5300 ms. The page raises them with main.js hubHeights (first sight, no rise); the question, the beacon, the ring and the sign
// are painter and HUD content and are not in a reference frame of the buildings. Writes spec.json (the hubs, the views) beside
// the PNGs: s6-frame reads it, so both sides draw the same hubs from the same file.
// Each view is framed on the hub's raised bounding box and must survive the camera clamp; spec.json carries that box and the crop (device px)
// that s6-crop.py compares. Files are served from the viz directory through Playwright's router: no HTTP server, no port.
// Usage: NODE_PATH=<playwright node_modules> node viz/saver/tests/s6-capture-ref.cjs <out dir>
const {chromium} = require('playwright');
const fs = require('node:fs'), path = require('node:path');
const viz = path.resolve(__dirname, '../..'), out = path.resolve(process.argv[2] || 'build/s6-ref');
const TYPES = {'.js': 'text/javascript', '.json': 'application/json', '.png': 'image/png', '.html': 'text/html'};
const W = 1728, H = 1117, DPR = 2, TIMES = [1000, 5300], Z = 5;
fs.mkdirSync(out, {recursive: true});

// the hubs: plain-box pad buildings of the scene (the places hubs stand on), 20..60 tall so the cap of the owner tower holds none
const S = JSON.parse(fs.readFileSync(path.join(viz, 'assets/gl/scene.json'))), live = JSON.parse(fs.readFileSync(path.join(viz, 'assets/gl/live-data.json')));
const wall = b => Math.max(0, ...b.surfaces.filter(f => f.kind === 'wall').map(f => f.points[1][1] - f.points[2][1]));
const at = (x, y) => S.buildings.reduce((a, b) => Math.hypot(b.ground[0] - x, b.ground[1] - y) < Math.hypot(a.ground[0] - x, a.ground[1] - y) ? b : a, S.buildings[0]);
const plain = b => b.surfaces.filter(f => f.kind === 'roof').length === 1 && Math.max(...b.surfaces.filter(f => f.kind === 'wall').map(f => f.points[1][1] - f.points[2][1])) - Math.min(...b.surfaces.filter(f => f.kind === 'wall').map(f => f.points[1][1] - f.points[2][1])) <= .05;
const houses = [...new Map(live.pads.map(p => { const b = at(...p.g); return [b.id, b]; })).values()].filter(b => plain(b) && wall(b) >= 20 && wall(b) <= 60);

// Each hub gets a view centred on its raised bounding box. Three things must hold, and a candidate that fails one is not used:
//  1. the view is one the camera clamp leaves alone (the page's clampCamera and the port's would move it otherwise);
//  2. the box plus a margin lies inside the view (the roof and the ground line are in the frame);
//  3. the hub is VISIBLE (and the most visible of PROBES candidates): rendered raised and rendered plain, the crop differs (PSNR < VISIBLE dB). A taller neighbour in front hides
//     a hub completely; its frame would then check nothing, and so would a lift-0 control on it.
// The closed hub stands plain (factor 1); it is framed and probed as if it were raised to 2.4x, so a closed hub wrongly raised is visible.
const SW = S.w, SH = S.h, sc = Math.max(W / SW, H / SH) * Z, vw = W / sc, vh = H / sc, MARGIN = 8, VISIBLE = 35, PROBES = 8;   // scene units; sc: css px per unit
const kinds = [['fresh', 0, true, 0, 1.5, 1.5], ['175k-question', 175000, true, 1, 2, 2], ['350k', 350000, true, 0, 2.4, 2.4], ['closed', 350000, false, 0, 1, 2.4]];   // name, ctx, open, questions, factor, framed as
// the raised box of a plain building at factor k: every point as it stands, the roof and the equipment up by the wall height x (k - 1)
const box = (b, k) => { const pts = b.surfaces.flatMap(f => f.points); return {x0: Math.min(...pts.map(p => p[0])), x1: Math.max(...pts.map(p => p[0])), y0: Math.min(...pts.map(p => p[1])) - wall(b) * (k - 1), y1: Math.max(...pts.map(p => p[1]))}; };
const viewOf = (b, k) => {
  const r = box(b, k), x = (r.x0 + r.x1) / 2 - vw / 2, y = (r.y0 + r.y1) / 2 - vh / 2;
  const px = (X, Y) => [(X - x) * sc * DPR, (Y - y) * sc * DPR], m = MARGIN * sc * DPR, [x0, y0] = px(r.x0, r.y0), [x1, y1] = px(r.x1, r.y1);
  return {box: r, x, y, crop: [Math.floor(x0 - m), Math.floor(y0 - m), Math.ceil(x1 + m), Math.ceil(y1 + m)],
    fits: x >= 0 && y >= 0 && x <= SW - vw && y <= SH - vh && r.x1 - r.x0 + 2 * MARGIN <= vw && r.y1 - r.y0 + 2 * MARGIN <= vh};
};

async function serve(page) {
  await page.route('http://s6.local/**', route => {
    const p = new URL(route.request().url()).pathname;
    const file = p === '/s6-ref.html' ? path.join(__dirname, 's6-ref.html') : path.join(viz, p);
    if (!file.startsWith(viz) || !fs.existsSync(file)) return route.fulfill({status: 404, body: 'not found'});
    return route.fulfill({contentType: TYPES[path.extname(file)] || 'application/octet-stream', body: fs.readFileSync(file)});
  });
  await page.goto('http://s6.local/s6-ref.html');
  await page.waitForFunction(() => window.ready === true, null, {timeout: 60000});
}

(async () => {
  const browser = await chromium.launch({headless: true, executablePath: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', args: ['--use-angle=metal']});
  const report = {errors: [], shots: [], factors: null, probes: []};
  try {
    const watch = page => { page.on('pageerror', e => report.errors.push(String(e))); page.on('console', m => { if (m.type() === 'error') report.errors.push(m.text()); }); };

    // ---- choosing the hubs: a probe page with reduced motion (a raised hub drops back at once, so one page probes every candidate)
    const probe = await browser.newPage({viewport: {width: W, height: H}, deviceScaleFactor: DPR, reducedMotion: 'reduce'});
    watch(probe); await serve(probe);
    await probe.evaluate(() => { window.psnr = async (a, b, [x0, y0, x1, y1]) => {
      const load = u => new Promise(r => { const i = new Image(); i.onload = () => r(i); i.src = u; });
      const px = async u => { const i = await load(u), c = document.createElement('canvas'); c.width = x1 - x0; c.height = y1 - y0;
        c.getContext('2d').drawImage(i, x0, y0, x1 - x0, y1 - y0, 0, 0, x1 - x0, y1 - y0); return c.getContext('2d').getImageData(0, 0, c.width, c.height).data; };
      const A = await px(a), B = await px(b); let se = 0, n = 0;
      for (let i = 0; i < A.length; i += 4) for (let c = 0; c < 3; c++) { const d = A[i + c] - B[i + c]; se += d * d; n++; }
      return se === 0 ? 99 : 10 * Math.log10(255 * 255 / (se / n)); }; });
    const used = new Set(); let clock = 1000;
    const hubs = [];
    for (const [i, [name, ctx, open, questions, k, framed]] of kinds.entries()) {
      const fit = houses.filter(b => !used.has(b.id) && viewOf(b, framed).fits);
      if (fit.length < 4) throw Error(`${name}: only ${fit.length} candidate buildings fit an unclamped view at factor ${framed}`);
      const start = Math.floor(fit.length * (i + 0.5) / kinds.length);
      let chosen = null, best = Infinity;   // the most visible of up to PROBES candidates: a hub half hidden behind a neighbour is a weak check
      for (let j = 0; j < Math.min(fit.length, PROBES); j++) {
        const b = fit[(start + j) % fit.length], v = viewOf(b, framed);
        const plainShot = await probe.evaluate(([view, T]) => window.shot(view, T).png, [[Z, v.x, v.y], 1000]);
        clock += 30000; await probe.evaluate(([list, now]) => window.hubs(list, now), [[{building: b.id, ctx: open ? ctx : 350000, open: true}], clock]);
        const raisedShot = await probe.evaluate(([view, T]) => window.shot(view, T).png, [[Z, v.x, v.y], 1000]);
        clock += 30000; await probe.evaluate(([list, now]) => window.hubs(list, now), [[], clock]);   // back to a plain house
        const dB = await probe.evaluate(([a, c, crop]) => window.psnr(a, c, crop), [plainShot, raisedShot, v.crop]);
        report.probes.push({view: name, building: b.id, psnr: dB});
        console.log(`probe ${name}: building ${b.id} raised vs plain, crop PSNR ${dB.toFixed(1)} dB ${dB < VISIBLE ? 'visible' : 'hidden'}`);
        if (dB < VISIBLE && dB < best) { chosen = b; best = dB; }
      }
      if (!chosen) throw Error(`${name}: no candidate hub is visible in its view`);
      used.add(chosen.id); hubs.push({name, building: chosen.id, ctx, open, questions, k, framed});
    }
    await probe.close();

    const views = hubs.map(h => { const v = viewOf(S.buildings[h.building], h.framed); return {name: h.name, z: Z, x: v.x, y: v.y, box: v.box, crop: v.crop}; });
    for (const v of views) if (v.crop[0] < 0 || v.crop[1] < 0 || v.crop[2] > W * DPR || v.crop[3] > H * DPR) throw Error(`${v.name}: the crop ${v.crop} leaves the frame`);
    const spec = {size: [W, H], dpr: DPR, times: TIMES, hubs: hubs.map(({k, framed, ...h}) => ({...h, factor: k, framedAs: framed})),
      list: hubs.map(h => ({building: h.building, ctx: h.ctx, open: h.open})), views};
    fs.writeFileSync(path.join(out, 'spec.json'), JSON.stringify(spec, null, 1));

    // ---- the reference frames
    const page = await browser.newPage({viewport: {width: W, height: H}, deviceScaleFactor: DPR, reducedMotion: 'no-preference'});
    watch(page); await serve(page);
    report.factors = await page.evaluate(([list, now]) => window.hubs(list, now), [spec.list, 1000]);
    console.log('page hub factors', JSON.stringify(report.factors));
    for (const h of hubs) {   // the page's own factor of each hub is the factor the frames were framed for
      const got = new Map(report.factors).get(h.building) ?? 1;
      if (Math.abs(got - h.k) > 1e-9) throw Error(`${h.name}: the page raised building ${h.building} to ${got}, expected ${h.k}`);
    }
    for (const v of views) for (const T of TIMES) {
      const r = await page.evaluate(([view, T]) => window.shot(view, T), [[v.z, v.x, v.y], T]);
      const file = path.join(out, `${v.name}-${T}.png`);
      fs.writeFileSync(file, Buffer.from(r.png.split(',')[1], 'base64'));
      report.shots.push({file, view: v.name, T, cam: r.cam, size: r.size}); report.renderer = r.renderer;
      if (Math.abs(r.cam.x - v.x) > 1e-6 || Math.abs(r.cam.y - v.y) > 1e-6 || Math.abs(r.cam.z - v.z) > 1e-9)   // the clamp left the view alone
        throw Error(`${v.name}: the page clamped the view (${v.x}, ${v.y}, ${v.z}) to (${r.cam.x}, ${r.cam.y}, ${r.cam.z})`);
      console.log('wrote', file, JSON.stringify(r.cam), r.size.join('x'));
    }
  } finally { await browser.close(); }
  fs.writeFileSync(path.join(out, 'ref.json'), JSON.stringify(report, null, 1));
  console.log('renderer', report.renderer, 'errors', report.errors.length);
  if (report.errors.length) { console.log(report.errors.join('\n')); process.exit(1); }
})().catch(e => { console.error(e); process.exit(1); });
