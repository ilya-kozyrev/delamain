#!/bin/sh
# S7 checks without a host or a server (METAL-PORT.md, section 4.2 S7): the build; the parity of Celebrations.swift and
# DistrictWork.swift with the page's own modules (s7-parity.mjs, plus each mutation of the port failing); the frozen frame
# of a working district at levels 0-3, WebGL (s7-capture-ref.cjs) vs Metal (s7-frame.swift): compare.py --kind live on
# the district's crop plus the work layer check (s7-work-check.py), and the shader mutations it must catch.
# Usage: viz/saver/tests/s7-offscreen.sh [shots dir] [--ref <dir>]. --ref holds earlier references as <dir>/<frame>/work-L*.png.
# Exit 0 all pass, 1 a failure, 3 the frames not run (no Playwright and no --ref).
set -u
cd "$(dirname "$0")/../.." || exit 2
shots="" ref=""
while [ $# -gt 0 ]; do
  case "$1" in --ref) ref=$2; shift;; -*) echo "unknown argument $1"; exit 2;; *) shots=$1;; esac
  shift
done
tmp=$(mktemp -d "${TMPDIR:-/tmp}/s7-offscreen.XXXXXX") || exit 2
trap 'rm -rf "$tmp"' EXIT
fails=0; notrun=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; fails=$((fails + 1)); }
skip() { echo "NOT RUN $1"; notrun=$((notrun + 1)); }
flags="-O -swift-version 5 -parse-as-library -target $(uname -m)-apple-macos13 -module-name DelamainLive"
frameworks="-framework ScreenSaver -framework QuartzCore -framework AppKit -framework CoreImage -framework IOKit -framework Metal"
res=build/DelamainLive.saver/Contents/Resources
# The frozen frames, 5300 ms, levels 0-3, closest zoom: name | view | project | check flags. raft-ceo-workspace (main plot ground
# 761.9, 317.5; review-metal-s7, section 3); in it level 3 adds no visible pixel over level 2 (the added windows are hidden),
# so project-estimator (1068.2, 329.6), where every level adds thousands, also checks the steps L2-L1 and L3-L2.
T=5300
FRAMES="raft|6,661,241|/fixture/raft-ceo-workspace|
estimator|6,968,245|/fixture/project-estimator|--steps"

echo "== build"
if ./build.sh > "$tmp/build.log" 2>&1; then pass "build.sh"; else fail "build.sh"; tail -30 "$tmp/build.log"; fi
if grep "warning: " "$tmp/build.log" | grep -q "saver/"; then fail "no compiler warnings in saver/"; grep "warning: " "$tmp/build.log" | head; else pass "no compiler warnings in saver/"; fi

echo "== parity with the page (node vm)"
# shellcheck disable=SC2086
swiftc $flags $frameworks saver/*.swift saver/metal/*.swift saver/tests/s7-dump.swift -o "$tmp/s7-dump" > "$tmp/dump.log" 2>&1 || { fail "compile s7-dump"; tail -20 "$tmp/dump.log"; }
if node saver/tests/s7-parity.mjs --bin "$tmp/s7-dump" > "$tmp/parity.log" 2>&1; then pass "s7-parity: $(grep -c '^PASS' "$tmp/parity.log") checks"
else fail "s7-parity"; grep -v '^PASS' "$tmp/parity.log" | head -20; fi

echo "== mutations of the port: a copy of saver/ with one line changed must fail the parity"
# name | file under saver/ | perl substitution
mutate() {
  rm -rf "$tmp/m"; mkdir -p "$tmp/m"; cp -R saver "$tmp/m/saver"
  perl -0pi -e "$3" "$tmp/m/saver/$2"
  if cmp -s "saver/$2" "$tmp/m/saver/$2"; then fail "mutation=$1 applies to saver/$2"; return; fi
  # shellcheck disable=SC2086
  (cd "$tmp/m" && swiftc $flags $frameworks saver/*.swift saver/metal/*.swift saver/tests/s7-dump.swift -o s7-dump) > "$tmp/m.log" 2>&1 \
    || { fail "mutation=$1 compiles"; tail -5 "$tmp/m.log"; return; }
  if node saver/tests/s7-parity.mjs --bin "$tmp/m/s7-dump" > "$tmp/mutation-$1.log" 2>&1; then
    fail "mutation=$1 is caught"; else pass "mutation=$1 is caught: $(grep -m1 '^FAIL' "$tmp/mutation-$1.log" | cut -c1-140)"; fi
}
mutate min-burst-gap metal/Celebrations.swift 's/minBurstGap = 340\.0/minBurstGap = 341.0/'
mutate pass-gain metal/Celebrations.swift 's/\(1200, 0\.8\)/(1200, 0.81)/'
mutate peony-count metal/Celebrations.swift 's/"peony": Recipe\(n: 46,/"peony": Recipe(n: 47,/'
mutate budget metal/Celebrations.swift 's/particleBudget = 1500/particleBudget = 1400/'
mutate work-share metal/DistrictWork.swift 's/static let share = \[0, 0\.14, 0\.32, 0\.58\]/static let share = [0, 0.14, 0.32, 0.59]/'
mutate work-level metal/DistrictWork.swift 's/return Int\(max\(0, min\(3, /return Int(max(0, min(2, /'
mutate ads-ignored metal/DistrictWork.swift 's/(func covered\(_ p: SIMD2<Double>\) -> Bool \{)/$1 return false;/'

echo "== frozen frames: a working district at levels 0-3, WebGL vs Metal"
# shellcheck disable=SC2086
if ! swiftc $flags $frameworks saver/*.swift saver/metal/*.swift saver/tests/s7-frame.swift -o "$tmp/s7-frame" > "$tmp/frame.log" 2>&1; then
  fail "compile s7-frame"; tail -20 "$tmp/frame.log"; FRAMES=""
fi
pw=${NODE_PATH:-$HOME/.cache/codex-runtimes/codex-primary-runtime/dependencies/node/node_modules}
refs=""
for f in $FRAMES; do
  name=${f%%|*}; rest=${f#*|}; view=${rest%%|*}; rest=${rest#*|}; project=${rest%%|*}; flags7=${rest#*|}
  echo "-- $name: $project, view $view"
  if [ -n "$ref" ]; then r=$ref/$name
  elif [ -d "$pw/playwright" ]; then
    r=$tmp/ref/$name
    if NODE_PATH=$pw node saver/tests/s7-capture-ref.cjs "$r" "$view" "$T" "$project" > "$tmp/ref-$name.log" 2>&1; then pass "$name: WebGL reference captured"
    else fail "$name: WebGL reference captured"; tail -10 "$tmp/ref-$name.log"; continue; fi
  else skip "$name: WebGL reference: no Playwright (set NODE_PATH or pass --ref)"; continue; fi
  if ! "$tmp/s7-frame" "$res" saver/tests/fixtures/city.json "$tmp/metal/$name" "$view" "$T" "$project" > "$tmp/metal-$name.log" 2>&1; then
    fail "$name: Metal frames rendered"; tail -10 "$tmp/metal-$name.log"; continue; fi
  refs="$refs $name"
  # shellcheck disable=SC2086
  if python3 saver/tests/s7-work-check.py "$r" "$tmp/metal/$name" "$tmp/crop/$name" $flags7 > "$tmp/work-$name.log" 2>&1; then pass "$name: work layer (s7-work-check${flags7:+ $flags7})"
  else fail "$name: work layer (s7-work-check${flags7:+ $flags7})"; fi
  sed 's/^/  /' "$tmp/work-$name.log"
  if python3 saver/tests/compare.py "$tmp/crop/$name/ref" "$tmp/crop/$name/metal" "$tmp/compare/$name" --kind live --sheet "$tmp/compare/$name/sheet.png" > "$tmp/compare-$name.log" 2>&1; then
    pass "$name: district crop, live thresholds: $(tail -1 "$tmp/compare-$name.log")"; else fail "$name: district crop, live thresholds"; fi
  grep -E '^(PASS|FAIL) ' "$tmp/compare-$name.log" | sed 's/^/  /'
  if [ -n "$shots" ]; then
    mkdir -p "$shots/$name"; rm -rf "$shots/$name/ref" "$shots/$name/metal" "$shots/$name/crop"
    cp -R "$r" "$shots/$name/ref"; cp -R "$tmp/metal/$name" "$shots/$name/metal"; cp -R "$tmp/crop/$name" "$shots/$name/crop"
    cp "$tmp/compare/$name/sheet.png" "$shots/$name/sheet.png" 2>/dev/null; cp "$tmp/work-$name.log" "$tmp/compare-$name.log" "$shots/$name/"
  fi
done

if [ -n "$refs" ]; then
  echo "== render mutations: Static.metal in a copy of the resources, a Swift file in a copy of saver/; a frame's work check must fail"
  framemut() {
    rm -rf "$tmp/res" "$tmp/m" "$tmp/mut"; bin=$tmp/s7-frame mres=$res
    case "$2" in
      *.metal) cp -R "$res" "$tmp/res"; mres=$tmp/res; orig=saver/metal/$2; copy=$tmp/res/$2;;
      *) mkdir -p "$tmp/m"; cp -R saver "$tmp/m/saver"; bin=$tmp/m/s7-frame; orig=saver/metal/$2; copy=$tmp/m/saver/metal/$2;;
    esac
    perl -0pi -e "$3" "$copy"
    if cmp -s "$orig" "$copy"; then fail "mutation=$1 applies to $2"; return; fi
    # shellcheck disable=SC2086
    [ "$bin" = "$tmp/s7-frame" ] || (cd "$tmp/m" && swiftc $flags $frameworks saver/*.swift saver/metal/*.swift saver/tests/s7-frame.swift -o s7-frame) > "$tmp/m.log" 2>&1 \
      || { fail "mutation=$1 compiles"; return; }
    caught=""
    for f in $FRAMES; do
      name=${f%%|*}; rest=${f#*|}; view=${rest%%|*}; rest=${rest#*|}; project=${rest%%|*}; flags7=${rest#*|}
      case " $refs " in *" $name "*) ;; *) continue;; esac
      if [ -n "$ref" ]; then r=$ref/$name; else r=$tmp/ref/$name; fi
      "$bin" "$mres" saver/tests/fixtures/city.json "$tmp/mut/$name" "$view" "$T" "$project" > /dev/null 2>&1 || { fail "mutation=$1 renders"; return; }
      # shellcheck disable=SC2086
      python3 saver/tests/s7-work-check.py "$r" "$tmp/mut/$name" "$tmp/mutcrop/$name" $flags7 > "$tmp/mutation-$1-$name.log" 2>&1 \
        || caught="$caught $name: $(grep -m1 '^FAIL' "$tmp/mutation-$1-$name.log" | sed 's/^FAIL work layer //' | cut -c1-150);"
    done
    if [ -n "$caught" ]; then pass "mutation=$1 is caught:$caught"; else fail "mutation=$1 is caught"; fi
  }
  framemut halo-x0.5 Static.metal 's/in\.col \* 0\.2 \* exp/in.col * 0.1 * exp/'
  framemut halo-x0.85 Static.metal 's/in\.col \* 0\.2 \* exp/in.col * 0.17 * exp/'
  framemut halo-x1.10 Static.metal 's/in\.col \* 0\.2 \* exp/in.col * 0.22 * exp/'
  framemut halo-grey Static.metal 's/in\.col \* 0\.2 \* exp/float3((in.col.r + in.col.g + in.col.b) \/ 3.0) * 0.2 * exp/'
  framemut halo-size Static.metal 's/(work_halo_vs.*?const float size = )5\.0;/${1}3.0;/s'
  framemut no-work-windows StaticScene.swift 's/\n        workWindows\(e, target, frame: frame, ring: ring\)\n/\n/'
  framemut no-halo StaticScene.swift 's/guard target == \.main else \{ return \}/return/'
  framemut level-cap-2 DistrictWork.swift 's/return Int\(max\(0, min\(3, /return Int(max(0, min(2, /'
fi

echo
if [ "$fails" -gt 0 ]; then echo "S7 OFFSCREEN: $fails FAILED"; exit 1; fi
if [ "$notrun" -gt 0 ]; then echo "S7 OFFSCREEN: INCOMPLETE ($notrun not run)"; exit 3; fi
echo "S7 OFFSCREEN: ALL PASS"
