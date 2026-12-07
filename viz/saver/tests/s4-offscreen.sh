#!/bin/sh
# S4 checks without a host or a server: the build, the parity of LiveState / windows / camera with the page's own code
# (s4-state-parity.mjs, plus each perturbation and each mutation of the port failing), and the HUD over the S1 test card through the S1 dump path.
# Usage: viz/saver/tests/s4-offscreen.sh [dump dir]. The HUD dumps go to the dump dir (default: a temp directory).
set -u
cd "$(dirname "$0")/../.." || exit 2
tmp=$(mktemp -d "${TMPDIR:-/tmp}/s4-offscreen.XXXXXX") || exit 2
shots=${1:-$tmp}
mkdir -p "$shots"
fails=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; fails=$((fails + 1)); }

echo "== build"
if ./build.sh > "$tmp/build.log" 2>&1; then pass "build.sh"; else fail "build.sh"; tail -30 "$tmp/build.log"; fi
if grep "warning: " "$tmp/build.log" | grep -q "saver/"; then fail "no compiler warnings in saver/"; grep "warning: " "$tmp/build.log" | head; else pass "no compiler warnings in saver/"; fi

echo "== parity with the page (node vm)"
flags="-O -swift-version 5 -parse-as-library -target $(uname -m)-apple-macos13 -module-name DelamainLive"
frameworks="-framework ScreenSaver -framework QuartzCore -framework AppKit -framework CoreImage -framework IOKit -framework Metal"
# shellcheck disable=SC2086
swiftc $flags $frameworks saver/*.swift saver/metal/*.swift saver/tests/s4-dump.swift -o "$tmp/s4-dump" > "$tmp/dump.log" 2>&1 || { fail "compile s4-dump"; tail -20 "$tmp/dump.log"; }
if node saver/tests/s4-state-parity.mjs --bin "$tmp/s4-dump"; then pass "s4-state-parity"; else fail "s4-state-parity"; fi
for p in state heat windows camera alerts project; do
  if node saver/tests/s4-state-parity.mjs --bin "$tmp/s4-dump" --perturb "$p" > "$tmp/perturb-$p.log" 2>&1; then
    fail "perturb=$p is caught"; else pass "perturb=$p is caught: $(grep -m1 '^FAIL' "$tmp/perturb-$p.log" | cut -c1-140)"; fi
done

echo "== mutations of the port: a copy of saver/ with one line changed must fail the parity"
# name | file under saver/ | perl substitution
mutate() {
  rm -rf "$tmp/m"; mkdir -p "$tmp/m"; cp -R saver "$tmp/m/saver"
  perl -0pi -e "$3" "$tmp/m/saver/$2"
  if cmp -s "saver/$2" "$tmp/m/saver/$2"; then fail "mutation=$1 applies to saver/$2"; return; fi
  # shellcheck disable=SC2086
  (cd "$tmp/m" && swiftc $flags $frameworks saver/*.swift saver/metal/*.swift saver/tests/s4-dump.swift -o s4-dump) > "$tmp/m.log" 2>&1 \
    || { fail "mutation=$1 compiles"; tail -5 "$tmp/m.log"; return; }
  if node saver/tests/s4-state-parity.mjs --bin "$tmp/m/s4-dump" > "$tmp/mutation-$1.log" 2>&1; then
    fail "mutation=$1 is caught"; else pass "mutation=$1 is caught: $(grep -m1 '^FAIL' "$tmp/mutation-$1.log" | cut -c1-140)"; fi
}
mutate clamp metal/Camera.swift 's/func clamp\(sync: Bool\) \{/func clamp(sync: Bool) { return;/'
mutate restore-none metal/LiveState.swift 's/ && !model\.isSystem\(e\) \{ book\.track/ \&\& false { book.track/'
mutate restore-system metal/LiveState.swift 's/ && !model\.isSystem\(e\) \{ book\.track/ { book.track/'
mutate tower-rate metal/Windows.swift 's/min\(1, 0\.3 \+ heat/min(1, 0.31 + heat/'
mutate tower-gain metal/Windows.swift 's/\* 1\.4\)/* 1.5)/'

echo "== HUD over the S1 card"
# shellcheck disable=SC2086
if swiftc $flags $frameworks saver/*.swift saver/metal/*.swift saver/tests/s4-hud.swift -o "$tmp/s4-hud" > "$tmp/hud.log" 2>&1; then
  if "$tmp/s4-hud" . "$shots"; then pass "s4-hud"; else fail "s4-hud"; fi
else fail "compile s4-hud"; tail -20 "$tmp/hud.log"; fi
# the alert slot dropped (hubSign without the icon's reservation): the alert-slot check must fail
rm -rf "$tmp/m"; mkdir -p "$tmp/m/shots"; cp -R saver "$tmp/m/saver"
perl -0pi -e 's/let icon: CGFloat = live\.alerted\(t\) \? CGFloat\(max\(40, 52 \* k\)\) : 0/let icon: CGFloat = 0/' "$tmp/m/saver/metal/HUD.swift"
if cmp -s saver/metal/HUD.swift "$tmp/m/saver/metal/HUD.swift"; then fail "mutation=no-alert-slot applies to saver/metal/HUD.swift"
else
  # shellcheck disable=SC2086
  if (cd "$tmp/m" && swiftc $flags $frameworks saver/*.swift saver/metal/*.swift saver/tests/s4-hud.swift -o s4-hud) > "$tmp/m.log" 2>&1; then
    "$tmp/m/s4-hud" . "$tmp/m/shots" > "$tmp/mutation-alert.log" 2>&1
    if grep -q "^FAIL alert slot" "$tmp/mutation-alert.log"; then pass "mutation=no-alert-slot is caught: $(grep -m1 '^FAIL alert slot' "$tmp/mutation-alert.log" | cut -c1-160)"
    else fail "mutation=no-alert-slot is caught"; fi
  else fail "mutation=no-alert-slot compiles"; tail -5 "$tmp/m.log"; fi
fi
# the round-0 HUD: district names drawn at their anchors, ignoring panels and signs; the geometry check must fail
rm -rf "$tmp/m"; mkdir -p "$tmp/m/shots"; cp -R saver "$tmp/m/saver"
perl -0pi -e 's/guard let r = labelPosition\(at\.x, at\.y, t\.bounds\.width, t\.bounds\.height, reserved: &reserved, strict: true\) else \{ t\.isHidden = true; continue \}/let r = CGRect(x: at.x - t.bounds.width \/ 2, y: at.y - t.bounds.height, width: t.bounds.width, height: t.bounds.height + 5)/' "$tmp/m/saver/metal/HUD.swift"
if cmp -s saver/metal/HUD.swift "$tmp/m/saver/metal/HUD.swift"; then fail "mutation=names-anywhere applies to saver/metal/HUD.swift"
else
  # shellcheck disable=SC2086
  if (cd "$tmp/m" && swiftc $flags $frameworks saver/*.swift saver/metal/*.swift saver/tests/s4-hud.swift -o s4-hud) > "$tmp/m.log" 2>&1; then
    "$tmp/m/s4-hud" . "$tmp/m/shots" > "$tmp/mutation-names.log" 2>&1
    if grep -q "^FAIL overview: no two" "$tmp/mutation-names.log"; then pass "mutation=names-anywhere is caught: $(grep -m1 '^FAIL overview: no two' "$tmp/mutation-names.log" | cut -c1-160)"
    else fail "mutation=names-anywhere is caught"; fi
  else fail "mutation=names-anywhere compiles"; tail -5 "$tmp/m.log"; fi
fi

echo
if [ "$fails" -eq 0 ]; then echo "S4 OFFSCREEN: ALL PASS"; else echo "S4 OFFSCREEN: $fails FAILED"; fi
rm -rf "$tmp"
[ "$fails" -eq 0 ]
