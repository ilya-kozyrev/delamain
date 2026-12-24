#!/usr/bin/env python3
"""Environment guard: a PreToolUse hook on Bash that refuses `pueue status --json` without a field filter.

pueue keeps the whole environment of every queued task, and its JSON prints it: one raw `pueue status --json` puts the
tokens of every other stage's tasks into the model's context and the transcript (it happened on 13.12). The plain table
(`pueue status`) has no environment, and `pueue log --json` leaves it empty (checked on the installed version): not touched.

The JSON may go straight through a pipe into a program that names the fields it prints:

* `jq` whose program names a field of a task outside `select(…)` and the like (`.status`, `{id: .id}`, `length`, `keys`,
  `del(.tasks[].envs)`). A program that prints whole tasks (`.`, `.tasks`, `.tasks[] | select(…)`, `to_entries[]`) or
  names `envs` outside `del(…)` is refused, and so is `jq -f FILE`, which cannot be read here;
* `python3`, `node`, `ruby` or `perl` with an inline program that names a field and not `envs` / `json.tool`, or with a
  script file (it is trusted: the guard does not open it);
* `> /dev/null`.

Everything else is refused: no pipe, `grep`, `head`, `tee`, a file, a variable (`X=$(pueue status --json)`; put the
filter inside the `$(…)`). There is no escape marker: a filter is always possible.

Text no shell runs is data, read the way hooks/polling_guard.py reads it; what `ssh` or `docker exec` runs elsewhere is not
read. Not caught: a script that calls pueue itself, an alias, a command built from variables, other ways to print an
environment (`env`, `ps e`, /proc).

Settings (environment or the hub home's config.json):
  AGENT_HUB_ENV_GUARD   on | off (default on)
Fail-open: an error of its own never blocks a command.
"""
from __future__ import annotations

if __name__ == "__main__":  # fail-safe first, before anything that can fail: see hooks/failsafe.py
    try:
        import failsafe

        failsafe.install()
    except Exception:  # noqa: BLE001 — without it the hook is as it was
        pass

import json
import re
import sys

import kill_guard as kg
import polling_guard as pg

_PUEUE = re.compile(kg._HEAD + r"(?:\S*/)?pueue(?![\w.-])(.*)$", re.DOTALL)
_FILTER = re.compile(r"^\s*(?:\S*/)?(jq|gojq|jaq|python[\d.]*|node|ruby|perl)(?![\w.-])(.*)$", re.DOTALL)
_DATA = re.compile("\x01(\\d+)\x01")
_TO_NULL = re.compile(r"(?:^|\s)(?:1|&)?>{1,2}\s*/dev/null(?=\s|\)|$)")
_VALUE_OPTIONS = {"-c", "--config", "-p", "--profile", "--color"}  # pueue's own, before the subcommand
_JQ_VALUES = {"--arg": 2, "--argjson": 2, "--slurpfile": 2, "--rawfile": 2, "--indent": 1, "-L": 1}
_FIELDS = r"(?:id|status|command|original_command|label|group|path|priority|dependencies|created_at|result|start|end|enqueued_at|enqueue_at)"
# jq calls that choose or order whole records: a field named inside one is not what is printed
_CHOOSERS = re.compile(r"\b(?:select|sort_by|group_by|unique_by|min_by|max_by|any|all)\s*\(")

INSTEAD = """Put a filter that names the fields right after it, in the same pipe:
  • `pueue status --json | jq -r '.tasks[] | [.id, .label, (.status | tostring)] | @tsv'`
  • `pueue status --json | jq '.tasks | length'`
or read the table, which has no environment: `pueue status --group tests`."""


def _words(text: str) -> list:
    return text.split()


def _json_status(args: str) -> bool:
    """Whether the arguments of `pueue` are a `status` that prints JSON."""
    words, i = _words(args.rstrip(" )}")), 0
    while i < len(words) and words[i].startswith("-"):
        i += 2 if words[i] in _VALUE_OPTIONS else 1
    if i >= len(words) or words[i] != "status":
        return False
    for w in words[i + 1:]:
        if w == "--":
            break
        if w == "--json" or re.fullmatch(r"-[A-Za-z]*j[A-Za-z]*", w):
            return True
    return False


def _without_calls(program: str, calls) -> str:
    """The jq program without the calls `calls` matches, their balanced arguments included."""
    while m := calls.search(program):
        depth, i = 1, m.end()
        while i < len(program) and depth:
            depth += (program[i] == "(") - (program[i] == ")")
            i += 1
        program = program[:m.start()] + " " + program[i:]
    return program


def _jq_names_fields(program: str) -> bool:
    drops_env = re.search(r"\bdel\s*\([^)]*\benvs\b", program)
    rest = _without_calls(program, re.compile(r"\bdel\s*\("))
    if re.search(r"\benvs\b|\$ENV\b|\benv\b", rest):
        return False
    if drops_env:
        return True
    rest = _without_calls(rest, _CHOOSERS)
    rest = re.sub(r"\bas\s+\$\w+", " ", rest)
    return bool(re.search(rf"\.{_FIELDS}\b|\.groups\b|\b(?:length|keys|keys_unsorted)\b|\{{[^}}]*\b{_FIELDS}\b", rest))


def _filters(stage: str, strings: list) -> bool:
    """Whether a pipe stage prints named fields only."""
    m = _FILTER.match(stage)
    if not m:
        return False
    def full(word):
        return _DATA.sub(lambda k: pg._unquote(strings[int(k.group(1))]), word)

    program, words = m.group(1), _words(m.group(2))
    if program in ("jq", "gojq", "jaq"):
        i = 0
        while i < len(words):
            w = words[i]
            if w in ("-f", "--from-file") or re.fullmatch(r"-[A-Za-z]*f[A-Za-z]*", w):
                return False
            if w.startswith("-"):
                i += 1 + _JQ_VALUES.get(w, 0)
                continue
            return _jq_names_fields(full(w))
        return False
    for i, w in enumerate(words):
        if w == "-m":
            return False  # `python3 -m json.tool` prints everything
        if re.fullmatch(r"-[A-Za-z]*[ce]", w):
            code = full(" ".join(words[i + 1:]))
            return bool(re.search(rf"\b{_FIELDS}\b", code)) and not re.search(r"\benvs\b|json\.tool", code)
        if not w.startswith("-") and not re.match(r"\d*[<>]", w):
            return True  # a script file
    return False


def check(command: str):
    """The stage that prints the raw JSON, or None."""
    if "pueue" not in command:
        return None
    strings: list = []
    text = pg.views(command, True, strings)[0]

    def plain(stage):
        return _DATA.sub(lambda m: pg._unquote(strings[int(m.group(1))]), stage)

    for stages in kg._levels(text):
        for pipe in kg._pipelines(stages):
            for j, (_, stage) in enumerate(pipe):
                m = _PUEUE.match(plain(stage))
                if not m or not _json_status(m.group(1)) or _TO_NULL.search(stage):
                    continue
                if j + 1 >= len(pipe) or not _filters(pipe[j + 1][1], strings):
                    return " | ".join(plain(st) for _, st in pipe[j:j + 2])
    return None


def decide(event: dict) -> str | None:
    """Return a denial reason using the same policy for each shell tool adapter."""
    if not isinstance(event, dict) or event.get("tool_name") != "Bash":
        return None
    command = (event.get("tool_input") or {}).get("command")
    if not isinstance(command, str):
        return None
    try:
        hc = pg.hubcore()
        hc.use_cwd(event.get("cwd"))
        enabled = hc.setting("AGENT_HUB_ENV_GUARD", cwd=event.get("cwd")) or "on"
    except Exception:  # noqa: BLE001 — without the plugin's bin/ the built-in default still applies
        enabled = "on"
    if enabled.strip().lower() in ("off", "0", "false", "no"):
        return None
    stage = check(command)
    if not stage:
        return None
    return ("The JSON of pueue is not printed raw (Delamain environment guard): it carries the whole environment of every "
            f"task in the queue, tokens of other stages included.\n\nThis is `{stage}`.\n\n{INSTEAD}")


def main() -> int:
    reason = decide(json.load(sys.stdin))
    if not reason:
        return 0
    print(json.dumps({"hookSpecificOutput": {
        "hookEventName": "PreToolUse",
        "permissionDecision": "deny",
        "permissionDecisionReason": reason,
    }}, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    try:
        code = main()
    except Exception:  # noqa: BLE001 — fail-open
        code = 0
    sys.exit(code)
