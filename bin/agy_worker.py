"""Antigravity worker launch and stream-json protocol."""
from __future__ import annotations

import json
import re

import agy_cli
import hubcore as hc

EFFORTS = ("none", "low", "medium", "high", "xhigh", "max")
FAMILIES = ("neon", "carbon", "hydrogen")
MODEL = re.compile(rf"gemini-4-({'|'.join(FAMILIES)})-({'|'.join(EFFORTS)})")
HOOK_WORKSPACE = hc.BIN.parent / "hooks" / "agy-workspace"
HOOK_NAME = "delamain-board-locks"
HOOK_COMMAND = '"$HUB_BIN/run-python" "$HUB_BIN/../hooks/board_locks.py" agy'


def model_names(given):
    if given in FAMILIES:
        return [given]
    match = MODEL.fullmatch(given or "")
    if not match:
        raise hc.UsageError("--model for agy: neon, carbon, hydrogen or a Gemini 4 model id from `agy models`")
    return [given, match[1]]


def resolve_model(given, effort, default_effort):
    match = MODEL.fullmatch(given)
    if match:
        if effort and effort != match[2]:
            raise hc.UsageError(f"--effort {effort} disagrees with agy model {given} ({match[2]})")
        return given, match[2]
    effort = effort or default_effort
    return f"gemini-4-{given}-{effort}", effort


def binary(cwd):
    path = agy_cli.agy_binary(cwd)
    if not path:
        raise hc.Failure("agy not found on PATH (set AGENT_HUB_AGY_BIN)")
    return path


def check_model(path, model):
    ids, problem = agy_cli.list_models(path, 25.0)
    if ids is None:
        raise hc.Failure(f"cannot validate agy model {model}: {problem}")
    if model not in ids:
        raise hc.UsageError(agy_cli.not_listed(model, "--model / --effort", ids))


def tool_args():
    return ["--dangerously-skip-permissions", "--settings", '{"enableTerminalSandbox":false}',
            "--add-dir", str(HOOK_WORKSPACE)]


def check_hook(path, cwd, allow_unguarded=False):
    """Confirm this CLI and workspace discovered the bundled PreToolUse hook before launching a model."""
    reply = agy_cli.json_command(path, [*tool_args(), "-p", "/hooks", "--output-format", "json"], cwd,
                                 env=hc.child_env())
    hooks = reply.get("hooks") or []
    source = (HOOK_WORKSPACE / ".agents" / "hooks.json").resolve()
    for hook in hooks:
        if (not isinstance(hook, dict) or hook.get("name") != HOOK_NAME or hook.get("enabled") is not True
                or hook.get("source") not in (str(source), str(HOOK_WORKSPACE / ".agents" / "hooks.json"))):
            continue
        if any(isinstance(action, dict) and action.get("event") == "PreToolUse" and action.get("matcher") == "^run_command$"
               and action.get("type") == "command" and action.get("command") == HOOK_COMMAND
               for action in (hook.get("actions") or [])):
            return ""
    warning = "agy did not load the bundled board_locks PreToolUse hook; shell lock enforcement is unverified"
    if not allow_unguarded:
        raise hc.Failure(warning + " (an explicit --allow-unguarded-agy with --reason overrides this guard)")
    hc.warn(warning + " (--allow-unguarded-agy)")
    return warning


def argv(meta, resume=False):
    args = [binary(meta["cwd"])]
    if resume:
        args += ["--conversation", meta["session_id"]]
    return args + ["--model", meta["model"], "--input-format", "stream-json",
                   "--output-format", "stream-json", "--disable-slash-commands", *tool_args()]


def stdin_text(prompt):
    return json.dumps({"event": "user", "message": {"content": prompt}}, ensure_ascii=False) + "\n"


def normalize(ev):
    kind = ev.get("event")
    data = ev.get(kind) if isinstance(kind, str) else None
    if not isinstance(data, dict):
        return []
    common = {"_engine": "agy"}
    if kind == "init":
        return [dict(common, type="system", subtype="init", session_id=ev.get("conversation_id"),
                     model=data.get("model"))]
    if kind == "result":
        failed = data.get("status") != "SUCCESS"
        error = data.get("error")
        if isinstance(error, dict):
            error = error.get("message")
        return [dict(common, type="result", subtype="error" if failed else "success", is_error=failed,
                     result=(error if failed and isinstance(error, str) else data.get("response")) or "",
                     session_id=data.get("conversation_id"), num_turns=data.get("num_turns"), agy_usage=data.get("usage"))]
    if kind != "step_update":
        return []
    state, step = data.get("state"), data.get("step_type")
    if step == "user_input" and state == "DONE":
        return [dict(common, type="system", subtype="turn_start")]
    text = data.get("text_delta")
    if step == "agent_response" and isinstance(text, str) and text.strip():
        return [dict(common, type="assistant", message={"content": [{"type": "text", "text": text}]})]
    tool = data.get("tool_info")
    if step != "tool" or not isinstance(tool, dict):
        return []
    tid = f"agy-{data.get('step_index')}"
    name = tool.get("name") or data.get("tool_name")
    params = tool.get("parameters") or {}
    if name == "run_command":
        name = "Bash"
        params = {"command": params.get("CommandLine"), "description": params.get("toolSummary")}
    if state == "ACTIVE":
        return [dict(common, type="assistant", message={"content": [
            {"type": "tool_use", "id": tid, "name": name, "input": params}]})]
    if state in ("DONE", "ERROR", "CANCELED", "CANCELLED"):
        return [dict(common, type="user", message={"content": [
            {"type": "tool_result", "tool_use_id": tid, "content": tool.get("output") or tool.get("error") or "",
             "is_error": state != "DONE"}]})]
    return []
