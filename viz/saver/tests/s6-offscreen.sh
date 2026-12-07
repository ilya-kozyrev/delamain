#!/bin/sh
# S6 checks without a host or a server (METAL-PORT.md, section 4.2 S6): the build; the parity of Growth.swift / Hubs.swift with the
# page's own hubs.js, growth.js and main.js hubHeights (s6-parity.mjs, plus each perturbation and each mutation of the port
# failing); and four frozen frames (fresh, 175k with a question, 350k, closed hub) in Chrome and in metal-frame's pipeline,
# compared with the live thresholds of METAL-PORT.md section 5.3 (and a negative control: lift 0 must fail them).
# Usage: viz/saver/tests/s6-offscreen.sh [dump dir]   frames, heatmaps and the contact sheet go to the dump dir (default: temp).
# Exit: 0 all pass, 1 a check failed, 3 incomplete (no Playwright or Chrome: the frame comparison did not run).
set -u
cd "$(dirname "$0")/../.." || exit 2
tmp=$(mktemp -d "${TMPDIR:-/tmp}/s6-offscreen.XXXXXX") || exit 2
shots=${1:-$tmp}
mkdir -p "$shots"
fails=0; notrun=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; fails=$((fails + 1)); }
res=build/DelamainLive.saver/Contents/Resources

echo "== build"
if ./build.sh > "$tmp/build.log" 2>&1; then pass "build.sh"; else fail "build.sh"; tail -30 "$tmp/build.log"; fi
if grep "warning: " "$tmp/build.log" | grep -q "saver/"; then fail "no compiler warnings in saver/"; grep "warning: " "$tmp/build.log" | head; else pass "no compiler warnings in saver/"; fi

flags="-O -swift-version 5 -parse-as-library -target $(uname -m)-apple-macos13 -module-name DelamainLive"
frameworks="-framework ScreenSaver -framework QuartzCore -framework AppKit -framework CoreImage -framework IOKit -framework Metal -framework Accelerate"

echo "== parity with the page (hubs.js, growth.js, main.js hubHeights)"
# shellcheck disable=SC2086
swiftc $flags $frameworks saver/*.swift saver/metal/*.swift saver/tests/s6-dump.swift -o "$tmp/s6-dump" > "$tmp/dump.log" 2>&1 || { fail "compile s6-dump"; tail -20 "$tmp/dump.log"; }
if node saver/tests/s6-parity.mjs --bin "$tmp/s6-dump" --res "$res" > "$tmp/parity.log" 2>&1; then pass "s6-parity ($(grep -c '^PASS' "$tmp/parity.log") checks)"; else fail "s6-parity"; grep '^FAIL' "$tmp/parity.log" | head; fi
cp "$tmp/parity.log" "$shots/s6-parity.log"
for p in factor lift heights clearance draw colour; do
  if node saver/tests/s6-parity.mjs --bin "$tmp/s6-dump" --res "$res" --perturb "$p" > "$tmp/perturb-$p.log" 2>&1; then
    fail "perturb=$p is caught"; else pass "perturb=$p is caught: $(grep -m1 '^FAIL' "$tmp/perturb-$p.log" | cut -c1-150)"; fi
done

echo "== mutations of the port: a copy of saver/ with one line changed must fail the parity"
# name | file under saver/ | perl substitution
mutate() {
  rm -rf "$tmp/m"; mkdir -p "$tmp/m"; cp -R saver "$tmp/m/saver"
  perl -0pi -e "$3" "$tmp/m/saver/$2"
  if cmp -s "saver/$2" "$tmp/m/saver/$2"; then fail "mutation=$1 applies to saver/$2"; return; fi
  # shellcheck disable=SC2086
  (cd "$tmp/m" && swiftc $flags $frameworks saver/*.swift saver/metal/*.swift saver/tests/s6-dump.swift -o s6-dump) > "$tmp/m.log" 2>&1 \
    || { fail "mutation=$1 compiles"; tail -5 "$tmp/m.log"; return; }
  if node saver/tests/s6-parity.mjs --bin "$tmp/m/s6-dump" --res "$res" > "$tmp/mutation-$1.log" 2>&1; then
    fail "mutation=$1 is caught"; else pass "mutation=$1 is caught: $(grep -m1 '^FAIL' "$tmp/mutation-$1.log" | cut -c1-150)"; fi
}
# the same for what the S4 parity compares (the hub list live.js draw() hands out): a mutated s4-dump must fail s4-state-parity
mutate_s4() {
  rm -rf "$tmp/m4"; mkdir -p "$tmp/m4"; cp -R saver "$tmp/m4/saver"
  perl -0pi -e "$3" "$tmp/m4/saver/$2"
  if cmp -s "saver/$2" "$tmp/m4/saver/$2"; then fail "mutation=$1 applies to saver/$2"; return; fi
  # shellcheck disable=SC2086
  (cd "$tmp/m4" && swiftc $flags $frameworks saver/*.swift saver/metal/*.swift saver/tests/s4-dump.swift -o s4-dump) > "$tmp/m4.log" 2>&1 \
    || { fail "mutation=$1 compiles"; tail -5 "$tmp/m4.log"; return; }
  if node saver/tests/s4-state-parity.mjs --bin "$tmp/m4/s4-dump" > "$tmp/mutation-$1.log" 2>&1; then
    fail "mutation=$1 is caught (s4-state-parity)"; else pass "mutation=$1 is caught (s4-state-parity): $(grep -m1 '^FAIL' "$tmp/mutation-$1.log" | cut -c1-150)"; fi
}
mutate_s4 module-list-ctx metal/Hubs.swift 's/ctx: Double\(\$0\.ctx\)\)/ctx: Double(\$0.ctx) + 1)/'
mutate_s4 module-list-questions metal/Hubs.swift 's/questions: t\.questions\) \}/questions: 0) }/'
mutate module-lights metal/Hubs.swift 's/        lights\.set\(list\.lights\)\n//'
mutate module-sign-anchor metal/LiveState.swift 's/if let lights = hubLights \{/if false, let lights = hubLights {/'
mutate height-factor metal/Hubs.swift 's/15 \+ 9 \* t\)/15 + 0 * t)/'
mutate height-cap metal/Hubs.swift 's/0\.9 \* ownerHeight/0.95 * ownerHeight/'
mutate clearance-on-rise metal/Growth.swift 's/if target > \(clearK\[id\] \?\? 1\) \{/if false {/'
mutate clearance-polygon metal/Hubs.swift 's/\(\$0\.y \+ height\) \* 2/(\$0.y + height)/'
mutate clearance-height metal/Hubs.swift 's/o\.height = fresh\[i\]\.height;/o.height = o.height;/'
mutate timing-rise metal/Growth.swift 's/riseMs = 3000\.0/riseMs = 3100.0/'
mutate timing-gap metal/Growth.swift 's/minGapMs = 10000\.0/minGapMs = 9000.0/'
mutate reduced-motion metal/Growth.swift 's/if reduceMotion \{ s\.k/if false { s.k/'
mutate settle metal/Growth.swift 's/10 \+ t \* \(-15 \+ 6 \* t\)/10 + t * (-14 + 6 * t)/'
mutate level-gain metal/Growth.swift 's/\* 0\.09/* 0.1/g'
mutate fixed-pads metal/Growth.swift 's/, !fixed\.contains\(id\) else/ else/g'
# (max(0, groundY - p.y) is not mutated: it only matters inside the 0.001 tolerance, where the lift moves by under 0.001 px)
mutate lift-wall-span metal/Growth.swift 's/p\.y >= groundY - h - 0\.001/p.y >= groundY - h * 0.5/'
mutate spire metal/Hubs.swift 's/height \* 0\.8/height * 0.7/'
mutate beacon-pulse metal/Hubs.swift 's/now \* 2 \* \.pi \/ 3000/now * 2 * .pi \/ 3100/'
mutate beacon-glow metal/Hubs.swift 's/0\.9 \* s\.k/0.8 * s.k/'

echo "== frozen frames: four hubs, WebGL page against the pass graph, live thresholds"
pw=${NODE_PATH:-$HOME/.cache/codex-runtimes/codex-primary-runtime/dependencies/node/node_modules}
# shellcheck disable=SC2086
swiftc $flags $frameworks saver/*.swift saver/metal/*.swift saver/tests/s6-frame.swift -o "$tmp/s6-frame" > "$tmp/frame.log" 2>&1 || { fail "compile s6-frame"; tail -20 "$tmp/frame.log"; }
if [ -d "$pw/playwright" ] && [ -x "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" ]; then
  if NODE_PATH=$pw node saver/tests/s6-capture-ref.cjs "$tmp/ref" > "$tmp/ref.log" 2>&1; then pass "WebGL reference captured ($(grep 'page hub factors' "$tmp/ref.log"))"
  else fail "WebGL reference captured"; tail -5 "$tmp/ref.log"; fi
  if [ -s "$tmp/ref/spec.json" ] && "$tmp/s6-frame" "$res" "$tmp/metal" "$tmp/ref/spec.json" > "$tmp/render.log" 2>&1; then
    pass "s6-frame renders the four hubs ($(head -1 "$tmp/render.log" | cut -c1-120))"
    if python3 saver/tests/compare.py "$tmp/ref" "$tmp/metal" "$tmp/compare" --kind live --sheet "$tmp/compare/sheet.png" > "$tmp/compare.log" 2>&1; then pass "four hubs, two moments each, pass the live thresholds"
    else fail "four hubs pass the live thresholds"; fi
    grep -E '^(PASS|FAIL) ' "$tmp/compare.log" | sed 's/^/  /'
    # the whole-frame thresholds cannot see a wrong hub height (the hub is a small part of the frame): the hub crop (the raised box plus a
    # margin, from spec.json) must hold >= 45 dB on all eight frames
    if python3 saver/tests/s6-crop.py "$tmp/ref" "$tmp/metal" > "$tmp/crop.log" 2>&1; then pass "hub crop of the four hubs, two moments each (>= 45 dB)"; else fail "hub crop of the four hubs"; fi
    sed 's/^/  /' "$tmp/crop.log"
    # negative controls and frame mutations with per-frame expectations: exactly these views must fall below the crop floor, the rest must hold it
    frame_control() {   # name | views that must fail | frames dir
      if python3 saver/tests/s6-crop.py "$tmp/ref" "$3" --expect-fail "$2" > "$tmp/ctl-$1.log" 2>&1; then pass "$1: exactly [$2] fall below the crop floor"
      else fail "$1: exactly [$2] fall below the crop floor"; sed 's/^/  /' "$tmp/ctl-$1.log"; fi
    }
    frame_mutation() {  # name | file under saver/ | perl substitution | views that must fail
      rm -rf "$tmp/fm-$1"; mkdir -p "$tmp/fm-$1"; cp -R saver "$tmp/fm-$1/saver"
      perl -0pi -e "$3" "$tmp/fm-$1/saver/$2"
      if cmp -s "saver/$2" "$tmp/fm-$1/saver/$2"; then fail "frame mutation=$1 applies to saver/$2"; return; fi
      # shellcheck disable=SC2086
      if (cd "$tmp/fm-$1" && swiftc $flags $frameworks saver/*.swift saver/metal/*.swift saver/tests/s6-frame.swift -o s6-frame) > "$tmp/fm-$1.log" 2>&1; then
        "$tmp/fm-$1/s6-frame" "$res" "$tmp/fm-$1/metal" "$tmp/ref/spec.json" > /dev/null 2>&1
        frame_control "frame mutation=$1" "$4" "$tmp/fm-$1/metal"
      else fail "frame mutation=$1 compiles"; tail -5 "$tmp/fm-$1.log"; fi
    }
    # lift 0 (hubs left at their plain height): every frame whose factor is not 1 must fail (fresh 1.5, 175k 2.0, 350k 2.4; closed is 1)
    S6_NOLIFT=1 "$tmp/s6-frame" "$res" "$tmp/nolift" "$tmp/ref/spec.json" > /dev/null 2>&1
    frame_control "negative control: lift 0" "fresh,175k-question,350k" "$tmp/nolift"
    python3 saver/tests/compare.py "$tmp/ref" "$tmp/nolift" "$tmp/compare-nolift" --kind live > "$tmp/nolift.log" 2>&1
    echo "INFO lift 0 against the whole-frame live thresholds: $(grep -c '^FAIL' "$tmp/nolift.log") of 8 frames fail (not an expectation: see the report)"
    frame_mutation height-factor metal/Hubs.swift 's/15 \+ 9 \* t\)/15 + 0 * t)/' "175k-question,350k"                     # the context is ignored: 1.5x for all
    frame_mutation factor-rounding metal/Hubs.swift 's/\.rounded\(\.toNearestOrAwayFromZero\) \/ 10/.rounded(.down) \/ 10/' "175k-question"   # 1.9x instead of 2.0x
    frame_mutation closed-ignored metal/Hubs.swift 's/    if !open \{ return 1 \}\n//' "closed"                                      # a closed hub raised like an open one
    frame_mutation lift-scale metal/Growth.swift 's/Float\(liftCoefficient\(b\.id\)\)/Float(liftCoefficient(b.id) * 0.93)/' "fresh,175k-question,350k"
    mkdir -p "$shots/ref" "$shots/metal" "$shots/compare"
    cp "$tmp/ref"/*.png "$tmp/ref/spec.json" "$tmp/ref/ref.json" "$shots/ref/"; cp "$tmp/metal"/*.png "$shots/metal/"; cp "$tmp/compare"/* "$shots/compare/" 2>/dev/null
  else fail "s6-frame renders the four hubs"; tail -5 "$tmp/render.log"; fi
else
  echo "NOT RUN frozen frames: no Playwright at $pw or no Chrome"; notrun=$((notrun + 1))
fi

echo
if [ "$fails" -gt 0 ]; then echo "S6 OFFSCREEN: $fails FAILED ($notrun not run)"; code=1
elif [ "$notrun" -gt 0 ]; then echo "S6 OFFSCREEN: INCOMPLETE ($notrun not run)"; code=3
else echo "S6 OFFSCREEN: ALL PASS"; code=0; fi
rm -rf "$tmp"
exit $code
