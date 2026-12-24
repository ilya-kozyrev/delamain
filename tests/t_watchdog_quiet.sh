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
exit $fail
