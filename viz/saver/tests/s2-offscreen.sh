#!/bin/sh
# S2 checks that run without installing the saver (METAL-PORT.md, section 4.2 S2): the bake check on the built bundle,
# the six static views rendered by metal-frame against the WebGL reference (section 5.3 static thresholds), the GPU time
# per frame at 3456x2234, and the real bundle in the stand-in host with scene=static. Touches nothing outside viz/build
# and a temp directory: no install, no real defaults, a private hub-viz on a port from the worktree slot.
# Usage: viz/saver/tests/s2-offscreen.sh [--keep] [--ref <dir>] [--shots <dir>]
# Exit: 0 all checks ran and passed, 1 a check failed, 3 incomplete (a check did not run), 2 bad arguments.
#   --ref <dir>   WebGL reference PNGs from s2-capture-ref.cjs; without it they are captured when Playwright is found
#                 (NODE_PATH, or the Codex runtime path of viz/tests/gl/README.md), otherwise the comparison is NOT RUN.
#   --shots <dir> copy the renders, heatmaps, compare.json and the contact sheet there.
set -u
cd "$(dirname "$0")/../.." || exit 2
keep=""; ref=""; shots=""
while [ $# -gt 0 ]; do
  case "$1" in --keep) keep=1;; --ref) ref=$2; shift;; --shots) shots=$2; shift;; *) echo "unknown argument $1"; exit 2;; esac
  shift
done
out=$(mktemp -d "${TMPDIR:-/tmp}/s2-offscreen.XXXXXX") || exit 2
port=$((18900 + ${AGENT_HUB_SLOT:-0}))
server=http://127.0.0.1:$port
bundle=build/DelamainLive.saver
res=$bundle/Contents/Resources
fails=0; notrun=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; fails=$((fails + 1)); }
skip() { echo "NOT RUN $1"; notrun=$((notrun + 1)); }
server_pid=""
cleanup() {
  [ -n "$server_pid" ] && kill "$server_pid" 2>/dev/null
  if [ -n "$keep" ]; then echo "kept: $out"; else rm -rf "$out"; fi
}
trap 'cleanup' INT TERM

echo "== build and bundle"
if ./build.sh > "$out/build.log" 2>&1; then pass "build.sh"; else fail "build.sh"; tail -30 "$out/build.log"; cleanup; exit 1; fi
for f in city.bin sim.json Common.metal Static.metal holo.png ad-wide-split.png ad-wide-bars.png ad-wide-circle.png ad-wide-wave.png \
         ad-tall-circle.png ad-tall-split.png ad-tall-chevrons.png ad-tall-disc-block.png; do
  [ -s "$res/$f" ] || { fail "bundle has $f"; continue; }
done
[ "$fails" -eq 0 ] && pass "bundle has city.bin, sim.json, Static.metal and the art"
if node saver/tests/s2-bake-check.mjs --dir "$res" > "$out/bake-check.log" 2>&1; then pass "s2-bake-check on the bundle ($(tail -1 "$out/bake-check.log"))"
else fail "s2-bake-check on the bundle"; grep FAIL "$out/bake-check.log"; fi
grep '^WARN' "$out/bake-check.log"   # shader drift (Static.metal behind main.js or hologram.js) warns, it does not fail
if grep "warning: " "$out/build.log" | grep -q "saver/metal/"; then fail "no compiler warnings in saver/metal"; else pass "no compiler warnings in saver/metal"; fi

echo "== metal-frame: the six views and the GPU time"
flags="-O -swift-version 5 -parse-as-library -target $(uname -m)-apple-macos13"
frameworks="-framework ScreenSaver -framework QuartzCore -framework AppKit -framework CoreImage -framework IOKit -framework Metal -framework Accelerate"
# shellcheck disable=SC2086
if swiftc $flags -module-name DelamainLive $frameworks saver/*.swift saver/metal/*.swift saver/tests/metal-frame.swift -o "$out/metal-frame" > "$out/mf.log" 2>&1; then
  pass "compile metal-frame"
else fail "compile metal-frame"; tail -20 "$out/mf.log"; fi
if "$out/metal-frame" "$res" "$out/metal" > "$out/render.log" 2>&1 && [ "$(ls "$out/metal"/*.png 2>/dev/null | wc -l | tr -d ' ')" = 6 ]; then
  pass "metal-frame renders home, plaza, towers at T=1000 and 5300 from the bundle"; echo "INFO $(head -1 "$out/render.log")"
else fail "metal-frame renders the six views"; tail -5 "$out/render.log"; fi
sim_ms=$(sed -n 's/.*sim.json \([0-9]*\) ms.*/\1/p' "$out/render.log")
[ -n "$sim_ms" ] && [ "$sim_ms" -le 300 ] && pass "sim.json decodes in $sim_ms ms (<= 300)" || fail "sim.json decodes in <= 300 ms (got '$sim_ms')"
"$out/metal-frame" "$res" "$out/bench" --views home --times 1000 --bench 120 > "$out/bench.log" 2>&1
b=$(grep '^bench' "$out/bench.log"); echo "INFO $b"
median=$(printf '%s' "$b" | sed -n 's/.*median \([0-9.]*\).*/\1/p')
[ -n "$median" ] && awk -v m="$median" 'BEGIN{exit !(m <= 6)}' && pass "GPU per frame at 3456x2234 within 6 ms (median $median)" || fail "GPU per frame within 6 ms (got '$median')"

echo "== parity with WebGL (section 5.3, static)"
if [ -z "$ref" ]; then
  pw=${NODE_PATH:-$HOME/.cache/codex-runtimes/codex-primary-runtime/dependencies/node/node_modules}
  if [ -d "$pw/playwright" ] && [ -x "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" ]; then
    if NODE_PATH=$pw node saver/tests/s2-capture-ref.cjs "$out/ref" > "$out/ref.log" 2>&1; then ref=$out/ref; pass "WebGL reference captured"
    else fail "WebGL reference captured"; tail -5 "$out/ref.log"; fi
  else skip "WebGL reference: no Playwright at $pw or no Chrome"; fi
fi
if [ -n "$ref" ]; then
  if python3 saver/tests/compare.py "$ref" "$out/metal" "$out/compare" --kind static --sheet "$out/compare/sheet.png" > "$out/compare.log" 2>&1; then
    pass "all six views pass the static thresholds"
  else fail "all six views pass the static thresholds"; fi
  grep -E '^(PASS|FAIL) ' "$out/compare.log" | sed 's/^/  /'
fi

echo "== the bundle in a stand-in host, scene=static"
# shellcheck disable=SC2086
swiftc $flags -framework ScreenSaver -framework AppKit -framework QuartzCore saver/tests/s1-hostsim.swift -o "$out/hostsim" > "$out/h.log" 2>&1 \
  || { fail "compile s1-hostsim"; tail -20 "$out/h.log"; }
if lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1; then fail "port $port is free"; cleanup; exit 1; fi
mkdir -p "$out/hub"
AGENT_HUB_HOME="$out/hub" build/hub-viz -addr "127.0.0.1:$port" -v > "$out/server.log" 2>&1 &
server_pid=$!
sleep 1
scenario() { # name bundle seconds after-stop args...
  name=$1; b=$2; seconds=$3; after=$4; shift 4
  before=$(wc -l < "$out/server.log")
  "$out/hostsim" "$b" "$seconds" "$after" -server "$server" "$@" > "$out/$name.out" 2> "$out/$name.err"
  code=$?
  tail -n +$((before + 1)) "$out/server.log" > "$out/$name.server"
  return $code
}
kv() { sed -n "s/^$2=//p" "$out/$1.out" | head -1; }
yes='<true/>'
# a boundary of the 15 s dump clock falls inside any 17 s run
if scenario static "$bundle" 17 3 -renderer metal -diagnostics "$yes" -ignoreOcclusion "$yes" -scene static; then pass "scene=static: runs"
else fail "scene=static: runs (exit $?)"; tail -5 "$out/static.err"; fi
[ "$(kv static metal_layer)" = true ] && pass "scene=static: a CAMetalLayer, no fallback" || fail "scene=static: a CAMetalLayer, no fallback"
last=$(grep 'saver=metal&renderer=metal&fps' "$out/static.server" | tail -1)
echo "INFO last ping: $last"
case "$last" in *"scene=static"*) pass "scene=static: the ping reports scene=static";; *) fail "scene=static: the ping reports scene=static";; esac
fps=$(printf '%s' "$last" | sed -n 's/.*&fps=\([0-9.]*\).*/\1/p')
case "$fps" in 29.*|30.*|31.*) pass "scene=static: 30 frames a second ($fps)";; *) fail "scene=static: 30 frames a second ($fps)";; esac
echo "INFO process CPU while drawing: $(kv static cpu_percent) % of one core"
# the host's dump against metal-frame at the dump's own moment (time= of its ping): the same frame but for the overlay plate
dumpline=$(grep 'frame=written' "$out/static.server" | tail -1)
dump=$(printf '%s' "$dumpline" | sed -n 's/.*frame=written&path=\([^& ]*\).*/\1/p' | python3 -c 'import sys, urllib.parse; print(urllib.parse.unquote(sys.stdin.read().strip()))')
dump_ms=$(printf '%s' "$dumpline" | sed -n 's/.*&time=\([0-9.]*\).*/\1/p' | awk '{ if ($1 != "") printf "%.3f", $1 * 1000 }')
if [ -z "$dump" ] || [ -z "$dump_ms" ]; then fail "scene=static: a dump ping with path and time ($dumpline)"
elif ! "$out/metal-frame" "$res" "$out/hostframe" --views home --times "$dump_ms" > "$out/hostframe.log" 2>&1; then
  fail "scene=static: metal-frame renders the dump's moment ($dump_ms ms)"; tail -3 "$out/hostframe.log"
else
  python3 - "$dump" "$out/hostframe"/home-*.png "$dump_ms" <<'PY' && pass "scene=static: the host's dump is metal-frame's home at the same time (>= 40 dB)" || fail "scene=static: the host's dump is metal-frame's home at the same time (>= 40 dB)"
import os, sys
import numpy as np
from PIL import Image
dump = np.asarray(Image.open(sys.argv[1]).convert('RGB'), dtype=np.float64); os.remove(sys.argv[1])
home = np.asarray(Image.open(sys.argv[2]).convert('RGB'), dtype=np.float64)
if dump.shape != home.shape: print('size', dump.shape, home.shape); sys.exit(1)
mask = np.ones(dump.shape[:2], bool); mask[:160, :900] = False   # the overlay's plate in the top-left corner
mse = ((dump - home) ** 2)[mask].mean(); psnr = float('inf') if mse == 0 else 10 * np.log10(255 ** 2 / mse)
print(f'INFO host dump vs metal-frame home at {sys.argv[3]} ms: PSNR {psnr:.2f} dB outside the plate')
sys.exit(0 if psnr >= 40 else 1)
PY
fi
if scenario card "$bundle" 4 0 -renderer metal -diagnostics "$yes" -ignoreOcclusion "$yes"; then pass "no scene key: runs"; else fail "no scene key: runs"; fi
grep 'saver=metal&renderer=metal&fps' "$out/card.server" | tail -1 | grep -q 'scene=card' && pass "no scene key: the S1 test card, as before" || fail "no scene key: the S1 test card, as before"
# no city.bin: the Metal path refuses the static scene and the old saver takes over (section 3.9)
cp -R "$bundle" "$out/nocity.saver" && rm "$out/nocity.saver/Contents/Resources/city.bin" && codesign -s - --force "$out/nocity.saver" 2>/dev/null
if scenario nocity "$out/nocity.saver" 4 0 -renderer metal -diagnostics "$yes" -scene static; then pass "no city.bin: runs"; else fail "no city.bin: runs"; fi
[ "$(kv nocity legacy_child)" = DelamainLegacySaverView ] && grep -q 'renderer=legacy&fallback=' "$out/nocity.server" \
  && pass "no city.bin: legacy fallback, reported" || fail "no city.bin: legacy fallback, reported"

kill "$server_pid" 2>/dev/null; wait "$server_pid" 2>/dev/null; server_pid=""

if [ -n "$shots" ]; then
  mkdir -p "$shots/metal" "$shots/ref" "$shots/compare"
  cp "$out/metal"/*.png "$shots/metal/" 2>/dev/null
  [ -n "$ref" ] && cp "$ref"/*.png "$shots/ref/" 2>/dev/null && cp "$out/compare"/* "$shots/compare/" 2>/dev/null
  cp "$out"/*.log "$shots/" 2>/dev/null
  echo "INFO evidence copied to $shots"
fi
echo
# exit 0 only when every check ran and passed; 1 on a failure; 3 when nothing failed but a check did not run (no Chrome
# or Playwright: the WebGL comparison, the point of S2, is missing, so the run is not a pass)
if [ "$fails" -gt 0 ]; then echo "S2 OFFSCREEN: $fails FAILED ($notrun not run)"; code=1
elif [ "$notrun" -gt 0 ]; then echo "S2 OFFSCREEN: INCOMPLETE ($notrun not run)"; code=3
else echo "S2 OFFSCREEN: ALL PASS"; code=0; fi
cleanup
exit $code
