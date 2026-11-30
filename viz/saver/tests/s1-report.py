#!/usr/bin/env python3
"""Turns the evidence collected by s1-verify.sh into the DoD table of METAL-PORT.md 4.2 S1: pass, fail or not-run per item."""
import glob
import os
import re
import sys
from urllib.parse import parse_qsl

try:
    from PIL import Image
except ImportError:
    Image = None

run = sys.argv[1]
LINE = re.compile(r'^(\d{4}/\d\d/\d\d \d\d:\d\d:\d\d) GET /state\?(\S+)')
SEGMENTS = [0x3f, 0x06, 0x5b, 0x4f, 0x66, 0x6d, 0x7d, 0x07, 0x7f, 0x6f]
SAMPLES = [(1, .5, .09), (2, .91, .55), (4, .91, 1.45), (8, .5, 1.91), (16, .09, 1.45), (32, .09, .55), (64, .5, 1.)]


def pings(name):
    path = os.path.join(run, name)
    out = []
    if os.path.exists(path):
        for line in open(path, encoding='utf8', errors='replace'):
            m = LINE.match(line)
            if m:
                q = dict(parse_qsl(m.group(2), keep_blank_values=True))
                q['_t'] = m.group(1)
                out.append(q)
    return out


def number(q, key):
    try:
        return float(q.get(key, ''))
    except ValueError:
        return None


def digits(im):
    """The eight-digit counter as the card draws it, or None when the image does not show the card."""
    W, H = im.size
    unit = min(W * 0.66 / 9.75, H * 0.26 / 2)
    ox, oy = W / 2 - 4.875 * unit, H / 2 - unit
    text = ''
    for slot in range(8):
        bits = 0
        for bit, x, y in SAMPLES:
            r, g, _ = im.getpixel((int(ox + (slot * 1.25 + x) * unit), int(oy + y * unit)))
            if r > 200 and g > 170:
                bits |= bit
        if bits not in SEGMENTS:
            return None
        text += str(SEGMENTS.index(bits))
    return text


def square(im):
    """The centre of the card's cyan square, or None."""
    small = im.resize((im.size[0] // 8, im.size[1] // 8), Image.NEAREST)
    xs, ys = [], []
    for y in range(small.size[1]):
        for x in range(small.size[0]):
            r, g, b = small.getpixel((x, y))
            if r < 170 and g > 200 and b > 160:
                xs.append(x)
                ys.append(y)
    return (sum(xs) * 8 // len(xs), sum(ys) * 8 // len(ys)) if len(xs) > 40 else None


def ink(im):
    """How much of the CA overlay's light text is in the top-left corner."""
    W, H = im.size
    box = im.crop((int(W * .016), int(H * .013), int(W * .4), int(H * .125))).resize((400, 80))
    return sum(1 for p in box.getdata() if p[0] > 190 and p[1] > 195 and p[2] > 200)


env = {}
path = os.path.join(run, 'phases.env')
if os.path.exists(path):
    env = dict(l.strip().split('=', 1) for l in open(path) if '=' in l)

rows = []


def row(item, verdict, evidence):
    rows.append((item, verdict, evidence))


metal = pings('server-metal.log')
fallback_in_metal = [q for q in metal if q.get('renderer') == 'legacy']
reports = [q for q in metal if 'fps' in q and q.get('renderer') == 'metal']
drawn = [q for q in reports if (number(q, 'frames') or 0) > 0]
steady = drawn[1:]   # the first report covers the start-up, not a whole measuring window
dumps = {}
index = os.path.join(run, 'dumps', 'index.tsv')
if os.path.exists(index):
    for line in open(index):
        name, counter = line.split()
        dumps[name] = int(counter)

# 1: visible on screen
screens = sorted(glob.glob(os.path.join(run, 'screens', '*.png')))
if fallback_in_metal:
    row('1 visible on screen', 'fail', 'the saver fell back to legacy: ' + fallback_in_metal[0].get('fallback', '?'))
elif Image is None:
    row('1 visible on screen', 'not-run', 'Pillow is not installed: compare screens/ and dumps/ by eye')
elif not screens:
    row('1 visible on screen', 'not-run', 'no screenshots were written: grant Screen Recording, or send a photo of the screen')
else:
    seen, squares = {}, []
    for s in screens:
        with Image.open(s) as f:
            im = f.convert('RGB')
        d, c = digits(im), square(im)
        seen[os.path.basename(s)] = d
        if c:
            squares.append((os.path.basename(s), c))
    shown = {int(d) for d in seen.values() if d}
    if not shown:
        row('1 visible on screen', 'not-run', 'no screenshot shows the card (Screen Recording may be off): send a photo of the screen: ' + ', '.join(seen))
    else:
        matches = shown & set(dumps.values())
        moved = len({c for _, c in squares}) >= 2
        verdict = 'pass' if matches and moved else 'fail'
        row('1 visible on screen', verdict, f'digits on screen {sorted(shown)}, dump counters {sorted(dumps.values())}, matches {sorted(matches)}, square at {squares}; look at screens/')

# 2: dumps
if Image is None:
    row('2 PNG dumps', 'not-run', 'Pillow is not installed')
elif len(dumps) < 2:
    row('2 PNG dumps', 'fail', f'{len(dumps)} dump(s) arrived, two are needed')
else:
    opened = {}
    for n in dumps:
        with Image.open(os.path.join(run, 'dumps', n)) as f:
            opened[n] = f.convert('RGB')
    decoded = {n: digits(im) for n, im in opened.items()}
    inks = {n: ink(im) for n, im in opened.items()}
    names = sorted(opened)
    differ = opened[names[0]].tobytes() != opened[names[-1]].tobytes()
    right = all(decoded[n] == '%08d' % dumps[n] for n in names)
    text = all(v > 200 for v in inks.values())
    verdict = 'pass' if differ and right and text else 'fail'
    row('2 PNG dumps', verdict, f'{len(names)} dumps, digits {decoded}, overlay ink {inks}, first and last differ: {differ}')

# 3: 60 s of telemetry
ps_path = os.path.join(run, 'ps-metal.txt')
ps = open(ps_path).read().splitlines() if os.path.exists(ps_path) else []
if not steady:
    row('3 telemetry over the show', 'fail', 'no report with drawn frames arrived')
else:
    fps = [number(q, 'fps') for q in steady]
    def span(key):
        v = [number(q, key) for q in steady]
        return f'{key} {min(v):.2f}..{max(v):.2f}'
    verdict = 'pass' if min(fps) >= 29 and ps else 'fail'
    row('3 telemetry over the show', verdict, f'{len(steady)} reports; fps {min(fps):.1f}..{max(fps):.1f}; {span("gpu_ms")}; {span("cpu_ms")}; {span("enc_ms")}; '
        f'{span("drawable_wait_p95")}; {span("drawable_wait_max")}; last perview {steady[-1].get("perview")}; ps {len(ps)} samples in ps-metal.txt')

# 4: preview
crashes = int(env.get('crashes', '0') or 0)
answer = env.get('preview', '')
preview_pings = [q for q in pings('server-preview.log') if 'fps' in q and q.get('renderer') == 'metal']
if crashes:
    row('4 preview without a crash', 'fail', f'{crashes} crash report(s) in ~/Library/Logs/DiagnosticReports')
elif answer == 'y':
    row('4 preview without a crash', 'pass', f'owner saw the card move; {len(preview_pings)} reports, drawable {preview_pings[-1].get("drawable") if preview_pings else "n/a"}')
elif answer == 'n':
    row('4 preview without a crash', 'fail', 'the owner reports the card did not move in the preview')
else:
    row('4 preview without a crash', 'not-run', 'no answer from the owner')

# 5: after the exit
if env.get('exit_seen') != '1':
    row('5 silent after the exit', 'not-run', 'the screen saver did not exit in time')
else:
    # lifecycle pings (life=stop, willstop, engine-gone) say how the view stopped; only frames and telemetry count as noise
    after = [q for q in pings('server-after-exit.log') if q.get('saver') == 'metal' and 'life' not in q]
    ps_exit_path = os.path.join(run, 'ps-exit.txt')
    cpu = []
    if os.path.exists(ps_exit_path):
        for line in open(ps_exit_path):
            parts = line.split()
            if len(parts) >= 3 and parts[1].isdigit():
                cpu.append(float(parts[2].replace(',', '.')))
    worst = max(cpu) if cpu else 0.0
    verdict = 'pass' if not after and worst < 3 else 'fail'
    life = sorted({q['life'] for q in pings('server-through-exit.log') if 'life' in q} - {'start'})
    row('5 silent after the exit', verdict, f'{len(after)} pings after the exit; host CPU at most {worst:.1f} % ({len(cpu)} samples); '
        f'stopped by: {", ".join(life) or "nothing reported"}')

# 6: the clock
first = next((q for q in reports if number(q, 'time') is not None), None)
if first is None:
    row('6 shader time starts small', 'fail', 'no report')
else:
    t = number(first, 'time')
    row('6 shader time starts small', 'pass' if t < 10 else 'fail', f'first report: time {t:.2f} s')

# 7: legacy and the fallback
legacy = pings('server-legacy.log')
broken = pings('server-broken.log')
native = [q for q in legacy if q.get('saver') == 'native']
wrong = [q for q in legacy if q.get('saver') == 'metal' and 'life' not in q]   # the start ping is not a Metal frame
fell = [q for q in broken if q.get('renderer') == 'legacy' and 'fallback' in q]
broken_native = [q for q in broken if q.get('saver') == 'native']
legacy_ok = bool(native) and not wrong
fallback_ok = bool(fell) and bool(broken_native)
row('7 legacy and shader fallback', 'pass' if legacy_ok and fallback_ok else 'fail',
    f'renderer=legacy: {len(native)} native polls, {len(wrong)} metal; testBreakShader: {"fallback reported" if fell else "no fallback ping"}, {len(broken_native)} native polls')

if env.get('retried') == '1':
    print('NOTE: the host reported no visible view, so the run went on with ignoreOcclusion: the occlusion gate does not work in this host.')
print('S1 verdicts (METAL-PORT.md 4.2)\n')
width = max(len(r[0]) for r in rows)
for item, verdict, evidence in rows:
    print(f'{item:<{width}}  {verdict:<8} {evidence}')
print()
sys.exit(0 if all(r[1] == 'pass' for r in rows) else 1)
