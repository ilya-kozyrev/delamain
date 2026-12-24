#!/bin/bash
# hooks/env_guard.py: `pueue status --json` prints the environment of every queued task, so it is refused
# unless the next stage of the pipe is a filter that names fields. The guard only reads the command text: pueue never runs.
. "$(dirname "$0")/lib.sh"
new_home; unset AGENT_HUB_ENV_GUARD
python3 - "$HOOKS" <<'PY'
import json, os, subprocess, sys
hook = sys.argv[1] + "/env_guard.py"
bad = 0
def verdict(command, tool="Bash", **env):
    event = {"hook_event_name": "PreToolUse", "tool_name": tool, "cwd": "/", "tool_input": {"command": command}}
    r = subprocess.run([sys.executable, hook], input=json.dumps(event), capture_output=True, text=True, env={**os.environ, **env})
    assert r.returncode == 0 and not r.stderr, (command, r)
    return "deny" if '"deny"' in r.stdout else "pass"
def case(want, command, **kw):
    global bad
    got = verdict(command, **kw)
    bad |= got != want
    print("PASS" if got == want else "FAIL", want, command.replace("\n", "\\n")[:150])
S = "pueue status --json"
for c in (S, "pueue status -j", "/opt/homebrew/bin/pueue status --group tests --json", "pueue -c /x.yml status --json", 
          "sudo -E pueue status --json", "cd /tmp && pueue status --json", "bash -c 'pueue status --json'", 'pueue status "--json"',
          f"{S} 2>&1", f"{S} > /tmp/q.json", f"X=$({S})", f'echo "$({S})"', f"({S})", f"while true; do {S}; done",
          f"{S} | cat", f"{S} | grep label", f"{S} | head -c 400", f"{S} | tee /tmp/q.json | jq .tasks[].id", f"{S} | python3 -m json.tool",
          f"{S} | jq", f"{S} | jq .", f"{S} | jq '.tasks'", f"{S} | jq '.tasks[]'", f"{S} | jq '.tasks[\"12\"]'", f"{S} | jq -f /tmp/f.jq",
          f"{S} | jq '.tasks[] | select(.status == \"Running\")'", f"{S} | jq '.tasks | to_entries[] | .value'",
          f"{S} | jq '.tasks | map(select(.label == \"x\")) | sort_by(.id)'",
          f"{S} | jq '.tasks[] | {{id, envs}}'", f"{S} | jq '.tasks[].envs'",
          f"{S} | python3 -c 'import sys; print(sys.stdin.read())'", f"{S} | python3 -c 'import json,sys; print(json.load(sys.stdin)[\"tasks\"][\"1\"][\"envs\"])'",
          f"{S} | jq '.tasks[].id'; {S}"):
    case("deny", c)
for c in ("pueue status", "pueue status --group tests", "pueue log 12", "pueue log --json 12", "pueue add --label x -- cmd --json", "pueue --help",
          f"{S} | jq '.tasks[].id'", f"{S} | jq -r '.tasks[] | select(.group == \"tests\") | [.id, .label] | @tsv'",
          f"{S} | jq '.tasks | length'", f"{S} | jq '.tasks | keys'", f"{S} | jq '.groups'", f"{S} | jq 'del(.tasks[].envs)'",
          f"{S} | jq --arg g tests '.tasks[] | select(.group == $g) | {{id, label}}'", f"{S} 2>/dev/null | jq '.tasks[].status'",
          f"N=$({S} | jq '.tasks | length')", f"bash -c \"{S} | jq '.tasks[].id'\"",
          f"{S} | python3 -c 'import json,sys\nfor t in json.load(sys.stdin)[\"tasks\"].values(): print(t[\"id\"], t[\"label\"])'",
          f"{S} | python3 /tmp/queue_fields.py", f"{S} > /dev/null", f"{S} >/dev/null 2>&1 && echo up",
          f"git commit -m 'Запретить {S}'", f"grep -rn '{S}' docs", f"cat <<'EOF' > note.md\n{S}\nEOF", "ssh box 'pueue status --json'"):
    case("pass", c)
case("pass", S, AGENT_HUB_ENV_GUARD="off")
case("pass", S, tool="Read")
sys.exit(bad)
PY
check $? 0 "env guard: every command is judged as expected"
python3 -c 'import json; print(json.dumps({"tool_name":"Bash","cwd":"/","tool_input":{"command":"pueue status --json"}}))' | python3 $HOOKS/env_guard.py > $AGENT_HUB_HOME/deny.json
guard_record env_guard.py deny pueue; check $? 0 "the denial is recorded without the command"
python3 -c 'import json,sys; r=json.load(open(sys.argv[1]))["hookSpecificOutput"]["permissionDecisionReason"]; sys.exit(0 if "jq" in r and "environment" in r else 1)' $AGENT_HUB_HOME/deny.json; check $? 0 "the refusal says why and shows a filter"
grep -q 'hooks/env_guard.py' $HOOKS/hooks.json && grep -q 'hooks/env_guard.py' $HOOKS/codex-hooks.json; check $? 0 "registered for Claude Code and Codex"
exit $fail
