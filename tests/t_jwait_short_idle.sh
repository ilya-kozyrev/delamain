#!/bin/bash
# The trial of short idle waits (AGENT_HUB_SHORT_IDLE_STAGES): NEXT WAIT of an idle hub with a large context names
# 50-minute segments, 8 h in total, only for a stage in the list. Off by default, and every other stage, a small or unknown
# context, a caller that is not the hub and a stage on `watchdog quiet` keep the usual form.
. "$(dirname "$0")/lib.sh"
new_home; R=$AGENT_HUB_HOME
export CLAUDE_CONFIG_DIR=$R/claude-home BASH_MAX_TIMEOUT_MS=43200000; unset AGENT_HUB_SHORT_IDLE_STAGES AGENT_HUB_WATCHDOG
mkdir -p "$CLAUDE_CONFIG_DIR/projects/p"
BIG=aaaaaaaa-0000-4000-8000-000000000001; SMALL=aaaaaaaa-0000-4000-8000-000000000002; NONE=aaaaaaaa-0000-4000-8000-000000000003
usage(){ printf '{"type":"assistant","message":{"model":"claude-opus-5-6","usage":{"input_tokens":1,"cache_read_input_tokens":%s,"cache_creation_input_tokens":0}}}\n' "$2" > "$CLAUDE_CONFIG_DIR/projects/p/$1.jsonl"; }
usage $BIG 100000; usage $SMALL 99999   # 100001 and exactly 100000 tokens
hub(){ mkdir -p "$R/$1/coordinator/work"; "$B/roles" set --stage "$1" hub "$2" --kind cli --tag hub-4 > /dev/null; }
hub trial $BIG; hub other $BIG; hub small $SMALL; hub nolog $NONE
for s in trial other small nolog; do "$B/jlog" --stage $s --tag exec-1 "an old line" > /dev/null; done   # a journal to baseline on
ALL='["trial", "small", "nolog"]'
# NW STAGE SID [jwait args…]: the NEXT WAIT line of a run that ends on its deadline at once
NW(){ local s=$1 sid=$2; shift 2; CLAUDE_CODE_SESSION_ID=$sid "$B/jwait" --journal --stage "$s" --tag hub-4 --tag hub --settle 0 --for 1s --caller hub-4 "$@" 2>/dev/null | grep '^NEXT WAIT'; }
is(){ printf '%s\n' "$1" | grep -qE -- "$2"; check $? 0 "$3 ($1)"; }
long(){ case "$1" in *idle-until*) r=1 ;; *"timeout 29100000: jwait "*" --for 480m") r=0 ;; *) r=1 ;; esac; check $r 0 "$2 ($1)"; }
seg(){ case "$1" in *"short idle waits"*"timeout 3300000: jwait "*" --idle-until "*" --for 50m") r=0 ;; *) r=1 ;; esac; check $r 0 "$2 ($1)"; }

long "$(NW trial $BIG)" "off by default: the long wait"
export AGENT_HUB_SHORT_IDLE_STAGES="$ALL"
out=$(NW trial $BIG); seg "$out" "a stage in the list, context above 100k: a 50-minute segment"
python3 - "$out" <<'PY'
import datetime as dt, re, sys
end = dt.datetime.fromisoformat(re.search(r"--idle-until (\S+)", sys.argv[1])[1])
left = (end - dt.datetime.now(dt.timezone.utc)).total_seconds()
sys.exit(0 if abs(left - 8 * 3600) < 60 else 1)
PY
check $? 0 "…the segments end 8 h from the first one"
long "$(NW other $BIG)" "negative: a stage outside the list sees no change"
long "$(NW small $SMALL)" "negative: a context of exactly 100k"
long "$(NW nolog $NONE)" "negative: an unknown context (no transcript)"
long "$(NW trial $SMALL)" "negative: a caller that is not the stage's hub"
"$B/watchdog" quiet --stage trial --reason test --for 1h > /dev/null
long "$(NW trial $BIG)" "negative: a stage on watchdog quiet"
"$B/watchdog" quiet --stage trial --clear > /dev/null
seg "$(AGENT_HUB_SHORT_IDLE_STAGES='other, trial' NW trial $BIG)" "the setting as a comma-separated string"
unset AGENT_HUB_SHORT_IDLE_STAGES; echo '{"AGENT_HUB_SHORT_IDLE_STAGES": ["trial"]}' > "$R/config.json"
seg "$(NW trial $BIG)" "the setting from the hub home's config.json"

# the end of the segments is carried along, trims the last one, and is not started anew without work
END=$(utc_iso 200)
is "$(NW trial $BIG --idle-until "$END")" "hub-4 --idle-until $END:00\+00:00 --for 50m$" "the end is carried to the next segment, once"
is "$(NW trial $BIG --idle-until "$(utc_iso 20)")" ' --for (19m|1[0-9]{3}s)$' "the last segment is trimmed to the end"
out=$(NW trial $BIG --idle-until "$(utc_iso -5)")
is "$out" 'no Monitor; ONE Bash run_in_background: true, timeout 29100000: jwait .* --idle-until [^ ]+ --for 480m$' "8 h are over: one long wait, the passed end kept"
# a delivered line starts a new count
"$B/jlog" --stage trial --tag exec-1 "DONE new work" > /dev/null
out=$(CLAUDE_CODE_SESSION_ID=$BIG "$B/jwait" --journal --stage trial --tag hub-4 --tag hub --hub-events --settle 0 --for 20s --caller hub-4 --idle-until "$(utc_iso -5)" 2>/dev/null)
case "$out" in *"DONE new work"*) r=0 ;; *) r=1 ;; esac; check $r 0 "setup: the line is delivered"
seg "$(echo "$out" | grep '^NEXT WAIT')" "a delivered line starts a new 8 h"
exit $fail
