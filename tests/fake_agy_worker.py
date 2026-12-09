#!/usr/bin/env python3
"""Stand-in CLI using the two real agy 1.5.27 invocations in the worker fixture."""
import datetime as dt
import json
import os
import re
from pathlib import Path
import subprocess
import sys
import time

args = sys.argv[1:]
if args == ["--version"]:
    print(os.environ.get("FAKE_AGY_VERSION", "1.5.27"))
    sys.exit(0)

if args == ["models"]:
    if os.environ.get("FAKE_AGY_NO_CATALOG"):
        sys.exit(1)
    print("gemini-4-hydrogen-low\tGemini 4 Hydrogen (Low)")
    print("gemini-4-neon-xhigh\tGemini 4 Neon (XHigh)")
    print("gemini-4-carbon-medium\tGemini 4 Carbon (Medium)")
    sys.exit(0)

if args == ["usage", "--json"]:
    if os.environ.get("FAKE_AGY_NO_QUOTA"):
        sys.exit(1)
    now = dt.datetime.now(dt.timezone.utc)
    buckets = [{"id": name, "remaining_fraction": left, "reset_time": (now + remaining).isoformat()}
               for name, left, remaining in (("gemini-weekly", .43, dt.timedelta(days=2)),
                                             ("gemini-5h", .81, dt.timedelta(hours=3)))]
    print(json.dumps({"command": {"data": {"groups": [{"buckets": buckets}]}}}))
    sys.exit(0)

workspace = Path(args[args.index("--add-dir") + 1])
hook = workspace / ".agents" / "hooks.json"
assert workspace.name.startswith("agy-hooks-")
assert all(p.stat().st_mode & 0o222 == 0 for p in (workspace, hook.parent, hook))
config = json.loads(hook.read_text())["delamain-board-locks"]
registered = [dict(config, name="delamain-board-locks", source=str(hook), actions=[
    {**h["hooks"][0], "matcher": h["matcher"], "event": "PreToolUse"} for h in config["PreToolUse"]])]
if "/hooks" in args:
    if os.environ.get("FAKE_AGY_NO_HOOK"):
        registered[0]["enabled"] = False
    if os.environ.get("FAKE_AGY_MODIFY_HOOK"):
        hook.chmod(0o600)
        hook.write_bytes(hook.read_bytes() + b"\n")
    print(json.dumps({"command": {"data": {"hooks": registered}}}))
    sys.exit(0)

assert "--dangerously-skip-permissions" in args and "--sandbox" not in args and "--mode" not in args
assert json.loads(args[args.index("--settings") + 1]) == {"enableTerminalSandbox": False}
assert args[args.index("--model") + 1] == "gemini-4-hydrogen-low"
for flag in ("--input-format", "--output-format"):
    assert args[args.index(flag) + 1] == "stream-json"
frame = json.load(sys.stdin)
assert frame["event"] == "user" and isinstance(frame["message"]["content"], str)
assert not any("PRIVATE-BRIEF" in arg or "PRIVATE-FOLLOWUP" in arg for arg in args)
rows = list(map(json.loads, (Path(__file__).parent / "fixtures" / "agy-worker-1.5.27.jsonl").read_text().splitlines()))
sid = rows[0]["conversation_id"]
resuming = "--conversation" in args
assert not resuming or args[args.index("--conversation") + 1] == sid
assert ("PRIVATE-FOLLOWUP" if resuming else "PRIVATE-BRIEF") in frame["message"]["content"]
turns = [i for i, row in enumerate(rows) if row["event"] == "init"]
events = rows[turns[1]:] if resuming else rows[:turns[1]]
print(json.dumps(events[0]), flush=True)
if os.environ.get("FAKE_AGY_STOP"):
    time.sleep(120)
if not resuming and os.environ.get("FAKE_AGY_CHECK_LOCK"):
    action = registered[0]["actions"][0]
    command = action["command"]
    for name, field, cmd, expected in (("run_command", "CommandLine", "touch denied.txt", "deny"),
                                        ("run_command", "CommandLine", "touch allowed.txt", "allow"),
                                        ("send_command_input", "Input", "touch denied.txt\n", "deny"),
                                        ("send_command_input", "Input", "true\n", "allow"),
                                        ("send_command_input", "Input", "pkill -f fixture-only\n", "deny")):
        event = {"conversationId": sid, "cwd": os.getcwd(), "toolCall": {"name": name, "args": {field: cmd}}}
        decision = json.loads(subprocess.check_output(command, input=json.dumps(event), text=True, shell=True))
        assert decision["decision"] == expected, decision
    assert re.fullmatch(action["matcher"], "manage_task")
    event = {"conversationId": sid, "cwd": os.getcwd(),
             "toolCall": {"name": "manage_task", "args": {"Action": "send_input", "Input": "touch denied.txt\n"}}}
    decision = json.loads(subprocess.check_output(command, input=json.dumps(event), text=True, shell=True))
    assert decision["decision"] == "deny", decision
    subprocess.run([os.environ["HUB_BIN"] + "/jlog", "@hub DONE mock agy wrote a status line"], check=True,
                   stdout=subprocess.DEVNULL)
for row in events[1:]:
    print(json.dumps(row), flush=True)
