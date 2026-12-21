#!/bin/bash
# Five-hour quota limit recovery across Claude bg/Desktop, Codex app/terminal, detached hubs, and headless Claude/Codex/agy agents.
. "$(dirname "$0")/lib.sh"
new_home; R=$AGENT_HUB_HOME
export AGENT_HUB_WATCHDOG=on AGENT_HUB_NOTIFY_LOCAL=off TZ=UTC
unset AGENT_HUB_WATCHDOG_NOW AGENT_HUB_NOTIFY_CMD AGENT_HUB_WATCHDOG_API_ERROR

# ================================================================ 1. Desktop bundle CLAUDE_BIN shim & auto-update recovery
H1=$R/home1; mkdir -p "$H1/Library/Application Support/Claude/claude-code/2.1.334/h1/claude.app/Contents/MacOS"
cat > "$H1/Library/Application Support/Claude/claude-code/2.1.334/h1/claude.app/Contents/MacOS/claude" <<'SH'
#!/bin/sh
if [ "$1" = "--version" ]; then echo "2.1.334 (Claude Code)"; exit 0; fi
echo '[]'
SH
chmod +x "$H1/Library/Application Support/Claude/claude-code/2.1.334/h1/claude.app/Contents/MacOS/claude"
FB1=$R/fakebin1; mkdir -p "$FB1"
cat > "$FB1/launchctl" <<'SH'
#!/bin/sh
exit 0
SH
cat > "$FB1/claude" <<'SH'
#!/bin/sh
if [ "$1" = "--version" ]; then echo "2.1.100 (Claude Code)"; exit 0; fi
echo '[]'
SH
chmod +x "$FB1/launchctl" "$FB1/claude"
SHIM_HOME=$R/home-shim; mkdir -p "$SHIM_HOME"
(
  export HOME="$H1" PATH="$FB1:$PATH" AGENT_HUB_HOME="$SHIM_HOME"
  unset CLAUDE_BIN CODEX_BIN
  "$B/watchdog" install --scheduler launchd > "$R/inst.out" 2>&1
)
check $? 0 "install with Desktop CLI newer than PATH exits 0"
SHIM="$SHIM_HOME/.state/watchdog/run.sh"
grep -qx "export CLAUDE_BIN=desktop" "$SHIM"; check $? 0 "watchdog install writes CLAUDE_BIN=desktop instead of versioned bundle path"

# Simulate Desktop auto-update removing 2.1.334 and installing 2.1.337
rm -rf "$H1/Library/Application Support/Claude/claude-code/2.1.334"
mkdir -p "$H1/Library/Application Support/Claude/claude-code/2.1.337/h2/claude.app/Contents/MacOS"
cat > "$H1/Library/Application Support/Claude/claude-code/2.1.337/h2/claude.app/Contents/MacOS/claude" <<'SH'
#!/bin/sh
if [ "$1" = "--version" ]; then echo "2.1.337 (Claude Code)"; exit 0; fi
echo '[]'
SH
chmod +x "$H1/Library/Application Support/Claude/claude-code/2.1.337/h2/claude.app/Contents/MacOS/claude"
python3 - "$B" "$H1" <<'PY'
import os, sys
from unittest.mock import patch
sys.path.insert(0, sys.argv[1])
import hubcore as hc
h1 = sys.argv[2]
with patch.dict(os.environ, {"HOME": h1, "CLAUDE_BIN": "desktop"}):
    cli = hc.find_claude(persist=False)
    assert cli and "2.1.337" in cli.path, cli
old = f"{h1}/Library/Application Support/Claude/claude-code/2.1.334/h1/claude.app/Contents/MacOS/claude"
with patch.dict(os.environ, {"HOME": h1, "CLAUDE_BIN": old}):
    cli = hc.find_claude(persist=False)
    assert cli and "2.1.337" in cli.path, cli
with patch.dict(os.environ, {"HOME": h1, "CLAUDE_BIN": "/nonexistent/claude"}):
    cli = hc.find_claude(persist=False)
    assert cli and cli.path == "/nonexistent/claude", cli
PY
check $? 0 "find_claude resolves CLAUDE_BIN=desktop and deleted Desktop bundle paths, while arbitrary nonexistent CLAUDE_BIN stays fail-closed"

# ================================================================ 2. quota_reset edge cases (same-minute skew, relative, 24h, ISO)
python3 - "$B" <<'PY'
import datetime as dt, sys
sys.path.insert(0, sys.argv[1])
import quota_reset as qr
tz = dt.timezone(dt.timedelta(hours=3))
# Same-minute clock skew must NOT wrap +24h
at = dt.datetime(2026, 12, 9, 18, 50, 15, tzinfo=tz)
r = qr.parse_reset_time(at, "You've hit your 5-hour limit · resets 6:50pm (Europe/Moscow)", tz)
r = r.astimezone(tz)
assert r.date() == dt.date(2026, 12, 9) and r.hour == 18 and r.minute == 50, r
# Relative duration for agy/Gemini
at2 = dt.datetime(2026, 12, 9, 16, 30, 0, tzinfo=tz)
r2 = qr.parse_reset_time(at2, "You have exhausted your capacity on this model. Your quota will reset after 2h20m.", tz)
assert r2 == dt.datetime(2026, 12, 9, 18, 50, 0, tzinfo=tz), r2
# Ordinal date + year wrap
at3 = dt.datetime(2026, 12, 9, 16, 30, 0, tzinfo=tz)
r3 = qr.parse_reset_time(at3, "You've hit your usage limit. try again at Dec 10th, 2026 11:21 AM.", tz)
assert r3 == dt.datetime(2026, 12, 10, 11, 21, 0, tzinfo=tz), r3
# 24h clock
r4 = qr.parse_reset_time(at2, "Quota resets 18:50 (Europe/Moscow)", tz)
assert r4 is not None and r4.astimezone(tz).hour == 18 and r4.astimezone(tz).minute == 50, r4
PY
check $? 0 "quota_reset handles same-minute skew, relative durations, ordinal dates, and 24h formats"

# ================================================================ 3. Claude bg hub + Desktop hub hold & post-reset behavior
export HOME=$R/home2; mkdir -p "$HOME"
export CLAUDE_CONFIG_DIR=$R/claude-home CLAUDE_SESSIONS_DIR=$R/desktop
export CLAUDE_BIN=$T/fake_claude_wd.py FAKE_WD_ROWS=$R/rows.json FAKE_WD_LOG=$R/claude.log
FB2=$R/fakebin2; mkdir -p "$FB2"; : > "$R/notify.log"
for n in osascript notify-send; do printf '#!/bin/sh\necho "local: $*" >> "%s"\n' "$R/notify.log" > "$FB2/$n"; chmod +x "$FB2/$n"; done
export PATH="$FB2:$PATH"
FX(){ python3 "$T/watchdog_fixture.py" "$@"; }

BG_SID=11111111-1111-4111-8111-111111111111
CWD=$R/cwd; mkdir -p "$CWD" "$R/sbg/coordinator/work"
"$B/roles" set --stage sbg hub "$BG_SID" --kind cli --tag hub-4 > /dev/null
FX hubfield sbg host bg; FX backdate sbg 180; FX job "$BG_SID" "$CWD"
FX rows "$FAKE_WD_ROWS" "${BG_SID:0:8}" "$BG_SID" background idle "$CWD"
mkdir -p "$CLAUDE_CONFIG_DIR/projects/p"
python3 - "$CLAUDE_CONFIG_DIR/projects/p/$BG_SID.jsonl" <<'PY'
import json, sys
rec = {"type": "assistant", "isSidechain": False, "timestamp": "2026-12-09T13:33:00+00:00", "error": "rate_limit",
       "isApiErrorMessage": True, "message": {"role": "assistant", "model": "<synthetic>",
       "content": [{"type": "text", "text": "You've hit your 5-hour limit · resets 6:50pm (Europe/Moscow)"}]}}
open(sys.argv[1], "w").write(json.dumps(rec) + "\n")
PY
FX jline sbg 16 "[exec-1] DONE finished task"
: > "$R/claude.log"; : > "$R/notify.log"
AGENT_HUB_TZ=Europe/Moscow AGENT_HUB_WATCHDOG_NOW="2026-12-09T17:19:00+03:00" "$B/watchdog" run --stage sbg > "$R/bg1.out" 2>&1
check $? 0 "claude-bg hold tick exits 0"
grep -q "not woken before 18:55" "$R/bg1.out"; check $? 0 "claude-bg is held before 18:55"
python3 - "$R/claude.log" <<'PY'
import json, sys
calls = [json.loads(l)["argv"] for l in open(sys.argv[1]) if l.strip()]
assert all(a[0] == "agents" for a in calls), calls
PY
check $? 0 "claude-bg makes zero stop/resume calls while window is closed"

: > "$R/claude.log"
AGENT_HUB_TZ=Europe/Moscow AGENT_HUB_WATCHDOG_NOW="2026-12-09T18:59:00+03:00" "$B/watchdog" run --stage sbg > "$R/bg2.out" 2>&1
check $? 0 "claude-bg post-reset tick exits 0"
grep -q "woke hub-4" "$R/bg2.out"; check $? 0 "claude-bg hub resumes automatically after 18:55 reset"
python3 - "$R/claude.log" <<'PY'
import json, sys
calls = [json.loads(l)["argv"] for l in open(sys.argv[1]) if l.strip()]
assert any("--resume" in a and "11111111-1111-4111-8111-111111111111" in a for a in calls), calls
PY
check $? 0 "claude-bg post-reset resumed the same session id"
AGENT_HUB_TZ=Europe/Moscow AGENT_HUB_WATCHDOG_NOW="2026-12-09T19:24:00+03:00" "$B/watchdog" run --stage sbg > "$R/bg3.out"
check "$(FX claude-calls "$R/claude.log" | grep -c '^resume ')" 1 "same Claude quota episode stays dispatched across ticks"
# The tick names the journal by the real day in its own zone (Moscow), which is ahead of the tests' UTC day after 21:00 UTC.
check "$(cat "$R/sbg/coordinator/work"/journal-*.md | grep -c 'paused on usage limit')" 1 "one dated quota pause in the stage journal"

# Invalid JSON/exit status must leave liveness unknown until a valid
# retry. Recover the same unlisted job when the second listing succeeds.
RETRY_SID=12121212-1212-4212-8212-121212121212
mkdir -p "$R/sretry/coordinator/work"
"$B/roles" set --stage sretry hub "$RETRY_SID" --kind cli --tag hub-7 > /dev/null
FX hubfield sretry host bg; FX backdate sretry 180; FX job "$RETRY_SID" "$CWD"
cp "$CLAUDE_CONFIG_DIR/projects/p/$BG_SID.jsonl" "$CLAUDE_CONFIG_DIR/projects/p/$RETRY_SID.jsonl"
FX rows "$FAKE_WD_ROWS"
cat > "$FB2/claude-retry" <<'SH'
#!/bin/sh
if [ "$1" = agents ] && [ ! -f "$TEST_LIST_RETRIED" ]; then
    touch "$TEST_LIST_RETRIED"
    printf '[]\n'
    exit 1
fi
exec "$TEST_CLAUDE" "$@"
SH
chmod +x "$FB2/claude-retry"
: > "$R/claude.log"
CLAUDE_BIN="$FB2/claude-retry" TEST_LIST_RETRIED="$R/list-retried" TEST_CLAUDE="$T/fake_claude_wd.py" \
  AGENT_HUB_WATCHDOG_NOW="2026-12-09T15:59:00Z" "$B/watchdog" run --stage sretry > "$R/retry.out"
if ! test -f "$R/list-retried" || ! grep -q "woke hub-7" "$R/retry.out"; then
  cat "$R/retry.out"
  check 1 0 "transient failed Claude listing is retried before waking the same job"
fi
check "$(FX claude-calls "$R/claude.log" | grep -c "^resume $RETRY_SID ")" 1 "Claude listing retry kept session identity"

# A real refusal with no deadline holds even when an addressed line waits.
printf '%s\n' '{"type":"assistant","isApiErrorMessage":true,"error":"rate_limit","timestamp":"2026-12-09T13:33:00Z"}' \
  > "$CLAUDE_CONFIG_DIR/projects/p/$RETRY_SID.jsonl"
FX jline sretry 30 "[exec-1] DONE waiting while reset is unknown"
: > "$R/claude.log"
AGENT_HUB_WATCHDOG_NOW="2026-12-09T16:19:00Z" "$B/watchdog" run --stage sretry > "$R/unknown.out"
grep -q 'reset unknown' "$R/unknown.out"
check $? 0 "unknown Claude reset is recorded as a pause"
check "$(FX claude-calls "$R/claude.log" | grep -c '^resume ')" 0 "unknown Claude reset makes zero resume calls"

# Desktop hub: held before 18:55, notify-only after 18:55
DSK_LOCAL=local_22222222-2222-4222-8222-222222222222
DSK_CLI=22222222-2222-4222-8222-222222222222
mkdir -p "$CLAUDE_SESSIONS_DIR/a/b" "$R/sdsk/coordinator/work"
printf '{"sessionId":"%s","cliSessionId":"%s","title":"Desk","isArchived":false}' "$DSK_LOCAL" "$DSK_CLI" > "$CLAUDE_SESSIONS_DIR/a/b/$DSK_LOCAL.json"
"$B/roles" set --stage sdsk hub "$DSK_LOCAL" --kind desktop --tag hub-1 > /dev/null
FX backdate sdsk 180
python3 - "$CLAUDE_CONFIG_DIR/projects/p/$DSK_CLI.jsonl" <<'PY'
import json, sys
rec = {"type": "assistant", "isSidechain": False, "timestamp": "2026-12-09T13:33:00+00:00", "error": "rate_limit",
       "isApiErrorMessage": True, "message": {"role": "assistant", "model": "<synthetic>",
       "content": [{"type": "text", "text": "You've hit your 5-hour limit · resets 6:50pm (Europe/Moscow)"}]}}
open(sys.argv[1], "w").write(json.dumps(rec) + "\n")
PY
: > "$R/claude.log"; : > "$R/notify.log"
AGENT_HUB_TZ=Europe/Moscow AGENT_HUB_WATCHDOG_NOW="2026-12-09T17:19:00+03:00" AGENT_HUB_NOTIFY_LOCAL=on "$B/watchdog" run --stage sdsk > "$R/dsk1.out" 2>&1
grep -q "not woken before 18:55" "$R/dsk1.out"; check $? 0 "Desktop hub held before 18:55"
check "$(wc -l < "$R/notify.log" | tr -d ' ')" 0 "Desktop hub sends no notification while window is closed"
AGENT_HUB_TZ=Europe/Moscow AGENT_HUB_WATCHDOG_NOW="2026-12-09T18:59:00+03:00" AGENT_HUB_NOTIFY_LOCAL=on "$B/watchdog" run --stage sdsk > "$R/dsk2.out" 2>&1
grep -q "a Desktop session cannot be woken from outside" "$R/dsk2.out" && grep -q "delamain: sdsk — usage limit reset, hub idle" "$R/notify.log"
check $? 0 "Desktop hub notifies once after reset and never attempts external resume"

# ================================================================ 4. Codex app hub + native-plan + terminal Codex hub
CX_DIR=$R/cx; mkdir -p "$CX_DIR/sessions" "$R/scx/coordinator/work" "$R/scxterm/coordinator/work"
CX_BIN=$R/fake_codex_wd.py
cat > "$CX_BIN" <<'PY'
#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
root = Path(os.environ["CX_FIXTURE"])
args = sys.argv[1:]
if args == ["app-server", "proxy"]:
    mode = (root / "mode").read_text().strip()
    first = json.loads(sys.stdin.readline())
    print(json.dumps({"id": first["id"], "result": {}}), flush=True)
    assert json.loads(sys.stdin.readline())["method"] == "initialized"
    req = json.loads(sys.stdin.readline())
    sid = req["params"]["threadId"]
    print(json.dumps({"id": req["id"], "result": {"thread": {"id": sid, "status": {"type": mode}}}}), flush=True)
    sys.stdin.read(); sys.exit(0)
with (root / "calls.jsonl").open("a") as f:
    f.write(json.dumps(args) + "\n")
if args[:1] == ["queue"]:
    print("Queued message for thread " + args[2]); sys.exit(0)
sys.exit("unexpected codex call: " + repr(args))
PY
chmod +x "$CX_BIN"
printf idle > "$CX_DIR/mode"
export CX_FIXTURE="$CX_DIR" CODEX_HOME="$CX_DIR" CODEX_BIN="$CX_BIN"
CX_SID="aaaaaaaa-1111-4111-8111-111111111111"
CX_TERM="bbbbbbbb-2222-4222-8222-222222222222"
python3 - "$B" "$R" "$CX_DIR" "$CX_SID" "$CX_TERM" "$CWD" <<'PY'
import datetime as dt, json, os, sys
sys.path.insert(0, sys.argv[1])
import hubcore as hc
root, cx, sid, term_sid, cwd = sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5], sys.argv[6]
tz = dt.timezone(dt.timedelta(hours=3))
err_t = dt.datetime(2026, 12, 9, 16, 33, 0, tzinfo=tz)
reset_t = dt.datetime(2026, 12, 9, 18, 50, 0, tzinfo=tz)
for stg, s_id, host in (("scx", sid, "codex-app"), ("scxterm", term_sid, "codex-cli")):
    hc.roles_save(stg, {"version": 1, "roles": {"hub": {
        "session": s_id, "cli_session_id": s_id, "engine": "codex", "host": host, "kind": "cli",
        "tag": "hub-1", "set_at": dt.datetime(2026, 12, 9, 14, 0, 0, tzinfo=tz).isoformat(), "cwd": cwd}}, "retired": []})
    j = hc.journal_path(stg, err_t.date()); j.parent.mkdir(parents=True, exist_ok=True)
    j.write_text("- 16:35 [exec-1] DONE pending line while quota closed\n" if host == "codex-app" else "")
    rollout = open(f"{cx}/sessions/rollout-{stg}.jsonl", "w")
    events = [
        {"type": "session_meta", "timestamp": "2026-12-09T11:00:00Z", "payload": {"id": s_id, "source": "vscode"}},
        {"type": "event_msg", "timestamp": "2026-12-09T13:30:00Z", "payload": {
            "type": "task_started", "turn_id": "t1", "started_at": int(dt.datetime(2026, 12, 9, 16, 30, 0, tzinfo=tz).timestamp())}},
        {"type": "event_msg", "timestamp": "2026-12-09T13:33:00Z", "payload": {
            "type": "token_count", "info": None, "rate_limits": {
                "primary": {"used_percent": 100.0, "window_minutes": 300, "resets_at": int(reset_t.timestamp())},
                "secondary": {"used_percent": 20.0, "window_minutes": 10080, "resets_at": int(reset_t.timestamp()) + 86400}}}},
        {"type": "event_msg", "timestamp": "2026-12-09T13:33:00Z", "payload": {
            "type": "task_complete", "turn_id": "t1",
            "started_at": int(dt.datetime(2026, 12, 9, 16, 30, 0, tzinfo=tz).timestamp()),
            "completed_at": int(err_t.timestamp()),
            "error": {"codex_error_info": "usage_limit_exceeded", "message": "You've hit your usage limit. Try again at 6:50 PM."}}},
    ]
    rollout.write("".join(json.dumps(e) + "\n" for e in events))
    rollout.close()
    os.utime(f"{cx}/sessions/rollout-{stg}.jsonl", (err_t.timestamp(), err_t.timestamp()))
PY

# Before reset (17:19 MSK): neither standalone watchdog nor native-plan may queue/emit candidates
: > "$R/notify.log"
AGENT_HUB_TZ=Europe/Moscow AGENT_HUB_WATCHDOG_NOW="2026-12-09T18:35:00+03:00" AGENT_HUB_WATCHDOG_API_ERROR=off AGENT_HUB_NOTIFY_LOCAL=on "$B/watchdog" run --stage scx > "$R/cx1.out" 2>&1
AGENT_HUB_TZ=Europe/Moscow AGENT_HUB_WATCHDOG_NOW="2026-12-09T17:19:00+03:00" AGENT_HUB_NOTIFY_LOCAL=on "$B/watchdog" run --stage scxterm > "$R/cxt1.out" 2>&1
NAT_PRE=$(AGENT_HUB_TZ=Europe/Moscow AGENT_HUB_WATCHDOG_NOW="2026-12-09T17:19:00+03:00" "$B/watchdog" native-plan --json --stage scx)
grep -q "not woken before 18:55" "$R/cx1.out" && grep -q "not woken before 18:55" "$R/cxt1.out"
check $? 0 "Codex app and terminal hubs are both held while 5h window is closed"
check "$([ -f "$CX_DIR/calls.jsonl" ] && wc -l < "$CX_DIR/calls.jsonl" | tr -d ' ' || echo 0)" 0 "codex-app: 0 queue calls while 5h window is closed"
check "$NAT_PRE" "[]" "codex native-plan holds while the window is closed"
AGENT_HUB_WATCHDOG_NOW="2026-12-09T15:59:00Z" "$B/watchdog" native-plan --json --stage scx > "$R/native-ready.json"
python3 - "$R/native-ready.json" "$CX_SID" <<'PYCODE'
import json, sys
c = json.load(open(sys.argv[1]))
assert len(c) == 1 and c[0]["session"] == sys.argv[2] and c[0]["reason"] == "R4", c
PYCODE
check $? 0 "native plan offers the original quota failure after reset"
check "$(wc -l < "$R/notify.log" | tr -d ' ')" 0 "Codex hubs send zero notifications while 5h window is closed"

# After reset (18:59 MSK): codex-app queues same thread; terminal Codex only notifies; fresh codex-app also yields native-plan R4 candidate when no lines wait
AGENT_HUB_TZ=Europe/Moscow AGENT_HUB_WATCHDOG_NOW="2026-12-09T18:59:00+03:00" "$B/watchdog" run --stage scx > "$R/cx2.out" 2>&1
if ! grep -q "woke hub-1 (.*queue --thread aaaaaaaa" "$R/cx2.out"; then
  cat "$R/cx2.out"
  check 1 0 "codex-app wakes via codex queue after reset"
fi
python3 - "$CX_DIR/calls.jsonl" "$CX_SID" <<'PY'
import json, sys
calls = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
assert len(calls) == 1 and calls[0][:3] == ["queue", "--thread", sys.argv[2]], calls
PY
check $? 0 "codex-app queued exact thread UUID once after reset"
AGENT_HUB_TZ=Europe/Moscow AGENT_HUB_WATCHDOG_NOW="2026-12-09T18:59:00+03:00" AGENT_HUB_NOTIFY_LOCAL=on "$B/watchdog" run --stage scxterm > "$R/cxt2.out" 2>&1
grep -q "terminal or unconfirmed Codex host" "$R/cxt2.out" && grep -q "delamain: scxterm" "$R/notify.log"
check $? 0 "terminal Codex hub stays notify-only after reset (never queued or exec-resumed)"
check "$(wc -l < "$CX_DIR/calls.jsonl" | tr -d ' ')" 1 "terminal Codex made zero queue calls"

# The accepted standalone dispatch fences a separate native consumer even
# if the App has not yet written a new rollout event.
NAT_POST=$(AGENT_HUB_WATCHDOG_NOW="2026-12-09T16:25:00Z" "$B/watchdog" native-plan --json --stage scx)
check "$NAT_POST" "[]" "standalone quota dispatch also fences native recovery"
AGENT_HUB_WATCHDOG_NOW="2026-12-09T16:25:00Z" "$B/watchdog" run --stage scx > "$R/cx3.out"
check "$(wc -l < "$CX_DIR/calls.jsonl" | tr -d ' ')" 1 "same Codex quota turn is queued only once"

# ================================================================ 5. Headless Claude, Codex, and agy workers + detached Codex hub
AG_CWD=$R/agcwd; mkdir -p "$AG_CWD" "$R/sag/coordinator/work"
echo "brief" > "$AG_CWD/b.md"
# The fake providers emit a reset from this clock. No metadata is modified.
eval "$(python3 - <<'PYCODE'
import datetime as dt, shlex
base = dt.datetime.now(dt.timezone.utc).replace(second=0, microsecond=0)
for key, mins in (("TEST_RESET", 40), ("TEST_PRE", 10), ("TEST_POST", 50), ("TEST_LATER", 75)):
    print(f"export {key}={shlex.quote((base + dt.timedelta(minutes=mins)).isoformat())}")
PYCODE
)"
# Fake claude/codex/agy that fail with 5h quota on spawn, then succeed on resume
CL_AG=$R/fake_cl_ag.py
cat > "$CL_AG" <<'PY'
#!/usr/bin/env python3
import datetime as dt, json, os, sys, time
argv = sys.argv[1:]
if argv == ["agents", "--json"]:
    print("[]"); sys.exit(0)
if argv == ["--version"]:
    print("2.1.337 (Claude Code)"); sys.exit(0)
def opt(n): return argv[argv.index(n) + 1] if n in argv else None
sid = opt("--session-id") or opt("--resume")
resume = "--resume" in argv
prompt = sys.stdin.read()
with open("cl_calls.jsonl", "a") as f:
    f.write(json.dumps({"resume": resume, "sid": sid, "prompt": prompt}) + "\n")
print(json.dumps({"type": "system", "subtype": "init", "session_id": sid, "model": "claude-sonnet-5-5"}), flush=True)
if not resume:
    if ready := os.environ.get("TEST_PAUSE"):
        deadline = time.monotonic() + 20
        while not os.path.exists(ready) and time.monotonic() < deadline:
            time.sleep(0.05)
        if not os.path.exists(ready):
            sys.exit("fixture inbox message was not queued")
    if failed_at := os.environ.get("TEST_UNKNOWN_RESET"):
        print(json.dumps({"type": "result", "subtype": "success", "is_error": True,
                          "timestamp": failed_at, "result": "You've hit your 5-hour limit"}), flush=True)
        sys.exit(1)
    if os.environ.get("TEST_STRUCTURED"):
        reset = dt.datetime.fromisoformat(os.environ["TEST_RESET"])
        print(json.dumps({"type": "rate_limit_event", "rate_limit_info": {
              "status": "rejected", "resetsAt": int(reset.timestamp())}}), flush=True)
        sys.exit(1)
    print(json.dumps({"type": "result", "subtype": "success", "is_error": True, "api_error_status": 429,
                      "num_turns": 1, "result": f"You've hit your 5-hour limit · resets at {os.environ['TEST_RESET']}"}), flush=True)
    sys.exit(1)
print(json.dumps({"type": "assistant", "message": {"id": "a1", "content": [{"type": "text", "text": "DONE resumed claude"}]}}), flush=True)
print(json.dumps({"type": "result", "subtype": "success", "is_error": False, "num_turns": 1, "result": "DONE resumed claude"}), flush=True)
PY
CX_AG=$R/fake_cx_ag.py
cat > "$CX_AG" <<'PY'
#!/usr/bin/env python3
import datetime as dt, json, os, sys, uuid
argv = sys.argv[1:]
if argv == ["--version"]:
    print("codex-cli 0.160.0"); sys.exit(0)
resume = len(argv) > 1 and argv[1] == "resume"
sid = argv[2] if resume else str(uuid.uuid4())
prompt = sys.stdin.read()
with open("cx_calls.jsonl", "a") as f:
    f.write(json.dumps({"resume": resume, "sid": sid, "prompt": prompt}) + "\n")
print(json.dumps({"type": "thread.started", "thread_id": sid}), flush=True)
print(json.dumps({"type": "turn.started"}), flush=True)
if not resume:
    clock = dt.datetime.fromisoformat(os.environ["TEST_RESET"]).strftime("%I:%M %p")
    print(json.dumps({"type": "turn.failed", "error": {"codex_error_info": "usage_limit_exceeded",
          "message": f"You've hit your usage limit. Try again at {clock}."}}), flush=True)
    sys.exit(1)
print(json.dumps({"type": "item.completed", "item": {"id": "m1", "type": "agent_message", "text": "DONE resumed codex"}}), flush=True)
print(json.dumps({"type": "turn.completed", "usage": {"input_tokens": 10, "output_tokens": 5}}), flush=True)
PY
AGY_AG=$R/fake_agy_ag.py
cat > "$AGY_AG" <<'PY'
#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
args = sys.argv[1:]
if args == ["--version"]:
    print("1.5.27"); sys.exit(0)
if args == ["models"]:
    print("gemini-4-hydrogen-low\tGemini 4 Hydrogen (Low)"); sys.exit(0)
if args == ["usage", "--json"]:
    sys.exit(1)
ws = Path(args[args.index("--add-dir") + 1])
hook = ws / ".agents" / "hooks.json"
if "/hooks" in args:
    cfg = json.loads(hook.read_text())["delamain-board-locks"]
    reg = [dict(cfg, name="delamain-board-locks", source=str(hook), actions=[
        {**h["hooks"][0], "matcher": h["matcher"], "event": "PreToolUse"} for h in cfg["PreToolUse"]])]
    print(json.dumps({"command": {"data": {"hooks": reg}}})); sys.exit(0)
resume = "--conversation" in args
sid = args[args.index("--conversation") + 1] if resume else "44444444-4444-4444-8444-444444444444"
frame = json.load(sys.stdin)
with open("agy_calls.jsonl", "a") as f:
    f.write(json.dumps({"resume": resume, "sid": sid, "prompt": frame["message"]["content"]}) + "\n")
print(json.dumps({"event": "init", "conversation_id": sid, "init": {"model": "gemini-4-hydrogen-low"}}), flush=True)
if not resume:
    print(json.dumps({"event": "result", "conversation_id": sid, "result": {
        "conversation_id": sid, "status": "FAILED",
        "error": {"code": 429, "status": "RESOURCE_EXHAUSTED",
                  "message": "Quota exceeded", "reset_time": os.environ["TEST_RESET"]},
        "num_turns": 1}}), flush=True)
    sys.exit(1)
print(json.dumps({"event": "step_update", "conversation_id": sid, "step_update": {
    "conversation_id": sid, "step_index": 1, "step_type": "agent_response", "state": "DONE", "text_delta": "DONE resumed agy"}}), flush=True)
print(json.dumps({"event": "result", "conversation_id": sid, "result": {
    "conversation_id": sid, "status": "SUCCESS", "response": "DONE resumed agy", "num_turns": 1}}), flush=True)
PY
chmod +x "$CL_AG" "$CX_AG" "$AGY_AG"

# Set up Desktop hub on stage sag so hub cannot be woken, proving headless workers recover independently
DSK2=local_33333333-3333-4333-8333-333333333333
DSK2_CLI=33333333-3333-4333-8333-333333333333
printf '{"sessionId":"%s","cliSessionId":"%s","title":"Desk2","isArchived":false}' "$DSK2" "$DSK2_CLI" > "$CLAUDE_SESSIONS_DIR/a/b/$DSK2.json"
"$B/roles" set --stage sag hub "$DSK2" --kind desktop --tag hub-1 > /dev/null
export CLAUDE_BIN="$CL_AG" CODEX_BIN="$CX_AG" AGENT_HUB_AGY_BIN="$AGY_AG"
(
  cd "$AG_CWD"
  TEST_PAUSE="$R/queued-inbox" TEST_STRUCTURED=1 "$B/agent" spawn --stage sag --role cl-w --cwd "$AG_CWD" --engine claude --model sonnet --brief "$AG_CWD/b.md" > "$R/sp-cl.out" 2>&1
  "$B/agent" send --stage sag cl-w "queued before refusal" > "$R/queue.out" && touch "$R/queued-inbox"
  "$B/agent" spawn --stage sag --role cx-w --cwd "$AG_CWD" --engine codex --sandbox danger-full-access --brief "$AG_CWD/b.md" > "$R/sp-cx.out" 2>&1 || true
  "$B/agent" spawn --stage sag --role agy-w --cwd "$AG_CWD" --engine agy --model gemini-4-hydrogen-low --reason "test agy" --brief "$AG_CWD/b.md" > "$R/sp-agy.out" 2>&1 || true
  "$B/agent" spawn --stage sag --role stopped-w --cwd "$AG_CWD" --engine claude --model sonnet --brief "$AG_CWD/b.md" > "$R/sp-st.out" 2>&1 || true
  "$B/agent" spawn --stage sag --role retired-w --cwd "$AG_CWD" --engine claude --model sonnet --brief "$AG_CWD/b.md" > "$R/sp-ret.out" 2>&1 || true
)
# Wait for initial runs + exit-note to finish
for r in cl-w cx-w agy-w stopped-w retired-w; do
  for i in $(seq 1 80); do
    grep -q "EXIT $r: LIMIT" "$(echo "$R/sag/coordinator/work/journal-"*.md)" 2>/dev/null && break
    sleep 0.1
  done
done
python3 - "$R/sag/agents" "$TEST_RESET" <<'PYCODE'
import datetime as dt, json, sys
from pathlib import Path
expected = dt.datetime.fromisoformat(sys.argv[2])
for role in ("cl-w", "cx-w", "agy-w"):
    meta = json.loads((Path(sys.argv[1]) / role / "meta.json").read_text())
    assert dt.datetime.fromisoformat(meta["runs"][-1]["limit_exit"]["reset_at"]) == expected, meta["runs"][-1]
    if role == "cl-w":
        assert meta["inbox_unread"][0]["msg"] == "queued before refusal"
PYCODE
check $? 0 "actual exits record the exact reset, including a Claude refusal without result"
"$B/agent" send --stage sag cx-w "before reset" > "$R/early-send.out" 2>&1
check $? 1 "manual send obeys the quota hold"
grep -q "usage limit held until" "$R/early-send.out"
check $? 0 "early send reports the quota hold"

# Owner stops stopped-w and retires retired-w; neither may ever be resumed!
"$B/agent" stop --stage sag stopped-w > /dev/null
"$B/roles" retire --stage sag retired-w --note "done" > /dev/null

# Recovery is independent of hub presence.
"$B/roles" retire --stage sag hub --note "test worker-only stage" > /dev/null

# Before reset there are no resumes.
AGENT_HUB_WATCHDOG_NOW="$TEST_PRE" "$B/watchdog" run --stage sag > "$R/ag1.out" 2>&1
for r in cl-w cx-w agy-w; do
  grep -q "$r hit the usage limit: not resumed before" "$R/ag1.out"
  check $? 0 "headless $r held before reset"
done
check "$(wc -l < "$AG_CWD/cl_calls.jsonl" | tr -d ' ')" 3 "zero Claude resumes while closed (only 3 initial spawns: cl-w, stopped-w, retired-w)"
check "$(wc -l < "$AG_CWD/cx_calls.jsonl" | tr -d ' ')" 1 "zero Codex resumes while closed"
check "$(wc -l < "$AG_CWD/agy_calls.jsonl" | tr -d ' ')" 1 "zero agy resumes while closed"

# Quiet stage blocks resume even after reset
"$B/watchdog" quiet --stage sag --reason "owner pause" --for 8h > /dev/null
AGENT_HUB_WATCHDOG_NOW="$TEST_POST" "$B/watchdog" run --stage sag > "$R/agq.out" 2>&1
check "$(wc -l < "$AG_CWD/cl_calls.jsonl" | tr -d ' ')" 3 "quiet stage skips headless resume"
"$B/watchdog" quiet --stage sag --clear > /dev/null

# After reset: active cl-w, cx-w, agy-w resume; stopped-w and retired-w stay stopped!
AGENT_HUB_WATCHDOG_NOW="$TEST_POST" "$B/watchdog" run --stage sag > "$R/ag2.out" 2>&1
check $? 0 "post-reset worker resume tick exits 0"
for r in cl-w cx-w agy-w; do
  grep -q "resumed $r (agent send --stage sag $r): usage limit reset" "$R/ag2.out"
  check $? 0 "headless $r resumed automatically after reset"
done
! grep -q "stopped-w" "$R/ag2.out" && ! grep -q "retired-w" "$R/ag2.out"
check $? 0 "stopped and retired agents are never restarted"
# Wait for resumed runs to finish and verify exact call counts (only cl-w resumed among Claude agents)
for i in $(seq 1 80); do
  [ "$(wc -l < "$AG_CWD/cl_calls.jsonl" | tr -d ' ')" -ge 4 ] && [ "$(wc -l < "$AG_CWD/cx_calls.jsonl" | tr -d ' ')" -ge 2 ] && [ "$(wc -l < "$AG_CWD/agy_calls.jsonl" | tr -d ' ')" -ge 2 ] && break
  sleep 0.1
done
check "$(wc -l < "$AG_CWD/cl_calls.jsonl" | tr -d ' ')" 4 "exactly 1 Claude resume (stopped-w and retired-w excluded)"
check "$(wc -l < "$AG_CWD/cx_calls.jsonl" | tr -d ' ')" 2 "exactly 1 Codex resume"
check "$(wc -l < "$AG_CWD/agy_calls.jsonl" | tr -d ' ')" 2 "exactly 1 agy resume"
# Wait for resumed runs to exit, then a second tick does NOT re-resume finished agents
sleep 0.5
AGENT_HUB_WATCHDOG_NOW="$TEST_LATER" "$B/watchdog" run --stage sag > "$R/ag3.out" 2>&1
check "$(wc -l < "$AG_CWD/cl_calls.jsonl" | tr -d ' ')" 4 "finished agent is not re-resumed on next tick"

# Detached Codex hub: held while closed, woken after reset
DCX_CWD=$R/dcxcwd; mkdir -p "$DCX_CWD" "$R/sdcx/coordinator/work"; echo "hub brief" > "$DCX_CWD/b.md"
(
  cd "$DCX_CWD"
  "$B/agent" spawn --stage sdcx --role hub-codex --tag hub-codex --cwd "$DCX_CWD" --engine codex --sandbox danger-full-access --brief "$DCX_CWD/b.md" > "$R/sp-dcx.out" 2>&1 || true
)
for i in $(seq 1 80); do
  grep -q "EXIT hub-codex: LIMIT" "$R/sdcx/coordinator/work/journal-"*.md 2>/dev/null && break
  sleep 0.1
done
DCX_SID=$(python3 -c "import json; print(json.load(open('$R/sdcx/agents/hub-codex/meta.json'))['session_id'])")
"$B/roles" set --stage sdcx hub "$DCX_SID" --kind cli --tag hub-codex > /dev/null
AGENT_HUB_WATCHDOG_NOW="$TEST_PRE" "$B/watchdog" run --stage sdcx > "$R/dcx1.out" 2>&1
grep -q "not woken before" "$R/dcx1.out"
check $? 0 "detached Codex hub held while closed"
check "$(wc -l < "$DCX_CWD/cx_calls.jsonl" | tr -d ' ')" 1 "detached Codex hub made zero resume calls while closed"
AGENT_HUB_WATCHDOG_NOW="$TEST_POST" "$B/watchdog" run --stage sdcx > "$R/dcx2.out" 2>&1
grep -q "woke hub-codex (agent send --stage sdcx hub-codex" "$R/dcx2.out"
check $? 0 "detached Codex hub resumed via agent send after reset"
check "$(wc -l < "$DCX_CWD/cx_calls.jsonl" | tr -d ' ')" 2 "detached Codex hub ran exactly once after reset"
python3 - "$AG_CWD" <<'PYCODE'
import json, sys
from pathlib import Path
for name in ("cl", "cx", "agy"):
    calls = [json.loads(line) for line in (Path(sys.argv[1]) / f"{name}_calls.jsonl").read_text().splitlines()]
    assert calls[-1]["resume"] and calls[-1]["sid"] == calls[0]["sid"], calls
    if name == "cl":
        assert calls[-1]["prompt"].count("queued before refusal") == 1, calls[-1]
PYCODE
check $? 0 "all engines resume the original session, including the unread inbox message"
# Even an explicit operator send waits for the verifiable reset. Test
# against an earlier refusal emitted by the fake provider. Keep this
# account timeline separate from the other fixtures' later refusals.
ORIGINAL_TEST_HOME=$AGENT_HUB_HOME
new_home
MANUAL_CWD=$R/manual; mkdir -p "$MANUAL_CWD"
echo "Continue the original work." > "$MANUAL_CWD/b.md"
TEST_PAUSE="$R/queued-manual" TEST_UNKNOWN_RESET="$(utc_iso -20)Z" "$B/agent" spawn --stage smanual \
  --role worker --cwd "$MANUAL_CWD" --engine claude --model sonnet --brief "$MANUAL_CWD/b.md" > "$R/manual-start.out" 2>&1
check $? 0 "spawn worker whose provider did not name the reset"
"$B/agent" send --stage smanual worker "queued while the worker was running" > "$R/manual-queue.out" && touch "$R/queued-manual"
for i in $(seq 1 80); do
  grep -q 'worker: LIMIT, reset unknown' "$(journal smanual)" 2>/dev/null && break
  sleep 0.1
done
"$B/agent" send --stage smanual worker "unknown deadline" > "$R/manual-unknown.out" 2>&1
check $? 1 "plain send refuses to guess an unknown reset"
"$B/agent" send --stage smanual --quota-reset-at "$(utc_iso 10)Z" worker "too early" > "$R/manual-early.out" 2>&1
check $? 1 "operator timestamp in the future does not allow an early launch"
"$B/agent" send --stage smanual --quota-reset-at "$(utc_iso -40)Z" worker "reset before the refusal" > "$R/manual-old.out" 2>&1
check $? 2 "operator timestamp older than the refusal is rejected"
if "$B/agent" send --stage smanual --quota-reset-at "$(utc_iso -10)Z" worker "confirmed provider reset" > "$R/manual-ok.out" 2>&1; then
  check 0 0 "verified elapsed reset allows an explicit send"
else
  cat "$R/manual-ok.out"
  check 1 0 "verified elapsed reset allows an explicit send"
fi
python3 - "$MANUAL_CWD/cl_calls.jsonl" <<'PYCODE'
import json, sys
first, second = [json.loads(line) for line in open(sys.argv[1])]
assert not first["resume"] and second["resume"] and first["sid"] == second["sid"]
assert second["prompt"].count("queued while the worker was running") == 1
assert "confirmed provider reset" in second["prompt"]
PYCODE
check $? 0 "manual confirmation resumes the same session and keeps its unread message"
export AGENT_HUB_HOME=$ORIGINAL_TEST_HOME

python3 "$T/watchdog_quota_edges.py" "$B"
check $? 0 "quota evidence, ambiguity and final executor and Codex dispatch guards"
exit $fail
