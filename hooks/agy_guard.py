"""Translate Antigravity shell tools to Delamain board locks and the process kill guard."""
from __future__ import annotations

import failsafe

FALLBACK = {"decision": "deny", "reason": "Delamain could not evaluate this agy shell call"}
if __name__ == "__main__":
    failsafe.install(fallback=FALLBACK, max_deadline_s=7)

import json
import sys

import board_locks
import env_guard
import kill_guard

TERMINAL_TOOLS = ("send_command_input", "manage_task")


def decide(event):
    call = event.get("toolCall") or {}
    name = call.get("name")
    args = call.get("args") or {}
    if name == "manage_task":
        action = args.get("Action")
        if action in ("list", "status", "kill"):
            return None
        if action != "send_input":
            return "Delamain agy shell guard could not read the task action"
    if name in TERMINAL_TOOLS:
        command = args.get("Input")
        if name == "send_command_input" and args.get("Terminate") is True and command is None:
            return None
        if isinstance(command, str) and command.strip(" \t\r\n") in ("", "\x03", "\x04"):
            return None
        if isinstance(command, str) and any(ord(c) < 32 and c not in "\t\n\r" for c in command):
            return "Delamain agy shell guard does not accept terminal control characters"
    else:
        command = args.get("CommandLine") if name == "run_command" else None
    if not isinstance(command, str) or not command.strip():
        return "Delamain agy shell guard could not read the command text"
    shell = {"cwd": event.get("cwd"), "tool_name": "Bash", "tool_input": {"command": command},
             "session_id": event.get("rootConversationId") or event.get("conversationId")}
    sys.path.insert(0, board_locks.plugin_bin())
    import hubcore as hc

    hc.use_cwd(shell["cwd"])
    import board

    reason = board_locks.decide(shell, board)
    if board_locks.WARNINGS:
        print("board_locks: " + " ".join(board_locks.WARNINGS), file=sys.stderr)
        return reason or "Delamain could not load the applicable board lock rules"
    return reason or kill_guard.decide(shell) or env_guard.decide(shell)


if __name__ == "__main__":
    reason = decide(json.load(sys.stdin))
    print(json.dumps({"decision": "deny", "reason": reason} if reason else {"decision": "allow"}))
