#!/bin/bash
. "$(dirname "$0")/lib.sh"
new_home
cd "$AGENT_HUB_HOME" || exit 1
python3 - "$B" <<'PY'
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time

sys.path.insert(0, sys.argv[1])
from agy_worker import HOOK_COMMAND

root = Path(sys.argv[1]).parent
repo = Path.cwd() / "repo"
config = repo / ".agent-hub"
config.mkdir(parents=True)
(config / "lock-rules.json").write_text(json.dumps({"rules": [{"match": "touch protected.txt", "kinds": ["fixture"]}]}))
env = dict(os.environ, HUB_BIN=sys.argv[1], AGENT_SESSION_ID="owner", HUB_TAG="guard-test")
subprocess.run([str(root / "bin/lock"), "take", "fixture", "--repo", "*", "--until", "+1h", "--why", "fixture"],
               check=True, env=env, cwd=repo, stdout=subprocess.DEVNULL)


def event(name="run_command", args=None, conversation="guest", owner=None):
    if args is None:
        args = {"CommandLine": "true"}
    return json.dumps({"cwd": str(repo), "conversationId": conversation, "rootConversationId": owner,
                       "toolCall": {"name": name, "args": args}})


def decision(payload, opts=env, timeout=12):
    result = subprocess.run(["/bin/sh", "-c", HOOK_COMMAND], input=payload, text=True, capture_output=True,
                            timeout=timeout, env=opts, cwd=repo)
    assert result.returncode == 0, (result.returncode, result.stderr)
    return json.loads(result.stdout)


assert decision(event()) == {"decision": "allow"}
assert decision(event(args={}))["decision"] == "deny"
assert "board_locks" in decision(event("send_command_input", {"Input": "touch protected.txt\n"}))["reason"]
assert decision(event("send_command_input", {"Input": "touch protected.txt\n"}, owner="owner")) == {"decision": "allow"}
assert decision(event("send_command_input", {}, owner="owner"))["decision"] == "deny"
assert "kill guard" in decision(event(args={"CommandLine": "pkill -f fixture-only"}, owner="owner"))["reason"]
for action in ("list", "status", "kill"):
    assert decision(event("manage_task", {"Action": action})) == {"decision": "allow"}, action
assert decision(event("manage_task", {"Action": "unknown"}))["decision"] == "deny"
assert decision(event("manage_task", {"Action": "send_input"}))["decision"] == "deny"
assert "board_locks" in decision(event("manage_task", {"Action": "send_input", "Input": "touch protected.txt\n"},
                                      conversation="child", owner="other"))["reason"]
assert "kill guard" in decision(event("manage_task", {"Action": "send_input", "Input": "pkill -f fixture-only\n"},
                                     conversation="child", owner="other"))["reason"]
for name, args in (("send_command_input", {}), ("manage_task", {"Action": "send_input"})):
    for data in ("", " \t\r\n", "\x03", "\x04"):
        assert decision(event(name, dict(args, Input=data))) == {"decision": "allow"}, (name, data)
    for data in ("\x1c", "touch protected.txt\x03"):
        assert decision(event(name, dict(args, Input=data)))["decision"] == "deny", (name, data)
assert decision(event("send_command_input", {"Terminate": True})) == {"decision": "allow"}
assert decision(event("send_command_input", {"Terminate": True, "Input": " \n"})) == {"decision": "allow"}
assert decision(event("send_command_input", {"Terminate": True, "Input": "touch protected.txt"}))["decision"] == "deny"
audit = [json.loads(line) for line in (Path.cwd() / ".state/guard-decisions.jsonl").read_text().splitlines()]
assert any(r["session"] == "guest" and r["program"] == "touch" for r in audit), audit
assert any(r["session"] == "owner" and r["program"] == "pkill" for r in audit), audit
assert any(r["session"] == "other" and r["program"] == "pkill" for r in audit), audit
assert "fixture-only" not in json.dumps(audit)
print("PASS agy shell adapter, root identity, board lock, kill guard and audit fields")
print("PASS task actions, blank terminal input and stopping an owned task")

broken = Path.cwd() / "broken"
(broken / "hooks").mkdir(parents=True)
(broken / "bin").mkdir()
shutil.copyfile(root / "hooks/agy-guard.sh", broken / "hooks/agy-guard.sh")
runner = broken / "bin/run-python"
opts = dict(env, HUB_BIN=str(runner.parent))
for operation in ("exit 1", "exit 0", "printf '{'", "exec /bin/sleep 30"):
    runner.write_text(f"#!/bin/sh\n{operation}\n")
    runner.chmod(0o700)
    started = time.monotonic()
    assert decision(event(), opts)["decision"] == "deny", operation
    assert time.monotonic() - started < 12, operation
    print(f"PASS wrapper returns valid denial on {operation}")

shutil.copyfile(root / "bin/run-python", runner)
shutil.copymode(root / "bin/run-python", runner)
shutil.copyfile(root / "hooks/failsafe.py", broken / "hooks/failsafe.py")
shutil.copyfile(root / "hooks/agy_guard.py", broken / "hooks/agy_guard.py")
assert "could not evaluate" in decision(event(), opts)["reason"]
print("PASS import failure returns a fail-closed answer")

# Hold stdin open so json.load cannot complete. The Python deadline should answer first.
with subprocess.Popen(["/bin/sh", "-c", HOOK_COMMAND], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                      stderr=subprocess.DEVNULL, env=dict(env, AGENT_HUB_HOOK_DEADLINE_S="0.1"), cwd=repo) as proc:
    assert proc.wait(timeout=3) == 0
    assert json.load(proc.stdout)["decision"] == "deny"
print("PASS Python deadline closes the hook before the CLI timeout")
PY
check $? 0 "Antigravity shell guard decisions"
exit "$fail"
