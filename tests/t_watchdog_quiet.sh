#!/bin/bash
# `watchdog quiet` needs an end, and a paused stage cannot lose a question: a QUESTION or URGENT line of another stage's hub
# wakes the hub while the pause goes on; the stage's own agents, plain lines, the pacer and a dead turn do not. A marker
# written without an end (an older version) stays in force, is named as such, and lets the same lines through.
. "$(dirname "$0")/lib.sh"
new_home; R=$AGENT_HUB_HOME
export HOME=$R/home CLAUDE_CONFIG_DIR=$R/claude-home CLAUDE_SESSIONS_DIR=$R/desktop; mkdir -p "$HOME" "$R/cwd" "$R/bin"
export CLAUDE_BIN=$T/fake_claude_wd.py FAKE_WD_ROWS=$R/rows.json FAKE_WD_LOG=$R/claude.log AGENT_HUB_WATCHDOG=on FX_CWD=$R/cwd
unset AGENT_HUB_NOTIFY_CMD AGENT_HUB_WATCHDOG_WAKE_AFTER AGENT_HUB_WATCHDOG_NOW FX_NOW FAKE_WD_AGENTS FAKE_WD_STOP
for n in osascript notify-send; do printf '#!/bin/sh\necho "local: $*" >> "%s"\n' "$R/notify.log" > "$R/bin/$n"; chmod +x "$R/bin/$n"; done
export PATH="$R/bin:$PATH"; : > "$R/notify.log"; : > "$R/claude.log"
FX(){ python3 "$T/watchdog_fixture.py" "$@"; }
WD(){ "$B/watchdog" "$@"; }
sid(){ printf '%s-0000-4000-8000-000000000000' "$1"; }
mkdir -p "$R/elsewhere"   # the stage of the hub that asks
# bghub STAGE SID: an idle `claude --bg` hub (hub-4), silent for 20 min
bghub(){
  mkdir -p "$R/$1/coordinator/work"; "$B/roles" set --stage "$1" hub "$2" --kind cli --tag hub-4 > /dev/null
  FX backdate "$1" 300; FX hubfield "$1" host bg; FX transcript "$2" 20 ok; FX job "$2" "$R/cwd"
  FX rows "$FAKE_WD_ROWS" "${2:0:8}" "$2" background idle "$R/cwd"
}
# woken STAGE: one tick; how many resumes of a hub it made
woken(){ : > "$R/claude.log"; WD run --stage "$1" > "$R/tick.out" 2>&1; FX claude-calls "$R/claude.log" | grep -c '^resume '; }

# ---------------------------------------------------------------- the end is required
bghub qa "$(sid a0000001)"
WD quiet --stage qa --reason "no end" > "$R/q1.out" 2>&1; check $? 2 "quiet without --for or --until is refused"
grep -q -- '--for 8h or --until' "$R/q1.out"; check $? 0 "…and says what to add"
test -e "$R/qa/do-not-wake.json"; check $? 1 "…and writes no marker"
WD quiet --stage qa --reason "past" --until 2020-01-01T00:00 > /dev/null 2>&1; check $? 2 "an end in the past is refused"
WD quiet --stage qa --reason "asleep" --for 8h > /dev/null; check $? 0 "control: with --for it is set"

# ---------------------------------------------------------------- what passes the pause
FX jline qa 20 "[exec-1] DONE own agent"; FX jline qa 20 "[exec-1] @hub QUESTION from the stage's own agent"
FX jline qa 40 "[elsewhere-hub-2] @hub plain news"; FX jline qa 20 "[pace] @hub LIMIT URGENT week"
check "$(woken qa)" 0 "quiet: own agents, a plain line of another hub and the pacer do not wake it"
FX jline qa 2 "[elsewhere-hub-2] @hub QUESTION may we send the statements?"
check "$(woken qa)" 1 "quiet: a QUESTION of another stage's hub wakes it"
grep -q 'may we send the statements' "$R/claude.log"; check $? 0 "…the wake quotes the question"
grep -q 'plain news\|own agent' "$R/claude.log"; check $? 1 "…and only what passes the pause"
grep -q 'stays on quiet' "$R/claude.log"; check $? 0 "…and says that the pause goes on"
test -e "$R/qa/do-not-wake.json"; check $? 0 "…the marker is kept"
check "$(woken qa)" 0 "…one question wakes once"
bghub qb "$(sid a0000002)"; WD quiet --stage qb --reason "asleep" --for 8h > /dev/null
FX jline qb 2 "[elsewhere-hub-2] @hub URGENT the window closes at 05:00"
check "$(woken qb)" 1 "quiet: an URGENT line of another stage's hub wakes it"
# a hub that cannot be woken: the owner is told
bghub qd "$(sid a0000003)"; FX hubfield qd kind desktop; FX hubfield qd host desktop; WD quiet --stage qd --reason "asleep" --for 8h > /dev/null
FX jline qd 40 "[elsewhere-hub-2] @hub plain news"; : > "$R/notify.log"; woken qd > /dev/null
check "$(wc -l < "$R/notify.log" | tr -d ' ')" 0 "quiet negative: a plain line gives no notification"
FX jline qd 20 "[elsewhere-hub-2] @hub QUESTION for a Desktop hub"; woken qd > /dev/null
check "$(wc -l < "$R/notify.log" | tr -d ' ')" 1 "quiet: a question to a hub that cannot be woken notifies the owner"

# ---------------------------------------------------------------- a dead turn alone keeps sleeping
bghub qe "$(sid a0000004)"; FX transcript "$(sid a0000004)" 20 error; WD quiet --stage qe --reason "asleep" --for 8h > /dev/null
check "$(woken qe)" 0 "quiet negative: a dead turn alone does not wake it"

# ---------------------------------------------------------------- a marker of an older version, without an end
bghub qo "$(sid a0000005)"; printf '{"by":"owner","at":"2026-10-14T17:52:51+03:00","until":null,"reason":"do not wake"}\n' > "$R/qo/do-not-wake.json"
FX jline qo 20 "[exec-1] DONE a line under an old marker"
check "$(woken qo)" 0 "old marker: still in force"
WD quiet --stage qo | grep -q 'with no end time (an old marker'; check $? 0 "old marker: named in the listing"
FX jline qo 2 "[elsewhere-hub-2] @hub QUESTION under an old marker"
check "$(woken qo)" 1 "old marker: a question of another stage's hub passes"

# ---------------------------------------------------------------- a headless hub: `agent send` lets this one wake through
trap 'for d in "$R"/*/agents/*; do [ -d "$d" ] && "$B/agent" stop --stage "$(basename "$(dirname "$(dirname "$d")")")" "$(basename "$d")" >/dev/null 2>&1; done; test_cleanup' EXIT
# dhub STAGE: a headless hub (hub-3) whose run has ended, silent for 20 min, its stage on an 8 h quiet
dhub(){
  local s=$1 W=$R/w-$1 pid i; mkdir -p "$W"; echo "brief: hold" > "$W/b.md"
  (cd "$W" && FAKE_HOLD=0 "$B/agent" spawn --stage "$s" --role hub-3 --tag hub-3 --cwd "$W" --model haiku --brief "$W/b.md" > "$W/spawn.out" 2>&1)
  "$B/roles" set --stage "$s" hub "$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['session_id'])" "$R/$s/agents/hub-3/meta.json")" --kind cli --tag hub-3 > /dev/null
  pid=$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['pid'])" "$R/$s/agents/hub-3/meta.json")
  for i in $(seq 1 120); do kill -0 "$pid" 2>/dev/null || break; sleep 0.25; done
  for i in $(seq 1 60); do "$B/agent" status --stage "$s" hub-3 2>/dev/null | grep -q finished && break; sleep 0.25; done
  FX age "$R/$s/agents/hub-3/log.jsonl" 20; FX backdate "$s" 300
  WD quiet --stage "$s" --reason "asleep" --for 8h > /dev/null
}
runs(){ wc -l < "$R/w-$1/argv.log" | tr -d ' '; }     # runs of the headless hub (spawn + resumes)
tick(){ WD run --stage "$1" > "$R/tick.out" 2>&1; }
dhub da; FX jline da 40 "[elsewhere-hub-2] @hub plain news"; tick da
check "$(runs da)" 1 "detached, quiet negative: a plain line does not resume it"
FX jline da 2 "[elsewhere-hub-2] @hub QUESTION may we send the statements?"; tick da
check "$(runs da)" 2 "detached: a QUESTION of another stage's hub resumes a quiet headless hub"
grep -q 'wake of hub-3 failed' "$R/tick.out"; check $? 1 "…with no 'wake failed'"
test -e "$R/da/do-not-wake.json"; check $? 0 "…the pause goes on"

# ---------------------------------------------------------------- the guard checks the reason again
# send STAGE KIND: the watchdog's own `agent send` for the lines that pass the quiet, after KIND spoiled one thing;
# prints the exit code (0: resumed; anything else: refused)
send(){ python3 - "$B" "$1" "$2" > "$R/send.out" 2>&1 <<'PY'
import subprocess, sys
sys.path.insert(0, sys.argv[1])
import hubcore as hc, watchdog_receipts
wd = watchdog_receipts.core()
stage, kind = sys.argv[2:]
rec = hc.roles_load(stage)["roles"]["hub"]
tick = wd.Tick(True, True)
meta = wd.tool("agent").load_meta(stage, "hub-3")
lines = wd.quiet_pass_lines(tick, stage, rec)
marker = hc.root() / stage / "do-not-wake.json"
why = {"marker": marker.read_text(), "lines": [wd.line_id(l[0], l[1]) for l in lines]}
if kind == "other-line":      # the chosen line is not one that passes: the stage's own agent asked it
    why["lines"] = [wd.line_id(l[0], l[1]) for l in wd.waiting_lines(tick, stage, rec) if l not in lines]
if kind == "marker":          # somebody set the pause anew after the tick read it
    marker.write_text(marker.read_text().replace("asleep", "the owner: do not wake"))
extra = {} if kind == "no-reason" else {"quiet_pass": why}
sys.exit(subprocess.run(wd.recovery_argv(stage, meta, "probe", hub=rec, quota=kind == "quota", **extra)).returncode)
PY
  echo $?; }
guard(){ # STAGE KIND TEXT: refused as closed or quiet, the hub is not resumed
  dhub "$1"; FX jline "$1" 20 "[exec-1] @hub-3 QUESTION of an own agent"; FX jline "$1" 2 "[elsewhere-hub-2] @hub QUESTION which?"
  [ "$2" = closed ] && printf '{"closed":{"at":"2026-10-20T00:00"}}\n' > "$R/$1/stage.json"
  check "$(send "$1" "$2")" 1 "guard: $3 is refused"
  grep -q 'closed or quiet' "$R/send.out"; check $? 0 "…as closed or quiet"
  check "$(runs "$1")" 1 "…and nothing is resumed"
}
dhub gok; FX jline gok 2 "[elsewhere-hub-2] @hub URGENT the window closes"
check "$(send gok ok)" 0 "guard control: the same argv with its reason intact resumes"
guard gnr no-reason "a recovery that names no reason"
guard gol other-line "a line that does not pass the pause"
guard gmk marker "a marker changed since the tick"
guard gqt quota "a quota recovery"
guard gcl closed "a closed stage"

# ---------------------------------------------------------------- a line passes only while it is young (6 h)
# oldmarker STAGE N: a `claude --bg` hub long on an old marker, as the first tick after an upgrade finds it
oldmarker(){
  bghub "$1" "$(sid "$2")"; FX backdate "$1" 3000
  printf '{"by":"owner","at":"2026-10-14T17:52:51+03:00","until":null,"reason":"do not wake"}\n' > "$R/$1/do-not-wake.json"
}
at(){ python3 -c "import datetime as d,sys;print((d.datetime.now(d.timezone.utc)+d.timedelta(minutes=float(sys.argv[1]))).isoformat(timespec='seconds'))" "$1"; }
oldmarker sa b0000001; FX jline sa 1400 "[elsewhere-hub-2] @hub URGENT the base was down last night"
: > "$R/notify.log"; check "$(woken sa)" 0 "stale: a day-old URGENT wakes nobody on the first tick"
check "$(wc -l < "$R/notify.log" | tr -d ' ')" 0 "…and notifies nobody"
check "$(woken sa)" 0 "…nor on the next tick"
oldmarker sb b0000002; FX jline sb 420 "[elsewhere-hub-2] @hub QUESTION seven hours ago"
check "$(woken sb)" 0 "stale: 7 h is past the bound"
oldmarker sc b0000003; FX jline sc 300 "[elsewhere-hub-2] @hub QUESTION five hours ago"
check "$(woken sc)" 1 "stale control: 5 h still passes"
# a laptop that slept: the watchdog looked 10 h ago, the line came after that look, the next tick is now
oldmarker sd b0000004
AGENT_HUB_WATCHDOG_NOW=$(at -600) WD run --stage sd > /dev/null 2>&1
FX jline sd 480 "[elsewhere-hub-2] @hub QUESTION asked while the laptop slept"
check "$(woken sd)" 1 "slept: a line written since the last look passes however old it is"
# control of the above: a line older than the last look had its chance
oldmarker se b0000005
AGENT_HUB_WATCHDOG_NOW=$(at -60) WD run --stage se > /dev/null 2>&1
FX jline se 480 "[elsewhere-hub-2] @hub QUESTION stamped before the last look"
check "$(woken se)" 0 "slept negative: a line older than the last look and the bound does not pass"
# a line that passed while the hub was busy still passes when it becomes idle, however late
oldmarker sf b0000006; FX rows "$FAKE_WD_ROWS" b0000006 "$(sid b0000006)" background busy "$R/cwd"
FX jline sf 2 "[elsewhere-hub-2] @hub QUESTION while the hub is busy"
check "$(woken sf)" 0 "busy: not woken now"
FX rows "$FAKE_WD_ROWS" b0000006 "$(sid b0000006)" background idle "$R/cwd"
check "$(AGENT_HUB_WATCHDOG_NOW=$(at 420) woken sf)" 1 "busy: …and the question is not lost 7 h later"
# …nor when it waited for a busy hub before the pause was set: the hub goes quiet 7 h later without having read it
bghub sg "$(sid b0000007)"; FX backdate sg 3000; FX rows "$FAKE_WD_ROWS" b0000007 "$(sid b0000007)" background busy "$R/cwd"
FX jline sg 2 "[elsewhere-hub-2] @hub QUESTION asked before the pause"
check "$(woken sg)" 0 "before the pause: the busy hub is not woken"
printf '{"by":"hub-4","at":"2026-10-14T17:52:51+03:00","until":null,"reason":"asleep"}\n' > "$R/sg/do-not-wake.json"
FX rows "$FAKE_WD_ROWS" b0000007 "$(sid b0000007)" background idle "$R/cwd"
check "$(AGENT_HUB_WATCHDOG_NOW=$(at 420) woken sg)" 1 "before the pause: …and the question passes the pause set 7 h later"

# the same while a successor's takeover is pending: the hub stage is not quiet yet and the wake rules do not run
bghub sj "$(sid b0000010)"; FX backdate sj 3000
printf '{"pending":{"id":"%s","n":5,"at":"%s"}}\n' "$(sid c0000001)" "$(at 0)" > "$R/sj/auto-handoff.json"
FX jline sj 2 "[elsewhere-hub-2] @hub QUESTION asked during a handoff"
check "$(woken sj)" 0 "pending handoff: nothing is started"
rm "$R/sj/auto-handoff.json"
printf '{"by":"hub-4","at":"2026-10-14T17:52:51+03:00","until":null,"reason":"asleep"}\n' > "$R/sj/do-not-wake.json"
check "$(AGENT_HUB_WATCHDOG_NOW=$(at 420) woken sj)" 1 "pending handoff: …the question still passes the pause set 7 h later"

# ---------------------------------------------------------------- a tick that fails on a stage keeps what was judged
# broken STAGE: one tick over the stage with a registry of a wrong shape, then the registry is put back
broken(){
  cp "$R/$1/roles.json" "$R/roles.kept"; printf '{"roles":{"hub":"not a record"}}\n' > "$R/$1/roles.json"
  WD run --stage "$1" > "$R/broken.out" 2>&1; cp "$R/roles.kept" "$R/$1/roles.json"
  grep -q 'state reset after' "$R/broken.out"; check $? 0 "failed tick ($1): control, the stage's tick did fail"
}
oldmarker sh b0000008; FX rows "$FAKE_WD_ROWS" b0000008 "$(sid b0000008)" background busy "$R/cwd"
FX jline sh 2 "[elsewhere-hub-2] @hub QUESTION seen before the failure"
check "$(woken sh)" 0 "failed tick: the busy hub is not woken"
broken sh
FX rows "$FAKE_WD_ROWS" b0000008 "$(sid b0000008)" background idle "$R/cwd"
check "$(AGENT_HUB_WATCHDOG_NOW=$(at 420) woken sh)" 1 "failed tick: a line already passed still passes 7 h later"
oldmarker si b0000009
AGENT_HUB_WATCHDOG_NOW=$(at -600) WD run --stage si > /dev/null 2>&1
AGENT_HUB_WATCHDOG_NOW=$(at -540) broken si
FX jline si 480 "[elsewhere-hub-2] @hub QUESTION written after the last good look"
check "$(woken si)" 1 "failed tick: the last good look is kept"
exit $fail
