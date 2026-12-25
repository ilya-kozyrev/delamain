"""One `agent-top --json` for many askers: `--max-age S` prints a snapshot another process took at most S seconds ago.

Every Claude Code session runs the agent-top mod, and every one of them polls; the answer is the same for all. With
--max-age a call first looks for a file of the same question, then takes the question's lock and collects; while another
process holds the lock, the call waits for its answer instead of collecting beside it.

- Files: <state dir>/agent-top/shared/<key>.json (0600, replaced atomically) and <key>.lock. The state dir is the hub-wide
  one ($AGENT_HUB_STATE_DIR, else <hub home>/.state). Nothing is created for a hub home that does not exist, and
  AGENT_TOP_CACHE=0 turns sharing off with the rest of the disk cache.
- Key: a hash of everything the answer depends on: the plugin's version and folder, the known homes in their order (the
  resolved one first), the arguments, the environment variables a collection reads (ENV_KEYS, ENV_DIRS: a list, because a
  session's other variables would only keep it from sharing; tests/t_agent_top_shared.sh traces the reads and fails on one
  that is not listed), and the repository's AGENT_HUB_ENGINE.
- File: a header line (key, taken_at: when the collection began, published_at, took: how long it ran, the body's length
  and hash), then the text as printed. A file that does not match its header, is dated in the future, has a `took` that is
  no duration or is not this user's is ignored.
- Age counts from taken_at. A caller that waited takes the answer of the collection that was running when it came, though it
  is older than S by as long as that collection ran (LONG_S at most; GRACE_S when the file does not say how long):
  collecting beside it would have taken as long. The age is wall time and `took` the monotonic clock, which stands still while the machine sleeps, so an
  answer begun before a sleep is refused. An older answer never replaces a newer one.
- The lock is flock(): it goes with its process, however that ends. When a holder hangs, the waiters turn to a second lock
  after WAIT_S: one of them collects, the others wait for that one, LATE_WAIT_S at most, then collect with no lock. A
  collection slower than WAIT_S therefore gets a second one beside it: WAIT_S is well above what a loaded machine takes.
Any error here means "collect", never a failed call. Python 3.10+ stdlib only; imports hubcore and nothing heavier,
because a call that finds an answer runs only this (bin/agent-top calls it before its own imports).
"""
from __future__ import annotations

import fcntl
import hashlib
import json
import math
import os
import stat
import tempfile
import time
from pathlib import Path

import hubcore as hc

FORMAT = 1
WAIT_S = 45.0                     # on the collector's lock; with LATE_WAIT_S it leaves 30 s of the mod's 90 s call timeout
LATE_WAIT_S = 15.0                # on the second lock, once the collector looks hung
GRACE_S = 20.0                    # how much older than max-age a waiter's answer may be when the file has no `took`
LONG_S = 90.0                     # ...and at most when it has one: a longer collection outlives the mod's call timeout
POLL_S = 0.1
PRUNE_S = 86400                   # files of questions nobody asked for a day (an agent's card) are deleted
ENV_KEYS = ("AGENT_HUB_TZ", "TZ", "AGENT_HUB_LIMIT_PACE", "AGENT_HUB_STAGE_ENGINES", "AGENT_HUB_FORGE_TIMEOUT_S",
            "AGENT_TOP_IDLE_S", "AGENT_TOP_SCAN_MAX", "CODEX_THREAD_ID")
ENV_DIRS = ("HOME", "CLAUDE_CONFIG_DIR", "CLAUDE_SESSIONS_DIR", "CODEX_HOME", "AGENT_BOARD_FILE")   # paths: relative to the cwd
# Read by a collection and left out of the hash: the homes are in it as resolved, the state dir is where the file lies,
# without the cache nothing is shared, and the Desktop report is one for all sessions already (agent-top's DesktopIdle
# keeps it in cache.sqlite for 5 minutes, whoever asked).
ENV_ELSEWHERE = ("AGENT_HUB_HOME", "XDG_CONFIG_HOME", "AGENT_HUB_STATE_DIR", "AGENT_TOP_CACHE", "CLAUDE_CODE_HOST_SESSION_ID")


def key_of(question: dict) -> str:
    here = Path(__file__).resolve().parent
    env = {k: os.environ[k] for k in ENV_KEYS if os.environ.get(k)}
    env.update({k: os.path.abspath(os.environ[k]) for k in ENV_DIRS if os.environ.get(k)})
    parts = {"format": FORMAT, "version": hc.plugin_version(here), "bin": str(here), "question": question, "env": env,
             "homes": [[str(h.path), h.label, h.layer, h.repo] for h in hc.known_homes()],
             "engine": hc.setting_origin("AGENT_HUB_ENGINE", env=False)}   # limit_pace's advice reads the asker's repository
    return hashlib.sha256(json.dumps(parts, sort_keys=True, default=str).encode("utf-8", "surrogateescape")).hexdigest()


class Flight:
    """One question's file and lock. After ask() returned None the caller collects and hands its answer to publish()."""

    def __init__(self, folder: Path, key: str, max_age: float):
        self.key, self.max_age = key, max_age
        self.path = folder / f"{key[:32]}.json"
        self.lock_paths = [folder / f"{key[:32]}{s}.lock" for s in ("", ".late")]   # .late: the first one's holder hangs
        wait = float(os.environ.get("AGENT_TOP_SHARE_WAIT_S") or 0)
        self.waits = (wait or WAIT_S, wait or LATE_WAIT_S)
        self.lock = None
        self.began = None         # monotonic: when this caller's own collection started

    def _open(self):
        """(file, header) of this question's file with a header to believe, the file at the body; the caller closes it."""
        fd = os.open(self.path, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0))
        fh = open(fd, "rb")
        try:
            st = os.fstat(fd)
            if not stat.S_ISREG(st.st_mode) or st.st_uid != os.geteuid():
                raise ValueError("not a file of this user")
            head = json.loads(fh.readline(4096))
            head["taken_at"], head["published_at"] = float(head["taken_at"]), float(head["published_at"])
            if head["format"] != FORMAT or head["key"] != self.key or not head["taken_at"] <= head["published_at"] <= time.time():
                raise ValueError("another question, or a date in the future")
            if "took" in head:
                head["took"] = float(head["took"])
                if not (math.isfinite(head["took"]) and head["took"] >= 0):
                    raise ValueError("not a duration")
            return fh, head
        except BaseException:
            fh.close()
            raise

    def _read(self, came=None):
        """The text of the file when it is fresh enough, or when a caller waiting since `came` may take it."""
        try:
            fh, head = self._open()
            with fh:
                older = 0.0
                if came is not None and head["published_at"] >= came:
                    older = min(head["took"], LONG_S) if "took" in head else min(self.waits[0], GRACE_S)
                if time.time() - head["taken_at"] > self.max_age + older:
                    return None
                body = fh.read()
            if len(body) != head["bytes"] or hashlib.sha256(body).hexdigest() != head["sha256"]:
                return None
            return body.decode("utf-8")
        except (OSError, ValueError, KeyError, TypeError):
            return None

    def _signature(self):
        try:
            st = os.stat(self.path)
            return st.st_ino, st.st_mtime_ns
        except OSError:
            return None

    def ask(self):
        """An answer to print, or None: collect (with a lock held, unless both waits ran out) and publish()."""
        text = self._read()
        if text is not None:
            return text
        came = time.time()
        for path, wait_s in zip(self.lock_paths, self.waits):
            text = self._wait(path, came, wait_s)
            if text is not None:
                return text
            if self.lock:
                break
        self.began = time.monotonic()
        return None

    def _wait(self, path: Path, came: float, wait_s: float):
        """An answer that came while waiting for the lock `path`, else None: with the lock in self.lock, or after wait_s."""
        seen, deadline = None, time.monotonic() + wait_s
        fh = open(path, "a", opener=lambda p, flags: os.open(p, flags, 0o600))
        while True:
            try:
                fcntl.flock(fh, fcntl.LOCK_EX | fcntl.LOCK_NB)
                os.utime(path)            # _prune goes by the time
                self.lock = fh            # open until the process ends or publish() lets go
            except BlockingIOError:
                pass
            except FileNotFoundError:     # pruned since it was opened: the lock is held on a file nobody else can open
                self.lock = fh
            sig = self._signature()
            if self.lock or sig != seen:  # with the lock: the last holder may have published just before it let go
                seen = sig
                text = self._read(came)
                if text is not None:
                    fh.close()
                    self.lock = None
                    return text
            if self.lock:
                return None
            if time.monotonic() >= deadline:
                fh.close()
                return None
            time.sleep(POLL_S)

    def publish(self, text: str, taken_at: float) -> None:
        tmp = None
        try:
            body = text.encode("utf-8")
            head = {"format": FORMAT, "key": self.key, "taken_at": taken_at, "published_at": time.time(),
                    "bytes": len(body), "sha256": hashlib.sha256(body).hexdigest()}
            if self.began is not None:
                head["took"] = time.monotonic() - self.began
            fd, tmp = tempfile.mkstemp(prefix=f".{self.path.name}.", suffix=".tmp", dir=str(self.path.parent))   # 0600
            with os.fdopen(fd, "wb") as fh:
                fh.write(json.dumps(head).encode() + b"\n" + body)
            if not self._is_newer_there(taken_at):
                os.replace(tmp, self.path)
                tmp = None
            self._prune()
        except (OSError, ValueError):
            pass
        finally:
            if tmp is not None:
                try:
                    os.unlink(tmp)
                except OSError:
                    pass
            if self.lock is not None:
                self.lock.close()
                self.lock = None

    def _is_newer_there(self, taken_at: float) -> bool:
        try:
            fh, head = self._open()
            fh.close()
            return head["taken_at"] > taken_at
        except (OSError, ValueError, KeyError, TypeError):
            return False

    def _prune(self) -> None:
        """Deletes what was not written (a lock: not taken) for a day, except a lock somebody holds."""
        old = time.time() - PRUNE_S
        for p in self.path.parent.iterdir():
            try:
                if p.lstat().st_mtime >= old:
                    continue
                if p.suffix == ".lock":
                    with open(p, "a") as fh:
                        fcntl.flock(fh, fcntl.LOCK_EX | fcntl.LOCK_NB)
                        p.unlink()
                else:
                    p.unlink()
            except OSError:               # held, or gone already
                pass


def ask(question: dict, max_age: float) -> tuple:
    """(text to print, None), or (None, the Flight to publish to; None when nothing can be shared)."""
    try:
        if os.environ.get("AGENT_TOP_CACHE", "1") == "0" or not hc.root().is_dir():
            return None, None
        folder = hc.state_dir() / "agent-top" / "shared"
        folder.mkdir(mode=0o700, parents=True, exist_ok=True)
        flight = Flight(folder, key_of(question), max_age)
        return flight.ask(), flight
    except (OSError, ValueError):
        return None, None
