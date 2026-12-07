#!/bin/bash
# S8 check on the owner's screen, run by the owner (viz/README.md, "Metal saver: the S8 screen check"): installs the S8 build
# and shows the whole live city (renderer=metal, scene=live) driven by a private hub-viz over the pilot fixture (six fixture
# stages; the script appends journal lines so taxis fly and hubs ask questions). Phases:
#   live     S8_SHOW s (default 600): pings (fps, gpu_ms, cpu_ms, flyers, painter vertices, state age) and the host's CPU/RSS
#   cycles   3 start/stop cycles of the host: RSS after each, so a leak across shows shows up
#   fallback the server stopped for 75 s: "Metal fallback to legacy" in the system log, a screenshot; then the server back:
#            the `fallback=back` ping within 30 s, a screenshot
# Then it puts the previous bundle and the previous dev.delamain.saver settings back (the backup and restore of s2-verify.sh,
# prefs-backup.sh), stops the server and the fixture's processes, and restarts the host so the next show loads them.
# A contact sheet pairs the live page in headless Chrome (same server, same moment) with the saver's own frame dump.
#
# Usage: s8-verify.sh                     run the check
#        s8-verify.sh --restore <run>     put the previous bundle and settings back
set -u
viz=$(cd "$(dirname "$0")/../.." && pwd)
bundle=$viz/build/DelamainLive.saver
hubviz=$viz/build/hub-viz
installed="$HOME/Library/Screen Savers/DelamainLive.saver"
saver_domain=${SAVER_DOMAIN:-dev.delamain.saver}
container_prefs=${SAVER_CONTAINER_PREFS:-$HOME/Library/Containers/com.apple.ScreenSaver.Engine.legacyScreenSaver/Data/Library/Preferences/dev.delamain.saver}
. "$(dirname "$0")/prefs-backup.sh"
port=${S8_PORT:-18768}
show=${S8_SHOW:-600}
server=http://127.0.0.1:$port

restore_settings() {
  prefs_restore "$saver_domain" "$1/backup/suite.plist"
  prefs_restore "$container_prefs" "$1/backup/container.plist"
  return 0
}
restore_bundle() {
  rm -rf "$installed"
  [ -d "$1/backup/DelamainLive.saver" ] && cp -R "$1/backup/DelamainLive.saver" "$installed"
  return 0
}

if [ "${1:-}" = "--restore" ]; then
  [ -d "${2:-}/backup" ] || { echo "usage: $0 --restore <run dir>"; exit 2; }
  restore_settings "$2"; restore_bundle "$2"
  echo "restored from $2/backup; quit System Settings and the screen saver for it to take effect"
  exit 0
fi

die() { echo "STOP: $1"; exit 1; }
# Only the owner at a terminal runs this (review-metal-s8 F1): without one, `read` fails and the run would go on unattended.
[ -t 0 ] || die "needs the owner at a terminal (stdin is not one): run it from Terminal yourself"
[ -d "$bundle" ] && [ -x "$hubviz" ] || die "no build: run $viz/build.sh first"
[ -s "$bundle/Contents/Resources/city.bin" ] && [ -s "$bundle/Contents/Resources/live/gl/live-data.json" ] || die "the build has no baked or live city: run $viz/build.sh again"
codesign -v "$bundle" 2>/dev/null || die "the bundle's signature does not verify: run $viz/build.sh again"
command -v python3 >/dev/null || die "python3 is needed for the fixture and the report"
pgrep -x "System Settings" >/dev/null && die "quit System Settings first: it keeps the old bundle loaded"
lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1 && die "port $port is taken: set S8_PORT to a free one"

echo "This will install the S8 build into $installed for about $(( show / 60 + 6 )) minutes: the live Metal city for ${show} s,"
echo "three restarts of the screen saver, then 75 s with the server stopped (the saver falls back) and the server back."
echo "Afterwards your previous saver and settings are put back. Move the mouse once when you hear the sound."
printf 'Press Enter to start, Ctrl-C to cancel: '
read -r _ || die "no answer: nothing was changed"

runs=${SAVER_RUNS:-$HOME/agent-hub/city-saver-metal/coordinator/work/runs}
[ -d "$(dirname "$runs")" ] || runs=$viz/build/runs
run=${S8_RUN_DIR:-$runs/s8-$(date +%Y%m%d-%H%M%S)}
mkdir -p "$run/backup" "$run/screens" "$run/dumps" || die "cannot create $run"
touch "$run/started"
echo "evidence: $run"

set_key() { defaults write "$saver_domain" "$1" "$2" "$3"; defaults write "$container_prefs" "$1" "$2" "$3"; }
del_key() { defaults delete "$saver_domain" "$1" 2>/dev/null; defaults delete "$container_prefs" "$1" 2>/dev/null; return 0; }
host_pids() { pgrep -x legacyScreenSaver; }
engine_pids() { pgrep -x ScreenSaverEngine; }
stop_hosts() { for p in $(host_pids) $(engine_pids); do kill "$p" 2>/dev/null; done; sleep 2; }
start_saver() { open -a ScreenSaverEngine; }
mark() { wc -l < "$run/server.log" | tr -d ' '; }
since() { tail -n +$(( $1 + 1 )) "$run/server.log"; }
ask_owner() { # message
  printf '\n\033[1;7m %s \033[0m\n\n' "$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')"
  afplay /System/Library/Sounds/Glass.aiff &
  (say "Move the mouse now"; sleep 1; say "Move the mouse now") >/dev/null 2>&1 &
  osascript -e "display notification \"$1\" with title \"Delamain saver check\"" >/dev/null 2>&1
  osascript -e "display dialog \"$1\" with title \"Delamain saver check\" buttons {\"OK\"} default button 1 giving up after 120" >/dev/null 2>&1 &
}
wait_ping() { # mark pattern seconds
  local end=$(( $(date +%s) + $3 ))
  while [ "$(date +%s)" -lt "$end" ]; do since "$1" | grep -q "$2" && return 0; sleep 0.5; done
  return 1
}
sample_ps() { # file phase
  local pids t
  pids=$(host_pids | paste -sd, -); t=$(date +%H:%M:%S)
  if [ -z "$pids" ]; then echo "$t $2 no host process" >> "$1"; else ps -o pid=,pcpu=,rss=,comm= -p "$pids" | sed "s/^/$t $2 /" >> "$1"; fi
}
shot() { screencapture -x "$run/screens/$1-1.png" "$run/screens/$1-2.png" 2>> "$run/screencapture.err"; }

# the fixture: six stages with journals and stand-in agent processes (their process groups are ours to stop)
fixture=$run/viz-pilot2-fixture
python3 "$viz/tests/pilot2/make_fixture.py" "$fixture" > "$run/fixture.log" 2>&1 || die "the fixture failed: see $run/fixture.log"
journal_line() { # stage text
  local p
  p="$fixture/fixture-home/$1/coordinator/work/journal-$(date +%Y-%m-%d).md"
  [ -d "$(dirname "$p")" ] && printf -- '- %s [codex] %s\n' "$(date +%H:%M)" "$2" >> "$p"
}

server_pid=""
start_server() {
  AGENT_HUB_HOME="$fixture/fixture-home" CODEX_HOME="$fixture/fixture-codex" "$hubviz" -addr "127.0.0.1:$port" -v >> "$run/server.log" 2>&1 &
  server_pid=$!
  sleep 1
  kill -0 "$server_pid" 2>/dev/null
}
stop_server() { [ -n "$server_pid" ] && kill "$server_pid" 2>/dev/null; wait "$server_pid" 2>/dev/null; server_pid=""; }

prefs_backup "$saver_domain" "$run/backup/suite.plist"
prefs_backup "$container_prefs" "$run/backup/container.plist"
[ -d "$installed" ] && cp -R "$installed" "$run/backup/"

finish() {
  trap '' INT TERM HUP
  stop_server
  for pid in $(python3 -c 'import json,sys; print(" ".join(map(str, json.load(open(sys.argv[1])))))' "$fixture/fixture-pids.json" 2>/dev/null); do
    kill -TERM -- "-$pid" 2>/dev/null   # the fixture's stand-in agents, started in their own sessions
  done
  restore_settings "$run"
  restore_bundle "$run"
  stop_hosts
  echo "restored: the previous saver and settings (backup in $run/backup)"
}
trap finish EXIT
trap 'exit 130' INT TERM

: > "$run/server.log"
start_server || die "the private hub-viz did not start: see $run/server.log"

rm -rf "$installed"
mkdir -p "$(dirname "$installed")"
cp -R "$bundle" "$installed" || die "cannot install into $installed"
set_key diagnostics -bool true
set_key server -string "$server"
set_key renderer -string metal
set_key scene -string live
del_key testBreakShader
del_key ignoreOcclusion

echo "== live city: ${show} s; hands off the mouse and keyboard until the sound"
stop_hosts
m=$(mark)
start_saver
wait_ping "$m" 'renderer=metal' 30 || echo "no ping from the saver in 30 s: see the report"
end=$(( $(date +%s) + show )); captured=-1; last_ps=0; last_line=0; n=0
while [ "$(date +%s)" -lt "$end" ]; do
  now=$(date +%s)
  if [ $(( now % 60 )) -eq 1 ] && [ "$captured" -ne "$now" ]; then captured=$now; shot "live-$(date +%H%M%S)"; fi
  if [ $(( now - last_ps )) -ge 5 ]; then last_ps=$now; sample_ps "$run/ps.txt" live; fi
  # a journal line every 15 s on a rotating stage (taxis fly); a QUESTION every 2 min, its answer a minute later
  if [ $(( now - last_line )) -ge 15 ]; then
    last_line=$now; n=$(( n + 1 )); s=fixture-$(( n % 6 + 1 ))
    if [ $(( n % 8 )) -eq 0 ]; then journal_line "$s" "@hub QUESTION s8 check: which branch, $n?"
    elif [ $(( n % 8 )) -eq 4 ]; then journal_line "fixture-$(( (n - 4) % 6 + 1 ))" "@hub answer for the s8 check, $n"
    else journal_line "$s" "@hub s8 check work event $n"; fi
  fi
  sleep 0.2
done
since "$m" > "$run/server-live.log"

# the live page in headless Chrome on the same server, next to the saver's latest frame dump (when Playwright is at hand)
chrome_ok=0
if command -v node >/dev/null && node -e 'require("playwright")' 2>/dev/null; then
  node - "$server" "$run/chrome-live.png" > "$run/chrome.log" 2>&1 <<'JS' && chrome_ok=1
const {chromium} = require('playwright');
(async () => { const [url, out] = process.argv.slice(2);
  const b = await chromium.launch({headless: true, args: ['--use-angle=metal', '--enable-gpu', '--ignore-gpu-blocklist']});
  const p = await (await b.newContext({viewport: {width: 1728, height: 1117}, deviceScaleFactor: 2})).newPage();
  await p.goto(url + '/viz.html?map=1&live=1&lang=ru&follow=1'); await p.waitForTimeout(15000); await p.screenshot({path: out}); await b.close(); })()
  .catch(e => { console.error(e); process.exit(1); });
JS
fi

echo "== three start/stop cycles"
for c in 1 2 3; do
  stop_hosts; m=$(mark); start_saver
  wait_ping "$m" 'renderer=metal' 30 || echo "cycle $c: no ping in 30 s"
  sleep 20; sample_ps "$run/ps.txt" "cycle$c"
done

echo "== fallback: the server stopped for 75 s"
fallback_at=$(date '+%Y-%m-%d %H:%M:%S')
stop_server
sleep 75
shot fallback
log show --style compact --start "$fallback_at" --predicate 'eventMessage CONTAINS "Metal fallback to legacy"' > "$run/fallback-log.txt" 2>&1
m=$(mark)
start_server || echo "the server did not come back: see $run/server.log"
back=0; wait_ping "$m" 'fallback=back' 30 && back=1
sleep 3; shot back
since "$m" > "$run/server-back.log"

# the saver's frame dumps (diagnostics writes one every 15 s)
cat "$run/server-live.log" "$run/server-back.log" | sed -n 's/.*frame=written&path=\([^& ]*\)&counter=\([0-9]*\).*/\1 \2/p' | {
  k=0
  while read -r enc counter; do
    path=$(printf '%b' "$(printf '%s' "$enc" | sed 's/%/\\x/g')"); k=$(( k + 1 ))
    cp "$path" "$run/dumps/$k.png" 2>/dev/null && printf '%s\t%s\n' "$k.png" "$counter" >> "$run/dumps/index.tsv"
  done
}

ask_owner "Move the mouse now to dismiss the screen saver; if the Mac asks, unlock it with Touch ID right away."
for _ in $(seq 1 180); do [ -z "$(engine_pids)" ] && break; sleep 0.5; done
printf 'back=%s\nchrome=%s\n' "$back" "$chrome_ok" > "$run/phases.env"

python3 - "$run" <<'PY' | tee "$run/report.txt"
import glob, os, re, statistics, sys
run = sys.argv[1]
env = dict(l.strip().split('=', 1) for l in open(os.path.join(run, 'phases.env')) if '=' in l)
pings = [l for l in open(os.path.join(run, 'server-live.log'), encoding='utf8') if 'renderer=metal&fps' in l]
def val(l, k):
    m = re.search(r'[&?]' + k + r'=([^& ]+)', l); return m.group(1) if m else None
rows = [p for p in pings if (val(p, 'views_visible') or '0') != '0' and (val(p, 'frames') or '0') != '0'][1:]
def nums(k): return [float(val(p, k)) for p in rows if val(p, k) not in (None, '', 'none')]
def stat(xs): return f'min {min(xs):.2f}  median {statistics.median(xs):.2f}  max {max(xs):.2f}' if xs else 'no data'
cpu, rss = {}, {}
for l in open(os.path.join(run, 'ps.txt')):
    p = l.split()
    if len(p) >= 5 and p[2].isdigit(): cpu.setdefault(p[1], []).append(float(p[3])); rss.setdefault(p[1], []).append(float(p[4]) / 1024)
fps, gpu = nums('fps'), nums('gpu_ms')
scenes = sorted({str(val(p, 'scene')) for p in pings})
cycles = [max(rss.get(f'cycle{c}', [0])) for c in (1, 2, 3)]
fallback = sum('Metal fallback to legacy' in l for l in open(os.path.join(run, 'fallback-log.txt'), errors='replace'))
items = [
    ('steady pings with a visible view (the first poll is the start)', f'{len(rows)} of {len(pings)}', len(rows) > 0),
    ('scene reported', ','.join(scenes), scenes == ['live']),
    ('fps (target >= 29)', stat(fps), bool(fps) and min(fps) >= 29),
    ('gpu_ms per frame (budget <= 6)', stat(gpu), bool(gpu) and max(gpu) <= 6),
    ('cpu_ms simulation + painter (budget <= 4)', stat(nums('cpu_ms')), bool(nums('cpu_ms')) and max(nums('cpu_ms')) <= 4),
    ('flyers', stat(nums('flyers')), bool(nums('flyers'))),
    ('painter vertices', stat(nums('painter_verts')), True),
    ('state age ms (the feed keeps up)', stat(nums('state_age_ms')), True),
    ('host CPU % by ps, live (target <= 15 % one view, <= 25 % two)', stat(cpu.get('live', [])), True),
    ('host RSS MB, live', stat(rss.get('live', [])), True),
    ('host RSS MB after cycles 1, 2, 3 (no growth > 50 MB)', ', '.join(f'{x:.0f}' for x in cycles), all(cycles) and cycles[2] - cycles[0] <= 50),
    ('"Metal fallback to legacy" in the system log with the server stopped', str(fallback), fallback > 0),
    ('fallback=back ping within 30 s of the server returning', env.get('back', '0'), env.get('back') == '1'),
    ('frame dumps', str(len(glob.glob(os.path.join(run, 'dumps', '*.png')))), True),
    ('screenshots', str(len(glob.glob(os.path.join(run, 'screens', '*.png')))), True),
]
sheet = 'not made (no Playwright or no frame dump)'
dumps = sorted(glob.glob(os.path.join(run, 'dumps', '*.png')), key=lambda p: int(os.path.basename(p)[:-4]))
if env.get('chrome') == '1' and dumps:
    try:
        from PIL import Image
        a = Image.open(os.path.join(run, 'chrome-live.png')).convert('RGB'); b = Image.open(dumps[-1]).convert('RGB').resize(a.size)
        s = Image.new('RGB', (a.width * 2 + 16, a.height)); s.paste(a, (0, 0)); s.paste(b, (a.width + 16, 0))
        s.save(os.path.join(run, 'contact-sheet.png')); sheet = 'contact-sheet.png (Chrome | saver dump)'
    except Exception as e: sheet = f'not made: {e}'
print('S8 owner-screen check: live city')
for name, value, ok in items: print(f"{'ok  ' if ok else 'FAIL'}  {name}: {value}")
print('contact sheet:', sheet)
print('Look at screens/live-*.png: the whole live city (taxis, hubs, fireworks when they come, HUD) as on the page;')
print('screens/fallback-*.png: the legacy saver; screens/back-*.png: the Metal city again.')
PY
echo
echo "evidence: $run"
echo "to put the previous saver back by hand: $0 --restore $run"
