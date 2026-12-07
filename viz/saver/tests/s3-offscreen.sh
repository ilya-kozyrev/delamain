#!/bin/sh
# S3 checks without a host (METAL-PORT.md, section 4.2 S3): the painter port against painter.js.
#   1. stream parity: tests/s3-scenario.json and 30 generated scenarios, soft and sharp streams (s3-painter-parity.mjs)
#   2. tessellation time of the whole 209 715-vertex budget (s3-scenario bench, -O), median <= 3 ms
#   3. the painter test card over the static city, Metal (s3-scenario frame, StaticScene.encode) against WebGL
#      (s3-capture-ref.cjs), painter thresholds of section 5.3 (compare.py --kind painter), including the limits on the
#      painter's contribution chosen in S3: both sides also render the views without the painter (an empty scenario),
#      compare.py --base subtracts them
#   4. mutations: each copy of the port with one change must fail (Swift ones: the stream parity; shader and pipeline
#      ones: the pixel thresholds)
# Touches nothing outside viz/build and a temp directory: no install, no defaults, no server.
# Usage: viz/saver/tests/s3-offscreen.sh [--shots <dir>] [--ref <dir>] [--keep]
# Exit: 0 all checks ran and passed, 1 a check failed, 3 incomplete (a check did not run), 2 bad arguments.
#   --ref <dir>   WebGL references from s3-capture-ref.cjs (with static/); without it they are captured when Playwright is found
#                 (NODE_PATH, or the Codex runtime path of viz/tests/gl/README.md), otherwise the pixel checks are NOT RUN.
set -u
cd "$(dirname "$0")/../.." || exit 2
keep=""; ref=""; shots=""
while [ $# -gt 0 ]; do
  case "$1" in --keep) keep=1;; --ref) ref=$2; shift;; --shots) shots=$2; shift;; *) echo "unknown argument $1"; exit 2;; esac
  shift
done
tmp=$(mktemp -d "${TMPDIR:-/tmp}/s3-offscreen.XXXXXX") || exit 2
res=build/DelamainLive.saver/Contents/Resources
fails=0; notrun=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; fails=$((fails + 1)); }
skip() { echo "NOT RUN $1"; notrun=$((notrun + 1)); }
finish() {
  [ -n "$shots" ] && [ -d "$tmp/cmp" ] && { mkdir -p "$shots"; cp "$tmp"/metal/*.png "$tmp"/cmp/* "$shots/" 2>/dev/null; cp "$tmp"/ref/*.png "$shots/" 2>/dev/null; \
    for f in "$tmp"/ref/painter-*.png; do [ -f "$f" ] && cp "$f" "$shots/ref-$(basename "$f")"; done; cp "$tmp"/mutations.txt "$shots/" 2>/dev/null; }
  if [ -n "$keep" ]; then echo "kept: $tmp"; else rm -rf "$tmp"; fi
  if [ "$fails" -gt 0 ]; then echo "S3: $fails failed, $notrun not run"; exit 1; fi
  if [ "$notrun" -gt 0 ]; then echo "S3: incomplete, $notrun not run"; exit 3; fi
  echo "S3: all checks passed"; exit 0
}
flags="-O -swift-version 5 -parse-as-library -target $(uname -m)-apple-macos13 -module-name DelamainLive"
frameworks="-framework ScreenSaver -framework QuartzCore -framework AppKit -framework CoreImage -framework IOKit -framework Metal -framework Accelerate"
seeds=""; for i in $(seq 1 30); do seeds="$seeds --random $i"; done

echo "== build"
if ./build.sh > "$tmp/build.log" 2>&1; then pass "build.sh"; else fail "build.sh"; tail -30 "$tmp/build.log"; finish; fi
[ -s "$res/Painter.metal" ] && pass "bundle has Painter.metal" || fail "bundle has Painter.metal"
if grep "warning: " "$tmp/build.log" | grep -q "saver/metal/"; then fail "no compiler warnings in saver/metal"; grep "warning: " "$tmp/build.log" | head; else pass "no compiler warnings in saver/metal"; fi
# shellcheck disable=SC2086
if swiftc $flags $frameworks saver/*.swift saver/metal/*.swift saver/tests/s3-scenario.swift -o "$tmp/s3-scenario" > "$tmp/cc.log" 2>&1; then pass "compile s3-scenario"
else fail "compile s3-scenario"; tail -20 "$tmp/cc.log"; finish; fi

echo "== 1. streams per pass against painter.js"
# shellcheck disable=SC2086
if node saver/tests/s3-painter-parity.mjs --bin "$tmp/s3-scenario" $seeds > "$tmp/parity.log" 2>&1; then
  pass "stream parity: scenario + 30 random scenarios"; grep '^PASS scenario' "$tmp/parity.log" | sed 's/^/  /'
  echo "  $(grep -c '^PASS random' "$tmp/parity.log") random stream checks pass"
else fail "stream parity"; grep '^FAIL' "$tmp/parity.log" | head -5; fi
calls=$(python3 -c "import json;print(len([c for c in json.load(open('saver/tests/s3-scenario.json'))['calls'] if c[0]!='set']))")
[ "$calls" -ge 40 ] && pass "scenario has $calls painter calls besides property sets (>= 40)" || fail "scenario has >= 40 calls (got $calls)"

echo "== 2. tessellation time"
"$tmp/s3-scenario" bench > "$tmp/bench.log" 2>&1
b=$(grep '^bench' "$tmp/bench.log"); echo "INFO $b"
median=$(printf '%s' "$b" | sed -n 's/.*tessellation ms median \([0-9.]*\).*/\1/p')
[ -n "$median" ] && awk -v m="$median" 'BEGIN{exit !(m <= 3)}' && pass "209 715 vertices tessellate in $median ms (median, <= 3)" || fail "tessellation <= 3 ms (got '$median')"

echo "== 3. the painter test card against WebGL (section 5.3, painter)"
if [ -z "$ref" ]; then
  pw=${NODE_PATH:-$HOME/.cache/codex-runtimes/codex-primary-runtime/dependencies/node/node_modules}
  if [ -d "$pw/playwright" ] && [ -x "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" ]; then
    if NODE_PATH=$pw node saver/tests/s3-capture-ref.cjs "$tmp/ref" > "$tmp/ref.log" 2>&1; then ref=$tmp/ref; pass "WebGL reference captured"
    else fail "WebGL reference captured"; tail -5 "$tmp/ref.log"; fi
  else skip "WebGL reference: no Playwright at $pw or no Chrome"; fi
fi
render() {   # render <binary> <resources> <out dir>
  "$1" frame "$2" saver/tests/s3-scenario.json "$3" > "$3.log" 2>&1 && [ "$(ls "$3"/painter-*.png 2>/dev/null | wc -l | tr -d ' ')" = 2 ]
}
echo '{"calls":[],"images":{}}' > "$tmp/empty.json"
if "$tmp/s3-scenario" frame "$res" "$tmp/empty.json" "$tmp/mstatic" > "$tmp/mstatic.log" 2>&1; then pass "Metal views without the painter rendered"
else fail "Metal views without the painter rendered"; tail -5 "$tmp/mstatic.log"; fi
[ -z "$ref" ] || [ -d "$ref/static" ] || { fail "WebGL views without the painter in $ref/static"; ref=""; }
if render "$tmp/s3-scenario" "$res" "$tmp/metal"; then pass "Metal test card rendered ($(head -1 "$tmp/metal.log"))"; else fail "Metal test card rendered"; tail -5 "$tmp/metal.log"; fi
if [ -n "$ref" ]; then
  if python3 saver/tests/compare.py "$ref" "$tmp/metal" "$tmp/cmp" --kind painter --base "$ref/static" "$tmp/mstatic" --sheet "$tmp/cmp/sheet.png" > "$tmp/compare.log" 2>&1; then
    pass "both views pass the painter thresholds"
  else fail "both views pass the painter thresholds"; fi
  grep -E '^(PASS|FAIL) ' "$tmp/compare.log" | sed 's/^/  /'
fi

echo "== 4. mutations of the port"
: > "$tmp/mutations.txt"
copy() { rm -rf "$tmp/m"; mkdir -p "$tmp/m"; cp -R saver "$tmp/m/saver"; }
apply() {   # apply <name> <file under saver/> <perl substitution>
  perl -0pi -e "$3" "$tmp/m/saver/$2"
  if cmp -s "saver/$2" "$tmp/m/saver/$2"; then fail "mutation=$1 applies to saver/$2"; return 1; fi
}
build_copy() {
  # shellcheck disable=SC2086
  (cd "$tmp/m" && swiftc $flags $frameworks saver/*.swift saver/metal/*.swift saver/tests/s3-scenario.swift -o s3-scenario) > "$tmp/m.log" 2>&1 \
    || { fail "mutation=$1 compiles"; tail -5 "$tmp/m.log"; return 1; }
}
# a Swift mutation must fail the stream parity
stream_mutation() {
  copy; apply "$1" "$2" "$3" || return; build_copy "$1" || return
  # shellcheck disable=SC2086
  if node saver/tests/s3-painter-parity.mjs --bin "$tmp/m/s3-scenario" $seeds > "$tmp/mutation-$1.log" 2>&1; then
    fail "mutation=$1 is caught by the stream parity"
  else pass "mutation=$1 is caught by the stream parity: $(grep -m1 '^FAIL' "$tmp/mutation-$1.log" | cut -c1-150)"; fi
  echo "$1 (stream): $(grep -m1 '^FAIL' "$tmp/mutation-$1.log" | cut -c1-200)" >> "$tmp/mutations.txt"
}
# a shader or pipeline mutation must fail the pixel thresholds: Painter.metal in a copy of the bundle's Resources, or a
# rebuilt copy of the port for a Swift-side GPU change
pixel_mutation() {
  [ -n "$ref" ] || { skip "mutation=$1 (no WebGL reference)"; return; }
  copy; apply "$1" "$2" "$3" || return
  rm -rf "$tmp/mres"; cp -R "$res" "$tmp/mres"; cp "$tmp/m/saver/metal/Painter.metal" "$tmp/mres/Painter.metal"
  bin=$tmp/s3-scenario
  case "$2" in *.swift) build_copy "$1" || return; bin=$tmp/m/s3-scenario;; esac
  rm -rf "$tmp/mo" "$tmp/mc"
  render "$bin" "$tmp/mres" "$tmp/mo" || { fail "mutation=$1 renders"; tail -3 "$tmp/mo.log"; return; }
  python3 saver/tests/compare.py "$ref" "$tmp/mo" "$tmp/mc" --kind painter --base "$ref/static" "$tmp/mstatic" > "$tmp/mutation-$1.log" 2>&1
  r=$?
  line=$(grep -E '^(PASS|FAIL) ' "$tmp/mutation-$1.log" | sed 's/ PSNR/: PSNR/' | tr '\n' ';' | cut -c1-400)
  if [ $r -eq 1 ]; then pass "mutation=$1 is caught by the pixel thresholds: $line"
  else fail "mutation=$1 is caught by the pixel thresholds: $line"; fi
  echo "$1 (pixels): $line" >> "$tmp/mutations.txt"
}
stream_mutation cap metal/Painter.swift 's/Double\(j\) \* Double\.pi \/ 12/Double(j) * Double.pi \/ 13/'
stream_mutation join metal/Painter.swift 's/ww\[i\] \* 0\.65/ww[i] * 0.5/'
stream_mutation gradient-stop metal/Painter.swift 's/where colour\(s\.colour\)\.w > colour\(best\)\.w/where colour(s.colour).w < colour(best).w/'
stream_mutation blend-flag metal/Painter.swift 's/let lighter = globalCompositeOperation == \.lighter/let lighter = false/'
stream_mutation trail-smoothing metal/Painter.swift 's/points\[i\] \* 2 \+/points[i] * 3 +/'
stream_mutation stroke-mode metal/Painter.swift 's/lineWidth > 2 && colour\(strokeStyle\)\.w < 0\.5 \? 8 : 9/lineWidth > 2 \&\& colour(strokeStyle).w < 0.5 ? 9 : 9/'
pixel_mutation blend-factor metal/Painter.swift 's/destinationRGBBlendFactor = lighter \? \.one : \.oneMinusSourceAlpha/destinationRGBBlendFactor = .oneMinusSourceAlpha/'
pixel_mutation soft-ribbon-falloff metal/Painter.metal 's/exp\(-uv\.y \* uv\.y \* 3\.0\)/exp(-uv.y * uv.y * 2.0)/'
pixel_mutation sharp-ribbon-edge metal/Painter.metal 's/max\(fwidth\(uv\.y\), 0\.05\)/max(fwidth(uv.y), 0.3)/'
pixel_mutation radial-falloff metal/Painter.metal 's/pow\(max\(0\.0, 1\.0 - r\), 2\.0\)/pow(max(0.0, 1.0 - r), 1.5)/'
pixel_mutation uplight-falloff metal/Painter.metal 's/pow\(clamp\(uv\.y, 0\.0, 1\.0\), 1\.7\)/pow(clamp(uv.y, 0.0, 1.0), 1.2)/'
pixel_mutation circle-edge metal/Painter.metal 's/smoothstep\(1\.0 - fwidth\(r\), 1\.0, r\)/smoothstep(1.0 - 4.0 * fwidth(r), 1.0, r)/'
pixel_mutation sprite-texture metal/Painter.metal 's/c \*= art\.sample\(s, uv\);/c *= art.sample(s, uv * 0.9);/'
# subtle ones, below what PSNR and the share see: they set the contribution limits (metal-s3-r-REPORT.md)
pixel_mutation alpha-0.95 metal/Painter.metal 's/  return c;\n\}/  c.a *= 0.95;\n  return c;\n}/'
pixel_mutation soft-falloff-2.7 metal/Painter.metal 's/exp\(-uv\.y \* uv\.y \* 3\.0\)/exp(-uv.y * uv.y * 2.7)/'
pixel_mutation circle-edge-2x metal/Painter.metal 's/smoothstep\(1\.0 - fwidth\(r\), 1\.0, r\)/smoothstep(1.0 - 2.0 * fwidth(r), 1.0, r)/'
finish
