// The Chrome side of s8-sort-check.swift: the same arrays, seeds and comparator through Chrome's Array.prototype.sort.
// Usage: NODE_PATH=<playwright node_modules> node viz/saver/tests/s8-sort-check.cjs <out.txt>
const {chromium} = require('playwright');
const fs = require('node:fs');
(async () => {
  const exe = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
  const b = await chromium.launch({executablePath: fs.existsSync(exe) ? exe : undefined, headless: true});
  try {
    const p = await b.newPage();
    const out = await p.evaluate(() => {
      const res = [];
      const M = s => () => { s = (s + 0x6D2B79F5) >>> 0; let t = s; t = Math.imul(t ^ (t >>> 15), t | 1); t ^= t + Math.imul(t ^ (t >>> 7), t | 61); return ((t ^ (t >>> 14)) >>> 0) / 4294967296; };
      for (let n = 2; n <= 80; n++) for (let seed = 1; seed <= 40; seed++) {
        const r = M(seed * 7919 + n); let calls = 0; const a = Array.from({length: n}, (_, i) => i);
        a.sort(() => { calls++; return r() - 0.5; });
        res.push(`${n},${seed},${calls},${a.join(' ')}`);
      }
      return res.join('\n');
    });
    fs.writeFileSync(process.argv[2], out + '\n');
  } finally { await b.close(); }
})();
