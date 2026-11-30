#!/bin/sh
# S1 checks that run without installing the saver: the build, the shaders, the renderer on a CAMetalLayer no window shows,
# the real bundle in a stand-in host, the diagnostics reaching a private hub-viz. It touches nothing outside viz/build and
# a temp directory: no install, no real defaults, no real server (its port comes from the worktree slot).
# Usage: viz/saver/tests/s1-offscreen.sh [--keep]. --keep leaves the temp directory and prints its path.
set -u
cd "$(dirname "$0")/../.." || exit 2
out=$(mktemp -d "${TMPDIR:-/tmp}/s1-offscreen.XXXXXX") || exit 2
port=$((18800 + ${AGENT_HUB_SLOT:-0}))
server=http://127.0.0.1:$port
bundle=build/DelamainLive.saver
fails=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; fails=$((fails + 1)); }

server_pid=""
cleanup() {
  [ -n "$server_pid" ] && kill "$server_pid" 2>/dev/null
  if [ "${1:-}" = "--keep" ]; then echo "kept: $out"; else rm -rf "$out"; fi
}
trap 'cleanup' INT TERM

echo "== build"
if ./build.sh > "$out/build.log" 2>&1; then pass "build.sh"; else fail "build.sh"; tail -30 "$out/build.log"; cleanup; exit 1; fi
if grep -q "warning: " "$out/build.log" && grep "warning: " "$out/build.log" | grep -q "saver/metal/"; then
  fail "no compiler warnings in saver/metal"; grep "warning: " "$out/build.log" | grep "saver/metal/" | head
else pass "no compiler warnings in saver/metal"; fi
file "$bundle/Contents/MacOS/DelamainLive" | grep -q "bundle" && pass "binary is a loadable bundle (MH_BUNDLE)" || fail "binary is a loadable bundle (MH_BUNDLE)"
[ "$(plutil -extract NSPrincipalClass raw "$bundle/Contents/Info.plist")" = DelamainLiveView ] && pass "NSPrincipalClass is DelamainLiveView" || fail "NSPrincipalClass is DelamainLiveView"
[ -f "$bundle/Contents/Resources/Common.metal" ] && [ -f "$bundle/Contents/Resources/Probe.metal" ] && pass "shaders are in the bundle" || fail "shaders are in the bundle"
codesign -v "$bundle" 2>/dev/null && pass "bundle is signed" || fail "bundle is signed"

echo "== unit and offscreen rendering"
flags="-O -swift-version 5 -parse-as-library -target $(uname -m)-apple-macos13"
frameworks="-framework ScreenSaver -framework QuartzCore -framework AppKit -framework CoreImage -framework IOKit -framework Metal"
# shellcheck disable=SC2086
if swiftc $flags -module-name DelamainLive $frameworks saver/*.swift saver/metal/*.swift saver/tests/s1-offscreen.swift -o "$out/s1-offscreen" > "$out/h1.log" 2>&1; then
  "$out/s1-offscreen" saver/metal "$out"
  [ $? -eq 0 ] || fails=$((fails + 1))
else fail "compile s1-offscreen"; tail -20 "$out/h1.log"; fi

echo "== the real bundle in a stand-in host"
# shellcheck disable=SC2086
swiftc -O -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos13" -framework ScreenSaver -framework AppKit -framework QuartzCore \
  saver/tests/s1-hostsim.swift -o "$out/s1-hostsim" > "$out/h2.log" 2>&1 || { fail "compile s1-hostsim"; tail -20 "$out/h2.log"; }

if lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1; then
  fail "port $port is free"; cleanup; exit 1
fi
mkdir -p "$out/hub"
AGENT_HUB_HOME="$out/hub" build/hub-viz -addr "127.0.0.1:$port" -v > "$out/server.log" 2>&1 &
server_pid=$!
sleep 1

scenario() { # name seconds after-stop args...
  name=$1; seconds=$2; after=$3; shift 3
  before=$(wc -l < "$out/server.log")
  "$out/s1-hostsim" "$bundle" "$seconds" "$after" -server "$server" "$@" > "$out/$name.out" 2> "$out/$name.err"
  code=$?
  tail -n +$((before + 1)) "$out/server.log" > "$out/$name.server"
  return $code
}
kv() { sed -n "s/^$2=//p" "$out/$1.out" | head -1; }
yes='<true/>'
is() { [ "$2" = "$3" ] && pass "$1" || fail "$1 (got '$2', want '$3')"; }
quiet_after_stop() { # scenario
  n=$(awk -v t="$(kv "$1" stop_time)" '$2 > t && /saver=/' "$out/$1.server" | wc -l | tr -d ' ')
  is "$1: no pings after the stop" "$n" 0
}

if scenario legacy-default 3 7 -renderer legacy; then pass "renderer=legacy: runs"; else fail "renderer=legacy: runs (exit $?)"; tail -5 "$out/legacy-default.err"; fi
is "the host finds DelamainLiveView by its ObjC name" "$(kv legacy-default principal)" DelamainLiveView
is "renderer=legacy: no Metal layer" "$(kv legacy-default metal_layer)" false
is "renderer=legacy: the old saver is the child view" "$(kv legacy-default legacy_child)" DelamainLegacySaverView
is "renderer=legacy: the child fills the view" "$(kv legacy-default child_fills_view)" true
quiet_after_stop legacy-default

# a boundary of the 15 s dump clock falls inside any 17 s run
if scenario metal 17 7 -renderer metal -diagnostics "$yes" -ignoreOcclusion "$yes"; then pass "renderer=metal: runs"; else fail "renderer=metal: runs (exit $?)"; tail -5 "$out/metal.err"; fi
is "renderer=metal: a CAMetalLayer is installed" "$(kv metal metal_layer)" true
is "renderer=metal: presentsWithTransaction" "$(kv metal presentsWithTransaction)" true
is "renderer=metal: no legacy child" "$(kv metal legacy_child)" ""
is "renderer=metal: drawable at backing size" "$(kv metal drawable)" 3456x2234
grep -q 'saver=metal&renderer=metal' "$out/metal.server" && pass "renderer=metal: diagnostics reach hub-viz -v" || fail "renderer=metal: diagnostics reach hub-viz -v"
first=$(grep 'saver=metal&renderer=metal&fps' "$out/metal.server" | head -1)
last=$(grep 'saver=metal&renderer=metal&fps' "$out/metal.server" | tail -1)
echo "INFO first ping: $first"
echo "INFO last ping: $last"
echo "INFO process CPU while drawing: $(kv metal cpu_percent) % of one core; after the stop: $(kv metal cpu_percent_after_stop) %"
for key in fps cpu_ms enc_ms gpu_ms verts views views_visible drawable occl drawable_wait_p95 drawable_wait_max time frames perview; do
  case "$last" in *"$key="*) pass "ping has $key";; *) fail "ping has $key";; esac
done
t=$(printf '%s' "$first" | sed -n 's/.*&time=\([0-9.]*\).*/\1/p')
[ -n "$t" ] && [ "${t%%.*}" -lt 10 ] && pass "the first ping's shader time is below 10 s" || fail "the first ping's shader time is below 10 s (got '$t')"
fps=$(printf '%s' "$last" | sed -n 's/.*&fps=\([0-9.]*\).*/\1/p')
case "$fps" in 29.*|30.*|31.*) pass "the frame clock runs at 30 Hz, not doubled by two drivers ($fps)";; *) fail "the frame clock runs at 30 Hz, not doubled by two drivers ($fps)";; esac
quiet_after_stop metal
python3 - "$out/metal.server" <<'PY' && pass "the scheduled dump shows the counter it reports" || fail "the scheduled dump shows the counter it reports"
import os, re, sys, urllib.parse
from PIL import Image
lines = [l for l in open(sys.argv[1], encoding='utf8') if 'frame=written' in l]
if not lines: print('no dump ping'); sys.exit(1)
q = lines[-1]
path = urllib.parse.unquote(re.search(r'path=([^& ]+)', q).group(1))
counter = int(re.search(r'counter=(\d+)', q).group(1))
im = Image.open(path).convert('RGB'); W, H = im.size
unit = min(W * 0.66 / 9.75, H * 0.26 / 2); ox, oy = W / 2 - 4.875 * unit, H / 2 - unit
samples = [(1, .5, .09), (2, .91, .55), (4, .91, 1.45), (8, .5, 1.91), (16, .09, 1.45), (32, .09, .55), (64, .5, 1.)]
SEG = [0x3f, 0x06, 0x5b, 0x4f, 0x66, 0x6d, 0x7d, 0x07, 0x7f, 0x6f]
shown = ''
for slot in range(8):
    bits = 0
    for bit, x, y in samples:
        r, g, b = im.getpixel((int(ox + (slot * 1.25 + x) * unit), int(oy + y * unit)))
        if r > 200 and g > 170: bits |= bit
    shown += str(SEG.index(bits)) if bits in SEG else '?'
print('INFO dump', W, H, 'digits', shown, 'reported', counter)
os.remove(path)   # NSTemporaryDirectory ignores TMPDIR, so the dump lands in the real per-user temp directory
sys.exit(0 if shown == '%08d' % counter else 1)
PY

# the window is off every screen, so without ignoreOcclusion the view is hidden: it must not ask for drawables
# -ignoreOcclusion is set explicitly: the argument domain wins over a value left in the owner's dev.delamain.saver suite
if scenario hidden 7 0 -renderer metal -diagnostics "$yes" -ignoreOcclusion '<false/>'; then pass "hidden view: runs"; else fail "hidden view: runs (exit $?)"; tail -5 "$out/hidden.err"; fi
is "hidden view: the window really reports hidden" "$(kv hidden occlusion_visible)" false
h=$(grep 'saver=metal&renderer=metal&fps' "$out/hidden.server" | tail -1)
case "$h" in *"views_visible=0"*"frames=0"*) pass "hidden view: no frames drawn";; *) fail "hidden view: no frames drawn: $h";; esac

if scenario broken 4 0 -renderer metal -diagnostics "$yes" -testBreakShader "$yes"; then pass "testBreakShader: runs"; else fail "testBreakShader: runs (exit $?)"; tail -5 "$out/broken.err"; fi
is "testBreakShader: no Metal layer" "$(kv broken metal_layer)" false
is "testBreakShader: the old saver took over" "$(kv broken legacy_child)" DelamainLegacySaverView
grep -q 'renderer=legacy&fallback=' "$out/broken.server" && pass "testBreakShader: the fallback is reported" || fail "testBreakShader: the fallback is reported"
grep -q 'saver=native' "$out/broken.server" && pass "testBreakShader: the old saver is polling" || fail "testBreakShader: the old saver is polling"

kill "$server_pid" 2>/dev/null
wait "$server_pid" 2>/dev/null
server_pid=""

echo
if [ "$fails" -eq 0 ]; then echo "S1 OFFSCREEN: ALL PASS"; else echo "S1 OFFSCREEN: $fails FAILED"; fi
cleanup "${1:-}"
[ "$fails" -eq 0 ]
