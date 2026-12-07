#!/bin/bash
# S8 offscreen entry point (METAL-PORT.md 4.2 S8, 5.2-5.4): every slice suite on the merged tree, then the live scenes — the real
# live page in Chrome (live-ref.cjs) and the saver's LiveCity (s8-live.swift) on the same scripted inputs — checked for
#   simulation: per-frame taxis (state, x, y, z, phase, route duration to 1e-9), firework stats and live.rand() call counts equal
#               over every frame; cameras equal at each capture; no page errors; the painter fits its ring slot
#   S7 F4:      the merge and the release light more than one building; growth.point moves a raised hub, not a plain building
#   pixels:     compare.py --kind live-scene on each capture, s8-crop.py (raised hubs >= 40 dB, see its docstring), contact sheet
#   mutations:  each S8_MUTATE perturbation must fail more scenes (or hub crops, for lift) than the clean run
# Usage: s8-offscreen.sh [--live-only] [<shots dir>]   (--live-only skips the slice suites)
# Exit 0 = all pass, 1 = a check failed, 3 = incomplete (node, swiftc, python3, Chrome or Playwright missing).
set -u
cd "$(dirname "$0")/../.." || exit 2
viz=$(pwd)
suites=1
[ "${1:-}" = "--live-only" ] && { suites=0; shift; }
shots=$(mkdir -p "${1:-build/s8-shots}" && cd "${1:-build/s8-shots}" && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/s8-offscreen.XXXXXX") || exit 2
fails=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; fails=$((fails + 1)); }
chrome='/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
for t in node swiftc python3; do command -v $t > /dev/null || { echo "S8 OFFSCREEN: INCOMPLETE ($t is needed)"; exit 3; }; done
[ -x "$chrome" ] && node -e 'require("playwright")' 2> /dev/null || { echo "S8 OFFSCREEN: INCOMPLETE (Chrome and Playwright on NODE_PATH are needed)"; exit 3; }

if [ "$suites" = 1 ]; then
  echo "== slice suites (logs in $tmp/suites)"
  mkdir -p "$tmp/suites"
  suite() { local name=$1; shift; if "$@" > "$tmp/suites/$name.log" 2>&1; then pass "$name: $(tail -1 "$tmp/suites/$name.log" | cut -c1-120)"; else fail "$name (exit $?): see $tmp/suites/$name.log"; fi; }
  suite build bash build.sh
  suite s1 bash saver/tests/s1-offscreen.sh
  suite s2 bash saver/tests/s2-offscreen.sh --shots "$shots/s2"
  suite s2-bake node saver/tests/s2-bake-check.mjs
  suite prefs bash saver/tests/prefs-backup-test.sh
  suite s3 bash saver/tests/s3-offscreen.sh --shots "$shots/s3"
  suite s4 sh saver/tests/s4-offscreen.sh "$shots/s4"
  suite s5 sh saver/tests/s5-offscreen.sh
  suite s6 bash saver/tests/s6-offscreen.sh "$shots/s6"
  suite s7 bash saver/tests/s7-offscreen.sh "$shots/s7"
elif [ ! -d build/DelamainLive.saver ]; then
  ./build.sh > "$tmp/build.log" 2>&1 || { fail "build.sh"; tail -20 "$tmp/build.log"; }
fi

echo "== live scenes"
res=build/DelamainLive.saver/Contents/Resources
# shellcheck disable=SC2086
swiftc -O -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos13" -module-name DelamainLive \
  -framework ScreenSaver -framework QuartzCore -framework AppKit -framework CoreImage -framework IOKit -framework Metal \
  saver/*.swift saver/metal/*.swift saver/tests/s8-live.swift -o "$tmp/s8-live" > "$tmp/s8-live-build.log" 2>&1 \
  || { fail "compile s8-live"; tail -20 "$tmp/s8-live-build.log"; echo "S8 OFFSCREEN: $fails FAILED"; exit 1; }
grep -q "warning: " "$tmp/s8-live-build.log" && { fail "no compiler warnings in s8-live"; grep "warning: " "$tmp/s8-live-build.log" | head; }
# CityRuntime's wiring with a stand-in feed and clock (review-metal-s8 F2/F3): fallback at 15 s / 60 s, the camera fits the view
swiftc -O -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos13" -module-name DelamainLive \
  -framework ScreenSaver -framework QuartzCore -framework AppKit -framework CoreImage -framework IOKit -framework Metal \
  saver/*.swift saver/metal/*.swift saver/tests/s8-runtime.swift -o "$tmp/s8-runtime" > "$tmp/s8-runtime-build.log" 2>&1 \
  && "$tmp/s8-runtime" "$res" saver/tests/fixtures > "$tmp/s8-runtime.log" 2>&1 && pass "s8-runtime: $(tail -1 "$tmp/s8-runtime.log")" \
  || { fail "s8-runtime: see $tmp/s8-runtime.log"; grep "^FAIL" "$tmp/s8-runtime.log"; tail -5 "$tmp/s8-runtime-build.log"; }
# the saver's v8Sort against Chrome's own sort (S5's suite compares with Node and an emulation of Chrome's short sort)
swiftc -O -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos13" -module-name DelamainLive \
  -framework ScreenSaver -framework QuartzCore -framework AppKit -framework CoreImage -framework IOKit -framework Metal \
  saver/*.swift saver/metal/*.swift saver/tests/s8-sort-check.swift -o "$tmp/s8-sort-check" > "$tmp/s8-sort-build.log" 2>&1 \
  && "$tmp/s8-sort-check" > "$tmp/sort-swift.txt" && node saver/tests/s8-sort-check.cjs "$tmp/sort-chrome.txt" > "$tmp/sort-chrome.log" 2>&1 \
  && n=$(wc -l < "$tmp/sort-swift.txt" | tr -d ' ') && [ "$n" -gt 3000 ] && cmp -s "$tmp/sort-swift.txt" "$tmp/sort-chrome.txt" \
  && pass "v8Sort sorts as Chrome's Array.prototype.sort (random comparator, n 2-80 x 40 seeds: $n orders and call counts)" \
  || { fail "v8Sort vs Chrome: see $tmp/sort-swift.txt, $tmp/sort-chrome.txt"; diff "$tmp/sort-swift.txt" "$tmp/sort-chrome.txt" | head -3; tail -3 "$tmp/s8-sort-build.log" "$tmp/sort-chrome.log"; }
frames=1270   # live-ref.cjs: the last capture
if S8_TRACE=1-$frames node saver/tests/live-ref.cjs "$tmp/ref" > "$tmp/live-ref.log" 2>&1; then pass "live-ref.cjs (the live page in Chrome)"
else fail "live-ref.cjs: see $tmp/live-ref.log"; tail -5 "$tmp/live-ref.log"; fi
S8_TRACE=1-$frames "$tmp/s8-live" "$res" assets/gl "$tmp/ref/scene.json" "$tmp/metal" > "$tmp/s8-live.log" 2>&1 \
  && pass "s8-live (the saver's LiveCity)" || { fail "s8-live: see $tmp/s8-live.log"; tail -5 "$tmp/s8-live.log"; }

python3 - "$tmp/ref/page-facts.json" "$tmp/metal/facts.json" <<'PY' || fails=$((fails + 1))
import json, sys
P, M = (json.load(open(p)) for p in sys.argv[1:3])
bad = 0
def check(name, err):
    global bad
    print(('FAIL ' if err else 'PASS ') + name + (': ' + err if err else '')); bad += bool(err)
check('no page errors', '; '.join(P['errors'][:3]) if P['errors'] else None)
pt, mt = {t['frame']: t for t in P['trace']}, {t['frame']: t for t in M['trace']}
num = lambda v: 0 if v is None else v
err, off, frames = None, None, 0
for f in sorted(pt):
    a, b = pt[f], mt.get(f)
    if b is None: err = f'frame {f}: no Swift trace'; break
    if a.get('rand') is not None:   # capture frames carry no counter on the page side
        off = b['rand'] - a['rand'] if off is None else off
        if b['rand'] - a['rand'] != off: err = f'frame {f}: live.rand() calls page {a["rand"] + off} Swift {b["rand"]} (as offsets from frame 1)'; break
    ca, cb = a.get('celebrations') or {}, b.get('celebrations') or {}
    if any(ca.get(k) != cb.get(k) for k in ('queued', 'started', 'skipped')): err = f'frame {f}: fireworks page {ca} Swift {cb}'; break
    A, B = a['fl'], b['fl']
    if len(A) != len(B): err = f'frame {f}: taxis page {len(A)} Swift {len(B)}'; break
    if A and len(A[0]) < 6: continue   # capture frames: the page writes the rounded capture facts
    d = [(i, x, y) for i, (x, y) in enumerate(zip(A, B)) if x[0] != y[0] or any(abs(num(x[k]) - num(y[k])) > 1e-9 for k in range(1, 6))]
    if d: err = f'frame {f}: taxi {d[0][0]} page {d[0][1]} Swift {d[0][2]}'; break
    frames += 1
check(f'simulation: taxis, fireworks and live.rand() calls equal on every traced frame ({frames} frames)', err or (None if frames > 1000 else f'only {frames} frames compared'))
pf, mf = {f['name']: f for f in P['facts']}, {f['name']: f for f in M['facts']}
cam = [n for n in pf if max(abs(pf[n]['camera'][k] - mf[n]['camera'][k]) for k in ('x', 'y', 'z')) > 1e-9]
check(f'cameras equal at the {len(pf)} captures (1e-9)', ', '.join(cam) or None)
flyers = [n for n in pf if pf[n]['flyers'] != mf[n]['flyers']]
check('taxi states equal at the captures', ', '.join(flyers) or None)
signs = [n for n in pf if [s[0] for s in pf[n]['signs']] != [s[0] for s in mf[n]['signs']]]
check('the same hubs carry an alert sign at the captures', ', '.join(signs) or None)
def far(A, B, tol=1.0): return len(A) != len(B) or any(len(a) != len(b) or any(abs(x - y) > tol for x, y in zip(a, b)) for a, b in zip(A, B))
obst = [f"{n} page {[[round(v, 1) for v in o] for o in pf[n]['obstacles']]} Swift {[[round(v, 1) for v in o] for o in mf[n]['obstacles']]}"
        for n in pf if far(pf[n]['obstacles'], mf[n]['obstacles'])]
check('HUD label obstacles are the page DOM panels (live.js drawBackdrop) at the captures (1 CSS px)', '; '.join(obst[:2]) or None)
place = [f"{n} page {pf[n]['signs']} Swift {mf[n]['signs']}" for n in pf if far([s[1:] for s in pf[n]['signs']], [s[1:] for s in mf[n]['signs']])]
check('alert signs stand where the page puts them (labelPosition, 1 CSS px)', '; '.join(place[:2]) or None)
ring = [n for n in mf if not mf[n]['ringFits'] or mf[n]['painterOverflow']]
check('painter streams fit the ring slot, no painter overflow', ', '.join(ring) or None)
lit = {k: n for n in mf for k, n in mf[n]['fireworkBuildings']}
check(f'S7 F4: the merge and the release light more than one building (pr-merged {lit.get("pr-merged")}, release {lit.get("release")})',
      None if lit.get('pr-merged', 0) > 1 and lit.get('release', 0) > 1 else 'snapshot not wired?')
dw = mf['district-work-3']['work']
check(f'district-work-3: projects working at level 3 ({sum(1 for w in dw if w[1] == 3 and w[2] >= 3)} of {len(dw)})',
      None if any(w[1] == 3 and w[2] >= 3 for w in dw) else str(dw))
shift = mf['firework-merge']['pointShift']
check(f'S7 F4: growth.point moves raised hub {int(shift[0][0])} by {shift[0][2]:.2f} and leaves building {int(shift[1][0])} alone',
      None if len(shift) == 2 and abs(shift[0][2]) > 1 and shift[1][1:] == [0, 0] else str(shift))
sys.exit(1 if bad else 0)
PY

mkdir -p "$shots/live"
python3 saver/tests/compare.py "$tmp/ref" "$tmp/metal" "$tmp/compare" --kind live-scene --sheet "$shots/live/sheet.png" > "$tmp/compare.log" 2>&1
grep -E "^(PASS|FAIL)" "$tmp/compare.log"
grep -q "^FAIL" "$tmp/compare.log" && fail "live scenes (compare.py --kind live-scene)" || pass "live scenes: $(tail -1 "$tmp/compare.log")"
# live-scene hub-crop floor 40 dB (D-METAL-013 Q-B, metal-s8-2-REPORT §5; S6 frozen frames keep 45): s8-crop.py's default
python3 saver/tests/s8-crop.py "$tmp/ref" "$tmp/metal" > "$tmp/crop.log" 2>&1 && pass "hub crops: $(tail -1 "$tmp/crop.log")" \
  || { grep "^FAIL" "$tmp/crop.log"; fail "hub crops: $(tail -1 "$tmp/crop.log")"; }
cp "$tmp/compare.log" "$tmp/crop.log" "$tmp/metal/facts.json" "$shots/live/" 2> /dev/null
cp "$tmp/ref/page-facts.json" "$shots/live/" 2> /dev/null

echo "== mutations (each must fail more than the clean run)"
clean=$(grep -c "^PASS" "$tmp/compare.log"); clean_crop=$(grep -c "^PASS" "$tmp/crop.log")
for m in painter-sharp camera windows hub-lights nowork lift; do
  S8_MUTATE=$m "$tmp/s8-live" "$res" assets/gl "$tmp/ref/scene.json" "$tmp/mut-$m" > "$tmp/mut-$m.log" 2>&1 || { fail "mutation $m: s8-live failed"; continue; }
  if [ "$m" = lift ]; then   # a 7 % lower hub hides in whole frames; the hub crops see it
    # live-scene floor 40 dB (D-METAL-013 Q-B, metal-s8-2-REPORT §5; S6 frozen frames keep 45): s8-crop.py's default
    python3 saver/tests/s8-crop.py "$tmp/ref" "$tmp/mut-$m" > "$tmp/crop-$m.log"
    grep -E "^(PASS|FAIL) " "$tmp/crop-$m.log" | sed "s/^/   lift: /"   # per hub, which boxes the lift moves below the floor
    n=$(grep -c "^PASS" "$tmp/crop-$m.log")
    [ "$n" -lt "$clean_crop" ] && pass "mutation lift caught by the hub crops ($n of the clean $clean_crop pass)" || fail "mutation lift not caught ($n hub crops pass, clean $clean_crop)"
  else
    python3 saver/tests/compare.py "$tmp/ref" "$tmp/mut-$m" "$tmp/compare-$m" --kind live-scene > "$tmp/compare-$m.log" 2>&1
    n=$(grep -c "^PASS" "$tmp/compare-$m.log")
    [ "$n" -lt "$clean" ] && pass "mutation $m caught ($n of the clean $clean scenes pass)" || fail "mutation $m not caught ($n scenes pass, clean $clean)"
    # the district work scene must see the work (review-metal-s8 F4)
    [ "$m" = nowork ] && { grep "district-work-3" "$tmp/compare-$m.log" | grep -q "^FAIL" && pass "mutation nowork fails district-work-3" \
      || fail "mutation nowork does not fail district-work-3: $(grep district-work-3 "$tmp/compare-$m.log")"; }
  fi
done
echo "   (traffic = 0 is invisible at these thresholds: s5-sim-parity compares updateRoadTraffic value for value instead)"

echo "shots: $shots/live; scratch: $tmp"
if [ "$fails" -eq 0 ]; then echo "S8 OFFSCREEN: ALL PASS"; exit 0; fi
echo "S8 OFFSCREEN: $fails FAILED"; exit 1
