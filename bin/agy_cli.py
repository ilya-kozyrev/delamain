"""Shared Antigravity CLI discovery, catalog and quota reads."""
from __future__ import annotations

import json
import math
import os
import re
import shutil
import signal
import subprocess
import tempfile
import time
from pathlib import Path

import hubcore as hc

CATALOG_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9._:/@+-]*(?<!:)")  # an id as `agy models` prints it, of any length


def agy_binary(cwd=None):
    """The agy executable as an ABSOLUTE path, or None: AGENT_HUB_AGY_BIN (a path or a name on PATH), else `agy`. A
    relative setting (`./tools/agy`) and a relative PATH entry are resolved against the caller's directory here, once:
    agy is later started from the home directory (the quota probe) and from the checkout (the review), where the same
    relative path could name a program of the reviewed repository."""
    found = shutil.which((hc.setting("AGENT_HUB_AGY_BIN", cwd=cwd) or "agy").strip() or "agy")
    return os.path.abspath(found) if found else None


def pct(value):
    """A percentage as a float, or None for anything that is not a finite number (unknown)."""
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value):
        return None
    return float(value)


def cache_path() -> Path:
    return hc.root() / "agy-limits.json"


def kill_tree(child) -> None:
    """SIGKILL `child` and what it started (agy 1.5.21 runs `security`). It shares our process group (see list_models), so
    there is no group of its own to signal: the descendants are found by parent pid, all of them before the first one dies
    and is re-parented."""
    try:  # by its full path: `run` may be called from the checkout, and PATH must not pick a program from there
        words = subprocess.run(["/bin/ps", "-A", "-o", "pid=,ppid="], capture_output=True, text=True,
                               timeout=2).stdout.split()
        pairs = list(zip(map(int, words[::2]), map(int, words[1::2])))
    except (OSError, ValueError, subprocess.SubprocessError):
        pairs = []  # no `ps`: agy itself is still killed
    doomed = [child.pid]
    for parent in doomed:  # grows while it is walked
        doomed += [pid for pid, ppid in pairs if ppid == parent]
    for pid in doomed:
        try:
            os.kill(pid, signal.SIGKILL)
        except OSError:
            pass


def _exit_on_term(signum, frame) -> None:
    raise SystemExit(128 + signum)  # unwinds, so that the `finally` on the way out runs


def list_models(binary: str, timeout: float) -> tuple:
    """(ids, "") as `agy models` lists them (one `<id><TAB><label>` line each on stdout), or (None, why) when the list
    could not be read: agy failed, did not answer in time, or printed no such line. Output goes to files, so a child of
    agy that keeps them open cannot hold the answer up.

    agy stays in OUR process group on purpose: the hub ends a `check` that overruns by killing its group with SIGKILL,
    which no handler here could pass on to a group of agy's own. On our own timeout, and on a SIGTERM sent to this
    process alone, agy and everything it started are killed (kill_tree)."""
    with tempfile.TemporaryFile() as out, tempfile.TemporaryFile() as err:
        before = signal.signal(signal.SIGTERM, _exit_on_term)
        child = None
        try:
            child = subprocess.Popen([binary, "models"], stdin=subprocess.DEVNULL, stdout=out, stderr=err,
                                     cwd=Path.home())  # never from the checkout, like the probe
            rc = child.wait(timeout=timeout)
        except OSError as e:
            return None, f"`agy models` could not be started: {e}"
        except subprocess.TimeoutExpired:
            return None, f"`agy models` did not answer within {timeout:g} s"
        finally:
            if child is not None and child.returncode is None:
                # Accepted (decision D-NEON): if `ps` fails here, or agy starts a child after its snapshot, a short-lived
                # process of `agy models` can outlive this rare path. A group of agy's own would catch it, but would
                # survive the hub's SIGKILL of our group (above).
                kill_tree(child)
                try:
                    child.wait(timeout=1)  # a killed agy can linger: never block on it
                except subprocess.TimeoutExpired:
                    pass
            signal.signal(signal.SIGTERM, before or signal.SIG_DFL)
        out.seek(0)
        err.seek(0)
        listed = out.read().decode("utf-8", "replace")
        said = [line.strip() for line in err.read().decode("utf-8", "replace").splitlines() if line.strip()]
    if rc != 0:
        return None, f"`agy models` exited {rc}" + (f": {said[-1][:160]}" if said else "")
    ids: list = []
    for line in listed.splitlines():
        first, tab, _label = line.partition("\t")
        if tab and CATALOG_ID.fullmatch(first.strip()):
            ids.append(first.strip())
    return (ids, "") if ids else (None, "`agy models` listed no model ids")


def not_listed(model: str, source: str, ids: list) -> str:
    gemini = sorted(i for i in ids if i.startswith("gemini-"))
    there = ", ".join(gemini) if gemini else f"none (the list has: {', '.join(sorted(ids))})"
    return f"model {model} (from {source}) is not in `agy models`; available gemini ids: {there}"


def read_cache(max_age: float):
    """The cached reading when it is a JSON object and not older than max_age seconds (nor from the future)."""
    try:
        data = json.loads(cache_path().read_text(encoding="utf-8"))
        seen = data["seen_at"]
        if isinstance(seen, bool) or not isinstance(seen, (int, float)) or not 0 <= time.time() - seen <= max_age:
            return None
        return data if isinstance(data, dict) else None
    except (OSError, ValueError, KeyError, TypeError):
        return None


def json_command(binary, args, cwd, env=None):
    """Run a bounded, model-free CLI query. Discard diagnostics and any non-JSON answer."""
    with tempfile.TemporaryFile() as out:
        try:
            with subprocess.Popen([binary, *args], cwd=cwd, env=env, stdin=subprocess.DEVNULL,
                                  stdout=out, stderr=subprocess.DEVNULL, start_new_session=True) as child:
                try:
                    code = child.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    try:
                        os.killpg(child.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                    return {}
            if code == 0:
                out.seek(0)
                data = json.load(out)
                if isinstance(data, dict) and isinstance(data.get("command"), dict):
                    payload = data["command"].get("data")
                    if isinstance(payload, dict):
                        return payload
        except (OSError, ValueError):
            pass
    return {}


def gemini_windows(binary):
    """Live Gemini bucket readings (remaining percent and reset time). Fall back to the review tool's cache."""
    reply = json_command(binary, ["usage", "--json"], Path.home())
    windows = {}
    for group in reply.get("groups") or []:
        if not isinstance(group, dict):
            continue
        for bucket in group.get("buckets") or []:
            if not isinstance(bucket, dict):
                continue
            window = {"gemini-weekly": "7d", "gemini-5h": "5h"}.get(bucket.get("id"))
            fraction = pct(bucket.get("remaining_fraction"))
            if window and fraction is not None and 0 <= fraction <= 1:
                windows[window] = (100 * fraction, bucket.get("reset_time"))
    if windows:
        return windows
    cached = read_cache(600) or {}
    for window, key in (("7d", "gemini_weekly_remaining"), ("5h", "gemini_5h_remaining")):
        remaining = pct(cached.get(key))
        if remaining is not None and 0 <= remaining <= 100:
            windows[window] = (remaining, None)
    return windows
