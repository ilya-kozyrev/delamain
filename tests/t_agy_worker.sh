#!/bin/bash
. "$(dirname "$0")/lib.sh"
new_home
cd "$AGENT_HUB_HOME" || exit 1
export HUB_STAGE=gemini-run HUB_TAG=hub-1 AGENT_HUB_AGY_BIN="$T/fake_agy_worker.py" AGENT_HUB_ENGINE=codex
printf '%s\n' '{"AGENT_HUB_ENGINE":"codex"}' > config.json
mkdir -p repo/.agent-hub
git -C repo init -q || exit 1
printf '%s\n' '# PRIVATE-BRIEF' > brief.md
printf '%s\n' '{"rules":[{"match":"touch denied.txt","kinds":["smoke-write"]}]}' > repo/.agent-hub/lock-rules.json
export AGENT_HUB_SPAWN_HOLD=off
spawn(){ "$B/agent" spawn --role "$1" --engine agy --cwd repo --brief brief.md --task-class mechanical "${@:2}"; }
dry(){ spawn dry --dry-run --reason fixture "$@" > dry.out 2>&1; }
dry --model hydrogen --effort low
check $? 0 'dry-run resolves a family and checks the catalog and hook'
grep -q 'would start on agy (gemini-4-hydrogen-low/low' dry.out && grep -q 'Gemini 7d.*43.00% remaining' dry.out &&
    grep -q 'Gemini 5h.*81.00% remaining' dry.out
check $? 0 'dry-run names the exact model and both shared quota windows'
dry --model neon --effort xhigh
check $? 0 'Neon XHigh can be selected'
dry --model gemini-4-carbon-medium
check $? 0 'Carbon and an effort embedded in a full ID can be selected'
dry --model gemini-4-hydrogen-low --effort medium
check $? 2 'conflicting --effort and model ID are refused'
dry --model gemini-4-hydrogen-max
check $? 2 'valid spelling absent from agy models is refused'
FAKE_AGY_NO_CATALOG=1 dry --model hydrogen --effort low
check $? 1 'unreadable model catalog is refused'
spawn dry --dry-run --model gemini-4-hydrogen-low > dry.out 2>&1
check $? 2 'changing from the configured engine requires --reason'
dry --model gemini-4-hydrogen-low --permission-mode acceptEdits
check $? 2 'restricted permission mode is refused for an agy executor'
FAKE_AGY_VERSION=1.5.26 dry --model gemini-4-hydrogen-low
check $? 1 'agy below 1.5.27 is refused'
grep -q 'requires agy 1.5.27.*found 1.5.26' dry.out
check $? 0 'the version refusal names the floor and installed version'
DELAMAIN_PYTHON="$AGENT_HUB_HOME/no-python" dry --model gemini-4-hydrogen-low
check $? 1 'a listed hook whose command cannot allow is refused'
grep -q 'failed its allow control.*failed before returning a decision.*run-python' dry.out
check $? 0 'preflight includes the handler reason and stderr'
cp repo/.agent-hub/lock-rules.json good-rules.json
printf '{' > repo/.agent-hub/lock-rules.json
dry --model gemini-4-hydrogen-low
check $? 1 'spawn refuses a repository with unreadable lock rules'
grep -q 'failed its allow control.*could not load the applicable board lock rules.*lock-rules.json' dry.out
check $? 0 'spawn names the unreadable file and the failed allow control'
cp good-rules.json repo/.agent-hub/lock-rules.json
FAKE_AGY_MODIFY_HOOK=1 dry --model gemini-4-hydrogen-low
check $? 1 'an altered per-run hook copy is refused even when the CLI lists it'
grep -q 'differs from the shipped configuration' dry.out
check $? 0 'hook copy verification reports the difference'
FAKE_AGY_NO_HOOK=1 dry --model gemini-4-hydrogen-low
check $? 1 'an undiscovered hook blocks launch in a repository with lock rules'
grep -q 'shell lock enforcement is unverified' dry.out
check $? 0 'lock refusal explains the guard failure'
FAKE_AGY_NO_HOOK=1 dry --model gemini-4-hydrogen-low --allow-unguarded-agy
check $? 0 'explicit override with a reason permits the launch'
test ! -e "$AGENT_HUB_HOME/$HUB_STAGE/agents"
check $? 0 'dry-run and refusal did not create an agent'
FAKE_AGY_NO_QUOTA=1 dry --model gemini-4-hydrogen-low
grep -q 'Gemini quota (shared): weekly and 5h remaining unknown' dry.out
check $? 0 'unavailable quota is reported as unknown'

(cd repo && AGENT_SESSION_ID=smoke-holder "$B/lock" take smoke-write --until +1h --why fixture --repo '*' >/dev/null)
check $? 0 'the deny control has an active lock owned by another session'
FAKE_AGY_CHECK_LOCK=1 spawn hydrogen --model gemini-4-hydrogen-low --reason fixture > spawn.out 2>&1
check $? 0 'detached spawn sends a single NDJSON prompt; descriptor includes the bundled lock hook'
D="$AGENT_HUB_HOME/$HUB_STAGE/agents/hydrogen"
wait_outcomes(){ python3 - "$HUB_STAGE" "$1" <<'PY'
import json, sys, time
from pathlib import Path
deadline = time.monotonic() + 15
while time.monotonic() < deadline:
    events = [json.loads(line) for p in (Path(sys.argv[1]) / "task-outcomes").glob("*.jsonl")
              for line in p.read_text().splitlines()]
    if sum(e["type"] == "run_ended" for e in events) >= int(sys.argv[2]):
        break
    time.sleep(.1)
else:
    sys.exit("run_ended was not recorded")
PY
}
wait_outcomes 1
check $? 0 'exit wrapper recorded the first invocation'
grep -q '\[hydrogen\] @hub DONE mock agy' "$(journal "$HUB_STAGE")"
check $? 0 'both lock controls passed and agy wrote to the right journal'

FAKE_AGY_NO_HOOK=1 "$B/agent" send hydrogen PRIVATE-FOLLOWUP > resume.out 2>&1
check $? 1 'resume rechecks hook discovery before queuing the message'
printf '{' > repo/.agent-hub/lock-rules.json
"$B/agent" send hydrogen PRIVATE-FOLLOWUP > resume.out 2>&1
check $? 1 'resume refuses a repository with unreadable lock rules'
grep -q 'failed its allow control.*could not load the applicable board lock rules.*lock-rules.json' resume.out
check $? 0 'resume names the unreadable file and the failed allow control'
cp good-rules.json repo/.agent-hub/lock-rules.json
grep -q 'PRIVATE-FOLLOWUP' "$D/inbox.md"
check $? 1 'refused send left the inbox alone'
"$B/agent" send hydrogen PRIVATE-FOLLOWUP > resume.out 2>&1
check $? 0 'send resumes the agy conversation with a second NDJSON prompt'
wait_outcomes 2
check $? 0 'exit wrapper recorded the resumed invocation'
"$B/agent" status hydrogen > status.out
grep -q 'agy/gemini-4-hydrogen-low: finished (success).*turns 1 (total 2)' status.out
check $? 0 'status uses actual result and counts user turns'
"$B/agent-top" --once --stage "$HUB_STAGE" --agent hydrogen > top.out
grep -q 'Gemini: user turns' top.out
check $? 0 'monitor renders the Gemini executor'
"$B/agent-top" --json --stage "$HUB_STAGE" --agent hydrogen > top.json
python3 - "$B" "$T" "$D" <<'PY'
import json, sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
sys.path.insert(0, str(Path(sys.argv[1]).parent / "hooks"))
from unittest.mock import patch
from agy_worker import Normalizer
from engines import normalize_event, selected
import hubcore
from hubcore import UsageError, session_id
from context_budget import codex_hook_identity
with patch.dict("os.environ", {"AGENT_HUB_ENGINE": "agy", "CODEX_THREAD_ID": "coordinator",
                               "AGENT_AGY_LOG": "unused"}):
    assert selected() == "agy"
    assert selected(coordinator=True) == "codex"
    assert session_id() == "coordinator"
    assert codex_hook_identity({"session_id": "coordinator"}, None, hubcore)
    try:
        selected("agy", coordinator=True)
    except UsageError:
        pass
    else:
        raise AssertionError("agy accepted as a coordinator")
from task_outcomes import usage
with patch.dict("os.environ", {"AGENT_HUB_ENGINE": "agy", "CLAUDE_CODE_SESSION_ID": "claude-hub",
                               "AGENT_AGY_LOG": "unused"}):
    assert session_id() == "claude-hub"
with patch.dict("os.environ", {"AGENT_HUB_ENGINE": "codex", "CLAUDE_CODE_SESSION_ID": "inherited-claude",
                               "AGENT_SESSION_ID": "detached-codex"}):
    assert session_id() == "detached-codex"
fixture = Path(sys.argv[2]) / "fixtures" / "agy-worker-1.5.27.jsonl"
agy = Normalizer()
events = [event for row in fixture.read_text().splitlines() for event in normalize_event(json.loads(row), agy)]
assert [e["model"] for e in events if e.get("subtype") == "init"] == ["gemini-4-hydrogen-low"] * 2
assert sum(e.get("subtype") == "turn_start" for e in events) == 2
blocks = [b for e in events for b in e.get("message", {}).get("content", [])]
texts = [b["text"].strip() for b in blocks if b["type"] == "text"]
assert len(texts) == 2 and texts[0].startswith("Both controls succeeded:") and texts[1] == "DONE smoke.txt", texts
assert any(b.get("name") == "Bash" and b["input"]["command"] == "touch denied.txt" for b in blocks)
assert any(b["type"] == "tool_result" and b["is_error"] and "board_locks" in str(b["content"]) for b in blocks)
for action, name in (("send_input", "Bash"), ("status", "manage_task")):
    event = {"event": "step_update", "step_update": {"state": "ACTIVE", "step_type": "tool", "step_index": 1,
             "tool_info": {"name": "manage_task", "parameters": {"Action": action, "Input": "true"}}}}
    block = normalize_event(event, agy)[0]["message"]["content"][0]
    assert block["name"] == name, block
    if action == "send_input":
        assert block["input"]["command"] == "true", block
agent = next(a for a in json.load(open("top.json"))["agents"] if a["role"] == "hydrogen")
assert (agent["engine"], agent["turns_kind"], agent["turns"], agent["run_turns"]) == ("agy", "user", 2, 1)
assert agent["cost_usd"] is None and agent["ctx_tokens"] is None and agent["ctx_window"] is None
assert agent["usage_tokens"]["input_tokens"] == 23133
assert agent["last_text"] == "DONE smoke.txt"
d = Path(sys.argv[3])
meta = json.loads((d / "meta.json").read_text())
copies = {run["agy_hook_workspace"] for run in meta["runs"]}
assert len(copies) == 2 and not any((d / name).exists() for name in copies), copies
for run in meta["runs"]:
    with patch.dict("os.environ", {"AGENT_AGY_LOG": str(d / "log.jsonl"), "AGENT_LOG_OFFSET": str(run["log_offset"])}):
        assert session_id() == meta["session_id"]
ledger = next(Path("gemini-run/task-outcomes").glob("*.jsonl"))
ends = [e["data"] for e in map(json.loads, ledger.read_text().splitlines()) if e["type"] == "run_ended"]
assert all(e["reported_status"] == "DONE" and e["usage"]["complete"] for e in ends), ends
first, second = [e["usage"] for e in ends]
assert first["usage_basis"] == "agy_conversation_cumulative_delta" and first["tokens_total"] == 57677
assert second["input_tokens"] == 2363 and second["output_tokens"] == 52 and second["cache_read_tokens"] == 12574
assert second["reasoning_output_tokens"] == 47 and second["tokens_total"] == 14989 and second["turns"] == 1
assert second["cost_usd"] is None
broken = Path("missing-baseline.jsonl")
offset = meta["runs"][1]["log_offset"]
lines = (d / "log.jsonl").read_bytes()
broken.write_bytes(lines[:offset].replace(b'"event": "result"', b'"event": "broken"') + lines[offset:])
assert usage(broken, offset, "agy")["tokens_total"] is None
PY
check $? 0 'real transcript: init, tool allow/deny, user turns and cumulative token deltas including resume'

FAKE_AGY_STOP=1 spawn stoppable --model gemini-4-hydrogen-low --reason fixture > stop.out 2>&1
check $? 0 'started stoppable agy'
"$B/agent" stop stoppable >> stop.out 2>&1
check $? 0 'stop terminates the worker group and retires the role'
"$B/agent" send stoppable PRIVATE-FOLLOWUP >> stop.out 2>&1
check $? 1 'retired agy role cannot resume'
grep -q 'role retired' stop.out
check $? 0 'stop reports retirement'
exit "$fail"
