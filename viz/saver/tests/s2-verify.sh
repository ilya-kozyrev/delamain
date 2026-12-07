#!/bin/bash
# S2 check on the owner's screen, run by the owner (steps in S2-README.md): installs the S2 build, shows the baked static
# city (scene=static) for 60 s on every screen, records fps, gpu_ms, cpu_ms, the drawable wait and the host's CPU, then puts
# the previous bundle and the previous dev.delamain.saver settings back (the S1 test card) and restarts the host so the next
# show loads them. The same backup / restore pattern as s1-verify.sh; `--restore <run dir>` repeats the restore by hand.
#
# Usage: s2-verify.sh                     run the check
#        s2-verify.sh --restore <run>     put the previous bundle and settings back
set -u
viz=$(cd "$(dirname "$0")/../.." && pwd)
bundle=$viz/build/DelamainLive.saver
hubviz=$viz/build/hub-viz
installed="$HOME/Library/Screen Savers/DelamainLive.saver"
saver_domain=${SAVER_DOMAIN:-dev.delamain.saver}   # overridable only so the restore can be tested on a scratch domain
container_prefs=${SAVER_CONTAINER_PREFS:-$HOME/Library/Containers/com.apple.ScreenSaver.Engine.legacyScreenSaver/Data/Library/Preferences/dev.delamain.saver}
. "$(dirname "$0")/prefs-backup.sh"
port=${S2_PORT:-18767}
show=${S2_SHOW:-60}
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
[ -s "$bundle/Contents/Resources/city.bin" ] || die "the build has no baked city: run $viz/build.sh again"
codesign -v "$bundle" 2>/dev/null || die "the bundle's signature does not verify: run $viz/build.sh again"
pgrep -x "System Settings" >/dev/null && die "quit System Settings first: it keeps the old bundle loaded"
lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1 && die "port $port is taken: set S2_PORT to a free one"

echo "This will install the S2 build into $installed for about 2 minutes,"
echo "show the static Metal city on every screen for ${show} s, then put your previous saver and settings back."
echo "You need to move the mouse once when you hear the sound and see the notification."
printf 'Press Enter to start, Ctrl-C to cancel: '
read -r _ || die "no answer: nothing was changed"

# evidence outside /tmp, so a reboot does not take it: the stage's runs directory, else viz/build/runs
runs=${SAVER_RUNS:-$HOME/agent-hub/city-saver-metal/coordinator/work/runs}
[ -d "$(dirname "$runs")" ] || runs=$viz/build/runs
run=${S2_RUN_DIR:-$runs/s2-$(date +%Y%m%d-%H%M%S)}
mkdir -p "$run/backup" "$run/screens" "$run/dumps" "$run/hub" || die "cannot create $run"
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
# A request the owner must notice: a sound and a voice (heard while the saver covers every screen), plus a terminal banner,
# a notification and a dialog that closes itself (drawn on the desktop, so they may stay hidden under the saver).
ask_owner() { # message
  printf '\n\033[1;7m %s \033[0m\n\n' "$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')"
  afplay /System/Library/Sounds/Glass.aiff &
  (say "Move the mouse now"; sleep 1; say "Move the mouse now") >/dev/null 2>&1 &   # the voice reaches the owner while the saver covers every screen
  osascript -e "display notification \"$1\" with title \"Delamain saver check\"" >/dev/null 2>&1
  osascript -e "display dialog \"$1\" with title \"Delamain saver check\" buttons {\"OK\"} default button 1 giving up after 120" >/dev/null 2>&1 &
}
wait_ping() { # mark pattern seconds
  local end=$(( $(date +%s) + $3 ))
  while [ "$(date +%s)" -lt "$end" ]; do
    since "$1" | grep -q "$2" && return 0
    sleep 0.5
  done
  return 1
}
sample_ps() {
  local pids t
  pids=$(host_pids | paste -sd, -)
  t=$(date +%H:%M:%S)
  if [ -z "$pids" ]; then echo "$t no host process" >> "$1"; else ps -o pid=,pcpu=,rss=,comm= -p "$pids" | sed "s/^/$t /" >> "$1"; fi
}

prefs_backup "$saver_domain" "$run/backup/suite.plist"
prefs_backup "$container_prefs" "$run/backup/container.plist"
[ -d "$installed" ] && cp -R "$installed" "$run/backup/"

server_pid=""
finish() {
  trap '' INT TERM HUP   # a second Ctrl-C must not cut the restore in half
  [ -n "$server_pid" ] && kill "$server_pid" 2>/dev/null
  restore_settings "$run"
  restore_bundle "$run"
  stop_hosts   # the next show loads the restored bundle and settings
  echo "restored: the previous saver and settings (backup in $run/backup)"
}
trap finish EXIT
trap 'exit 130' INT TERM

AGENT_HUB_HOME="$run/hub" "$hubviz" -addr "127.0.0.1:$port" -v > "$run/server.log" 2>&1 &
server_pid=$!
sleep 1
kill -0 "$server_pid" 2>/dev/null || die "the private hub-viz did not start: see $run/server.log"

rm -rf "$installed"
mkdir -p "$(dirname "$installed")"
cp -R "$bundle" "$installed" || die "cannot install into $installed"
set_key diagnostics -bool true
set_key server -string "$server"
set_key renderer -string metal
set_key scene -string static
del_key testBreakShader
del_key ignoreOcclusion

echo "== static city: ${show} s; hands off the mouse and keyboard until the sound"
stop_hosts
m=$(mark)
start_saver
wait_ping "$m" 'saver=metal' 30 || echo "no ping from the saver in 30 s: see the report"
sleep 12
retried=0
if since "$m" | grep -q 'saver=metal&renderer=metal' && ! since "$m" | grep 'saver=metal&renderer=metal' | grep -qv 'frames=0&'; then
  echo "the host reports no visible view: restarting once with occlusion ignored"
  retried=1
  set_key ignoreOcclusion -bool true
  stop_hosts
  m=$(mark)
  start_saver
  wait_ping "$m" 'saver=metal' 30
  sleep 2
fi

end=$(( $(date +%s) + show ))
captured=-1
last_ps=0
while [ "$(date +%s)" -lt "$end" ]; do
  now=$(date +%s)
  # one second after a 15 s boundary, when the renderer writes its dump: the screen and the dump of the same moment
  if [ $(( now % 15 )) -eq 1 ] && [ "$captured" -ne "$now" ]; then
    captured=$now
    screencapture -x "$run/screens/$(date -r $(( now - 1 )) +%H%M%S)-1.png" "$run/screens/$(date -r $(( now - 1 )) +%H%M%S)-2.png" 2>> "$run/screencapture.err"
  fi
  if [ $(( now - last_ps )) -ge 5 ]; then last_ps=$now; sample_ps "$run/ps-static.txt"; fi
  sleep 0.2
done
since "$m" > "$run/server-static.log"
since "$m" | sed -n 's/.*frame=written&path=\([^& ]*\)&counter=\([0-9]*\).*/\1 \2/p' | {
  n=0
  while read -r enc counter; do
    path=$(printf '%b' "$(printf '%s' "$enc" | sed 's/%/\\x/g')")
    n=$(( n + 1 ))
    cp "$path" "$run/dumps/$n.png" && printf '%s\t%s\n' "$n.png" "$counter" >> "$run/dumps/index.tsv"
  done
}

ask_owner "Move the mouse now to dismiss the screen saver; if the Mac asks, unlock it with Touch ID right away."
exit_seen=0
for _ in $(seq 1 180); do
  if [ -z "$(engine_pids)" ]; then exit_seen=1; break; fi
  sleep 0.5
done
[ "$exit_seen" -eq 1 ] && sleep 4
echo "exit_seen=$exit_seen" > "$run/phases.env"
echo "retried=$retried" >> "$run/phases.env"

python3 - "$run" <<'PY' | tee "$run/report.txt"
import glob, os, re, statistics, sys
run = sys.argv[1]
pings = [l for l in open(os.path.join(run, 'server-static.log'), encoding='utf8') if 'saver=metal&renderer=metal&fps' in l]
def val(l, k):
    m = re.search(r'[&?]' + k + r'=([^& ]+)', l); return m.group(1) if m else None
# the first poll of a show covers the start (loading, first drawable): judge the steady polls after it
rows = [p for p in pings if (val(p, 'views_visible') or '0') != '0' and (val(p, 'frames') or '0') != '0'][1:]
def nums(k): return [float(val(p, k)) for p in rows if val(p, k) not in (None, '')]
def stat(xs): return f'min {min(xs):.2f}  median {statistics.median(xs):.2f}  max {max(xs):.2f}' if xs else 'no data'
ps = []
for f in glob.glob(os.path.join(run, 'ps-static.txt')):
    for l in open(f):
        parts = l.split()
        if len(parts) >= 3 and parts[1].isdigit(): ps.append(float(parts[2]))
fps, gpu = nums('fps'), nums('gpu_ms')
scenes = sorted({val(p, 'scene') for p in pings})
items = [
    ('steady pings with a visible view (the first poll is the start)', f'{len(rows)} of {len(pings)}', len(rows) > 0),
    ('scene reported', ','.join(str(s) for s in scenes), scenes == ['static']),
    ('fps (target >= 29)', stat(fps), bool(fps) and min(fps) >= 29),
    ('gpu_ms per frame (budget <= 6)', stat(gpu), bool(gpu) and max(gpu) <= 6),
    ('cpu_ms simulation', stat(nums('cpu_ms')), True),
    ('enc_ms encode', stat(nums('enc_ms')), True),
    ('drawable_wait_p95 ms', stat(nums('drawable_wait_p95')), True),
    ('drawable_wait_max ms', stat(nums('drawable_wait_max')), True),
    ('views_visible', ','.join(sorted({val(p, 'views_visible') for p in rows})), True),
    ('drawable', ','.join(sorted({val(p, 'drawable') for p in rows})), True),
    ('host CPU % by ps (all host processes)', stat(ps), True),
    ('frame dumps', str(len(glob.glob(os.path.join(run, 'dumps', '*.png')))), True),
    ('screenshots', str(len(glob.glob(os.path.join(run, 'screens', '*.png')))), True),
]
print('S2 owner-screen check: static city')
for name, value, ok in items: print(f"{'ok  ' if ok else 'FAIL'}  {name}: {value}")
print('Look at screens/*.png: the city should fill each screen, as in the browser; dumps/*.png are the frames Metal drew.')
PY
echo
echo "evidence: $run"
echo "to put the previous saver back by hand: $0 --restore $run"
