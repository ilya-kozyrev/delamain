// S3 reference frames (METAL-PORT.md, section 5.2): the painter test card over the static city in headless Chrome (ANGLE on Metal), 1728x1117 at
// DPR 2 = 3456x2234, views home and plaza 3x (680,310) at T = 1000 ms; files painter-<view>-<T>.png, and the same
// frames without the painter in static/ (the base of the painter contribution, s3-contribution.py).
// Files are served from the viz directory through Playwright's router: no HTTP server, no port.
// Usage: NODE_PATH=<playwright node_modules> node viz/saver/tests/s3-capture-ref.cjs <out dir>
//   (Playwright: the installed path of viz/tests/gl/README.md, e.g. ~/.cache/codex-runtimes/codex-primary-runtime/dependencies/node/node_modules)
const {chromium} = require('playwright');
const fs = require('node:fs'), path = require('node:path');
const viz = path.resolve(__dirname, '../..'), out = path.resolve(process.argv[2] || 'build/s3-ref');
const VIEWS = {home: null, plaza: [3, 680, 310]}, TIMES = [1000];
const TYPES = {'.js': 'text/javascript', '.mjs': 'text/javascript', '.json': 'application/json', '.png': 'image/png', '.html': 'text/html'};
fs.mkdirSync(out, {recursive: true});

(async () => {
  const browser = await chromium.launch({headless: true, executablePath: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    args: ['--use-angle=metal']});
  const report = {errors: [], shots: []};
  try {
    const page = await browser.newPage({viewport: {width: 1728, height: 1117}, deviceScaleFactor: 2, reducedMotion: 'no-preference'});
    page.on('pageerror', e => report.errors.push(String(e)));
    page.on('console', m => { if (m.type() === 'error') report.errors.push(m.text()); });
    await page.route('http://s3.local/**', route => {
      const p = new URL(route.request().url()).pathname;
      const file = p === '/s3-ref.html' ? path.join(__dirname, 's3-ref.html') : path.join(viz, p);
      if (!file.startsWith(viz) || !fs.existsSync(file)) return route.fulfill({status: 404, body: 'not found'});
      return route.fulfill({contentType: TYPES[path.extname(file)] || 'application/octet-stream', body: fs.readFileSync(file)});
    });
    await page.goto('http://s3.local/s3-ref.html');
    await page.waitForFunction(() => window.ready === true, null, {timeout: 60000});
    fs.mkdirSync(path.join(out, 'static'), {recursive: true});
    for (const bare of [false, true]) for (const [name, view] of Object.entries(VIEWS)) for (const T of TIMES) {
      const r = await page.evaluate(([view, T, bare]) => window.shot(view, T, bare), [view, T, bare]);
      const file = path.join(out, bare ? 'static' : '', `painter-${name}-${T}.png`);
      fs.writeFileSync(file, Buffer.from(r.png.split(',')[1], 'base64'));
      report.shots.push({file, view: name, T, cam: r.cam, size: r.size, vertices: r.vertices});
      report.renderer = r.renderer;
      console.log('wrote', file, JSON.stringify(r.cam), r.size.join('x'));
    }
  } finally {
    await browser.close();
  }
  fs.writeFileSync(path.join(out, 'ref.json'), JSON.stringify(report, null, 1));
  console.log('renderer', report.renderer, 'errors', report.errors.length);
  if (report.errors.length) { console.log(report.errors.join('\n')); process.exit(1); }
})().catch(e => { console.error(e); process.exit(1); });
