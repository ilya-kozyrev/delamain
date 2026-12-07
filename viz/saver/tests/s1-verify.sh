#!/bin/bash
# S1 host check, run by the owner (steps in S1-README.md): installs the built saver, restarts the screen saver host, shows the
# test card for 60 s, then the shader fallback, the legacy mode and the System Settings preview, and writes a verdict table.
# Changes it makes and how they are undone: the settings of dev.delamain.saver are restored when it ends; the installed
# bundle stays, and behaves as the old saver because `renderer` is unset; `--restore <run dir>` puts the previous bundle back.
#
# Usage: s1-verify.sh                     run the check
#        s1-verify.sh --restore <run>     put the previous bundle and settings back
set -u
viz=$(cd "$(dirname "$0")/../.." && pwd)
bundle=$viz/build/DelamainLive.saver
hubviz=$viz/build/hub-viz
installed="$HOME/Library/Screen Savers/DelamainLive.saver"
saver_domain=${SAVER_DOMAIN:-dev.delamain.saver}   # overridable only so the restore can be tested on a scratch domain
container_prefs=${SAVER_CONTAINER_PREFS:-$HOME/Library/Containers/com.apple.ScreenSaver.Engine.legacyScreenSaver/Data/Library/Preferences/dev.delamain.saver}
. "$(dirname "$0")/prefs-backup.sh"
port=${S1_PORT:-18765}
show=${S1_SHOW:-60}
server=http://127.0.0.1:$port

restore_settings() {
  prefs_restore "$saver_domain" "$1/backup/suite.plist"
  prefs_restore "$container_prefs" "$1/backup/container.plist"
  return 0
}

if [ "${1:-}" = "--restore" ]; then
  [ -d "${2:-}/backup" ] || { echo "usage: $0 --restore <run dir>"; exit 2; }
  restore_settings "$2"
  rm -rf "$installed"
  [ -d "$2/backup/DelamainLive.saver" ] && cp -R "$2/backup/DelamainLive.saver" "$installed"
  echo "restored from $2/backup; quit System Settings and the screen saver for it to take effect"
  exit 0
fi

die() { echo "STOP: $1"; exit 1; }
[ -d "$bundle" ] && [ -x "$hubviz" ] || die "no build: run $viz/build.sh first"
codesign -v "$bundle" 2>/dev/null || die "the bundle's signature does not verify: run $viz/build.sh again"
pgrep -x "System Settings" >/dev/null && die "quit System Settings first: it keeps the old bundle loaded"
lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1 && die "port $port is taken: set S1_PORT to a free one"

echo "This will replace $installed,"
echo "restart the screen saver host, and show the screen saver for about 2 minutes."
echo "You need to move the mouse once when you hear the sound and see the notification, and look at the System Settings"
echo "preview at the end."
printf 'Press Enter to start, Ctrl-C to cancel: '
read -r _

# evidence outside /tmp, so a reboot does not take it: the stage's runs directory, else viz/build/runs
runs=${SAVER_RUNS:-$HOME/agent-hub/city-saver-metal/coordinator/work/runs}
[ -d "$(dirname "$runs")" ] || runs=$viz/build/runs
run=${S1_RUN_DIR:-$runs/s1-$(date +%Y%m%d-%H%M%S)}
mkdir -p "$run/backup" "$run/screens" "$run/dumps" "$run/hub" || die "cannot create $run"
touch "$run/started"
echo "evidence: $run"

server_pid=""
finish() {
  trap '' INT TERM HUP   # a second Ctrl-C must not cut the restore in half
  [ -n "$server_pid" ] && kill "$server_pid" 2>/dev/null
  restore_settings "$run"
}
trap finish EXIT
trap 'exit 130' INT TERM

prefs_backup "$saver_domain" "$run/backup/suite.plist"
prefs_backup "$container_prefs" "$run/backup/container.plist"
[ -d "$installed" ] && cp -R "$installed" "$run/backup/"

set_key() { defaults write "$saver_domain" "$1" "$2" "$3"; defaults write "$container_prefs" "$1" "$2" "$3"; }
del_key() { defaults delete "$saver_domain" "$1" 2>/dev/null; defaults delete "$container_prefs" "$1" 2>/dev/null; return 0; }
host_pids() { pgrep -x legacyScreenSaver; }
engine_pids() { pgrep -x ScreenSaverEngine; }
stop_hosts() { for p in $(host_pids) $(engine_pids); do kill "$p" 2>/dev/null; done; sleep 2; }
start_saver() { open -a ScreenSaverEngine; }
mark() { wc -l < "$run/server.log" | tr -d ' '; }
since() { tail -n +$(( $1 + 1 )) "$run/server.log"; }
stamp() { date '+%Y/%m/%d %H:%M:%S'; }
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

AGENT_HUB_HOME="$run/hub" "$hubviz" -addr "127.0.0.1:$port" -v > "$run/server.log" 2>&1 &
server_pid=$!
sleep 1
kill -0 "$server_pid" 2>/dev/null || die "the private hub-viz did not start: see $run/server.log"

rm -rf "$installed"
mkdir -p "$(dirname "$installed")"
cp -R "$bundle" "$installed" || die "cannot install into $installed"

set_key diagnostics -bool true
set_key server -string "$server"
del_key testBreakShader
del_key ignoreOcclusion

# ---- the Metal test card ------------------------------------------------------------------------------------------------
echo "== Metal test card: ${show} s; hands off the mouse and keyboard until the sound"
set_key renderer -string metal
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
  # one second after a 15 s boundary, inside the 2 s the card holds its counter after a dump
  if [ $(( now % 15 )) -eq 1 ] && [ "$captured" -ne "$now" ]; then
    captured=$now
    screencapture -x "$run/screens/$(date -r $(( now - 1 )) +%H%M%S)-1.png" "$run/screens/$(date -r $(( now - 1 )) +%H%M%S)-2.png" 2>> "$run/screencapture.err"
  fi
  if [ $(( now - last_ps )) -ge 5 ]; then last_ps=$now; sample_ps "$run/ps-metal.txt"; fi
  sleep 0.2
done
since "$m" > "$run/server-metal.log"
since "$m" | sed -n 's/.*frame=written&path=\([^& ]*\)&counter=\([0-9]*\).*/\1 \2/p' | {
  n=0
  while read -r enc counter; do
    path=$(printf '%b' "$(printf '%s' "$enc" | sed 's/%/\\x/g')")
    n=$(( n + 1 ))
    cp "$path" "$run/dumps/$n.png" && printf '%s\t%s\n' "$n.png" "$counter" >> "$run/dumps/index.tsv"
  done
}

# ---- leaving the screen saver: the engine's willstop must quiet the views ----------------------------------------------------
ask_owner "Move the mouse now to dismiss the screen saver; if the Mac asks, unlock it with Touch ID right away."
exit_seen=0
for _ in $(seq 1 180); do
  if [ -z "$(engine_pids)" ]; then exit_seen=1; break; fi
  sleep 0.5
done
# the view pauses after two engine checks a second apart miss it: count from four seconds after the engine is gone
[ "$exit_seen" -eq 1 ] && sleep 4
exit_at=$(stamp)
if [ "$exit_seen" -eq 1 ]; then
  echo "== after the exit: watching for 20 s"
  for _ in 1 2 3 4; do sleep 5; sample_ps "$run/ps-exit.txt"; done
else
  echo "the screen saver did not exit within 90 s"
fi
since "$m" | awk -v t="$exit_at" '($1 " " $2) > t' > "$run/server-after-exit.log"
since "$m" > "$run/server-through-exit.log"   # the lifecycle pings around the exit, for item 5's evidence

# ---- the broken shader must fall back to the old saver --------------------------------------------------------------------
echo "== testBreakShader: 12 s"
# the window opens before the key is set and closes after the hosts stop: the 2026-11-27 run reported the fallback just
# outside a 12 s window, during the restart before it and the stop after it
m=$(mark)
set_key testBreakShader -bool true
stop_hosts
start_saver
sleep 12
stop_hosts
since "$m" > "$run/server-broken.log"
del_key testBreakShader

# ---- renderer=legacy ---------------------------------------------------------------------------------------------------------
echo "== renderer=legacy: 12 s"
set_key renderer -string legacy
stop_hosts
m=$(mark)
start_saver
sleep 12
since "$m" > "$run/server-legacy.log"
stop_hosts

# ---- the preview --------------------------------------------------------------------------------------------------------------
# a host left from the legacy phase keeps showing the old saver in the thumbnail (2026-11-27 run 2): restart it under metal
set_key renderer -string metal
stop_hosts
m=$(mark)
echo
echo ">>> Open System Settings > Screen Saver and click Delamain Live."
echo ">>> Watch the thumbnail for about 10 seconds: it should show the moving test card."
preview=unanswered
while :; do
  printf '>>> Then quit System Settings (Cmd-Q) and type y if the card moved, n if it did not, and press Enter: '
  read -r answer || break
  case "$answer" in y|Y) preview=y; break;; n|N) preview=n; break;; esac
done
since "$m" > "$run/server-preview.log"
crashes=$(find "$HOME/Library/Logs/DiagnosticReports" -newer "$run/started" \( -iname '*legacyScreenSaver*' -o -iname '*ScreenSaverEngine*' \) 2>/dev/null | wc -l | tr -d ' ')

{
  echo "retried=$retried"
  echo "exit_seen=$exit_seen"
  echo "preview=$preview"
  echo "crashes=$crashes"
} > "$run/phases.env"

# the settings are put back by the trap; the report is the last thing on the screen
python3 "$viz/saver/tests/s1-report.py" "$run" | tee "$run/report.txt"
echo
echo "evidence: $run"
echo "to put the previous saver back: $0 --restore $run"
