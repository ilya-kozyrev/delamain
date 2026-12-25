#!/bin/bash
# `agent-top --json --max-age S` (bin/shared_snapshot.py): many sessions ask for the same picture, one process collects it.
# A collection is counted by the `ps` it runs (a stand-in on PATH logs each call, and can be made slow). Ten parallel calls
# collect once; no flag, a stale, corrupt, foreign or future-dated file, other arguments, another home or another setting
# collect; a killed collector does not hold the others and a hung one only until the deadline, when one of them takes over.
# The environment variables in the key are checked against the ones a traced collection asks for.
. "$(dirname "$0")/lib.sh"
export PYTHONDONTWRITEBYTECODE=1
export CLAUDE_CONFIG_DIR="$(mktemp -d)"
S="$(mktemp -d)"
cat > "$S/probe.py" <<'PY'
import glob, json, os, shutil, signal, stat, subprocess, sys, time
top, tmp, group = os.path.join(sys.argv[1], "agent-top"), sys.argv[2], sys.argv[3]
home = os.path.join(tmp, "home")
fails = 0
LOG, SLOW = os.path.join(tmp, "ps.log"), os.path.join(tmp, "slow")
os.makedirs(os.path.join(tmp, "bin"))
stub = os.path.join(tmp, "bin", "ps")
with open(stub, "w") as fh:
    fh.write(f'#!/bin/sh\ncase "$*" in *pid=,command=*) echo x >> "{LOG}"; sleep "$(cat "{SLOW}")";; esac\nexec {shutil.which("ps")} "$@"\n')
os.chmod(stub, 0o755)
open(LOG, "w").close()
ENV = dict(os.environ, AGENT_HUB_HOME=home, PATH=os.path.join(tmp, "bin") + os.pathsep + os.environ["PATH"])


def chk(name, cond):
    global fails
    print(("PASS " if cond else "FAIL ") + name, flush=True)
    fails += 0 if cond else 1


def mkhome(path, role):
    d = os.path.join(path, "stage-a", "agents", role)
    os.makedirs(d)
    with open(os.path.join(d, "meta.json"), "w") as fh:
        json.dump({"role": role, "session_id": "s-" + role, "pid": None, "started_at": None}, fh)
    with open(os.path.join(d, "log.jsonl"), "w") as fh:
        fh.write(json.dumps({"type": "result", "subtype": "success", "is_error": False, "result": "ok", "total_cost_usd": 1}) + "\n")


def collected():
    with open(LOG) as fh:
        return len(fh.read().split())


def start(*args, env=None, cwd=None):
    return subprocess.Popen([top, "--json", *args], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env={**ENV, **(env or {})}, cwd=cwd)


def finish(p):
    out, err = p.communicate(timeout=50)
    return p.returncode, out, err


def runs(*args, **kw):
    """(collections this one call made, its stdout)"""
    n = collected()
    rc, out, err = finish(start(*args, **kw))
    if rc:
        print(err[-1500:])
    return collected() - n, out


def slow(s):
    with open(SLOW, "w") as fh:
        fh.write(str(s))


def files(h=home):
    return sorted(glob.glob(os.path.join(h, ".state", "agent-top", "shared", "*.json")))


def read(path):
    with open(path, "rb") as fh:
        return fh.read()


def until(cond, limit=20):
    end = time.monotonic() + limit
    while not cond() and time.monotonic() < end:
        time.sleep(0.05)
    return cond()


def roles(out):
    return [a["role"] for a in json.loads(out)["agents"]]


slow(0)
mkhome(home, "one")
A = ("--max-age", "60")


def parallel():
    slow(1)
    ten = [finish(p) for p in [start(*A) for _ in range(10)]]
    chk(f"ten parallel calls collect once ({collected()})", collected() == 1)
    chk("all ten succeed with the same whole answer", all(r[0] == 0 for r in ten) and len({r[1] for r in ten}) == 1 and roles(ten[0][1]) == ["one"])
    f = files()
    chk(f"one file, mode 0600, no temporary left ({len(f)})", len(f) == 1 and stat.S_IMODE(os.stat(f[0]).st_mode) == 0o600
        and not [x for x in os.listdir(os.path.dirname(f[0])) if x.endswith(".tmp")])
    chk("a later call reads it", runs(*A) == (0, ten[0][1]))


def separate():
    finish(start(*A))
    f = files()
    before = read(f[0])
    n, out = runs()
    chk("without the flag a call collects, and leaves the shared file alone", n == 1 and roles(out) == ["one"] and read(f[0]) == before)
    chk("other arguments collect", [runs(*A, *x)[0] for x in (["--all"], ["--stage", "stage-a"], ["--agent", "one"])] == [1, 1, 1])
    chk("...and each then has its own file", len(files()) == 4 and "feed" in json.loads(runs(*A, "--agent", "one")[1]))
    other = os.path.join(tmp, "home2")
    mkhome(other, "two")
    n, out = runs(*A, env={"AGENT_HUB_HOME": other})
    chk("another home collects its own", n == 1 and "two" in roles(out) and len(files(other)) == 1)


def settings():
    finish(start(*A))
    chk("another setting or Codex session collects", runs(*A, env={"AGENT_TOP_IDLE_S": "60"})[0] == 1 and runs(*A, env={"CODEX_THREAD_ID": "t-1"})[0] == 1)
    proj = os.path.join(tmp, "proj")
    os.makedirs(os.path.join(proj, ".agent-hub"))
    os.makedirs(os.path.join(proj, ".git"))
    with open(os.path.join(proj, ".agent-hub", "config.json"), "w") as fh:
        json.dump({"AGENT_HUB_ENGINE": "codex"}, fh)
    chk("a repository with its own engine setting collects; a plain directory shares", runs(*A, cwd=proj)[0] == 1 and runs(*A, cwd=tmp)[0] == 0)
    n = len(files())
    chk("a session's own variables that no collection reads do not split the key", runs(*A, env={
        "AGENT_HUB_ENGINE": "claude", "AGENT_HUB_SLOT": "3", "AGENT_HUB_RUN": "r1", "AGENT_HUB_DELEGATION_LEVEL": "5", "CODEX_BIN": "/x"})[0] == 0)
    board = {"AGENT_BOARD_FILE": "board.md"}
    chk("a relative board file is another one in another directory", [runs(*A, env=board, cwd=d)[0] for d in (tmp, home, tmp)] == [1, 1, 0])
    n = len(files())
    chk("AGENT_TOP_CACHE=0 neither reads nor writes a shared file", runs(*A, env={"AGENT_TOP_CACHE": "0"})[0] == 1 and len(files()) == n)


def spoil(name, change):
    runs(*A)
    f = files()[0]
    good = read(f)
    head, body = good.split(b"\n", 1)
    with open(f, "wb") as fh:
        fh.write(change(good, json.loads(head), body))
    n, out = runs(*A)
    chk(f"{name} collects and is replaced", n == 1 and roles(out) == ["one"] and runs(*A)[0] == 0)


def headed(h, body, **kw):
    return json.dumps({**h, "taken_at": time.time(), "published_at": time.time(), **kw}).encode() + b"\n" + body


def corrupt():
    spoil("a cut file", lambda good, h, body: good[:-40])
    spoil("a changed body", lambda good, h, body: good.replace(b'"one"', b'"0ne"'))
    spoil("garbage", lambda good, h, body: b"\x00\xff{")


def foreign():
    runs(*A)
    time.sleep(1.2)
    chk("a stale file collects", runs("--max-age", "1")[0] == 1)
    spoil("a future-dated file", lambda good, h, body: headed(h, body, taken_at=time.time() + 3600, published_at=time.time() + 3600))
    spoil("a file of another key", lambda good, h, body: headed(h, body, key="0" * 64))


def killed():
    slow(4)
    first = start(*A)
    until(lambda: collected() == 1)
    rest = [start(*A) for _ in range(4)]
    time.sleep(1)
    slow(0)
    t = time.monotonic()
    first.kill()
    first.communicate()
    got = [finish(p) for p in rest]
    chk(f"a killed collector: one of the rest collects, all answer ({collected() - 1} more, {time.monotonic() - t:.1f} s)",
        collected() == 2 and all(r[0] == 0 and roles(r[1]) == ["one"] for r in got))


def hung():
    slow(9)
    stuck = start(*A)
    until(lambda: collected() == 1)
    stuck.send_signal(signal.SIGSTOP)
    slow(0)
    t = time.monotonic()
    got = [finish(p) for p in [start(*A, env={"AGENT_TOP_SHARE_WAIT_S": "6"}) for _ in range(6)]]
    took = time.monotonic() - t
    chk(f"a hung collector: after the deadline one of six waiters collects, the others get its answer ({collected() - 1} more, {took:.1f} s)",
        all(r[0] == 0 and roles(r[1]) == ["one"] for r in got) and collected() == 2 and took >= 6)
    stuck.kill()
    stuck.communicate()


def flights():
    """The rules of the file and the locks, on the module itself."""
    import fcntl, pathlib
    sys.path.insert(0, sys.argv[1])
    import shared_snapshot as sh
    os.environ["AGENT_TOP_SHARE_WAIT_S"] = "0.3"
    folder = pathlib.Path(tmp, "shared")
    folder.mkdir()
    key, now = "k" * 64, time.time()
    fl = lambda max_age=12.0: sh.Flight(folder, key, max_age)
    fl().publish("slow", now - 12.1)
    chk("a waiter takes a collection that ran while it waited", fl()._read(came=now - 5) == "slow" and fl()._read() is None)
    fl().publish("asleep", now - 3600)
    chk("an older snapshot does not replace a newer one", fl()._read(came=now - 5) == "slow")
    fl().path.write_bytes(b"")
    fl().publish("asleep", now - 3600)
    chk("a snapshot published after an hour's gap is refused, also to one that waited", fl(7200)._read() == "asleep" and fl()._read(came=now - 3601) is None)
    held, idle = folder / "held.lock", folder / "idle.lock"
    for p in (held, idle, folder / "card.json"):
        p.touch()
        os.utime(p, (now - 90000,) * 2)
    with open(held, "a") as fh:
        fcntl.flock(fh, fcntl.LOCK_EX)
        fl()._prune()
    chk("pruning keeps a held lock and goes on past it", held.exists() and not idle.exists() and not (folder / "card.json").exists())
    f = fl()
    f.lock_paths[0].touch()
    os.utime(f.lock_paths[0], (now - 90000,) * 2)
    chk("taking a lock refreshes its time", f.ask() is None and f.lock is not None and time.time() - f.lock_paths[0].stat().st_mtime < 60)


def slower():
    """A collection slower than max-age + the wait (a loaded machine): the waiters take its answer when it comes."""
    slow(11)
    env = {"AGENT_TOP_SHARE_WAIT_S": "8"}
    first = start("--max-age", "1", env=env)
    until(lambda: collected() == 1)        # it is collecting: the waiters' deadlines are measured from here on
    got = [finish(p) for p in [first] + [start("--max-age", "1", env=env) for _ in range(5)]]
    same = max(sum(r[1] == o[1] for r in got) for o in got)
    chk(f"a collection slower than max-age + wait: at most one of five waiters collects beside it, the others get its answer ({collected()} collections, {same} alike)",
        all(r[0] == 0 and roles(r[1]) == ["one"] for r in got) and collected() <= 2 and same >= 5)


def ages():
    """How old an answer a waiter takes: as old as the collection ran (the monotonic clock: a sleep does not count), with a bound."""
    import pathlib, re
    sys.path.insert(0, sys.argv[1])
    import shared_snapshot as sh
    os.environ.pop("AGENT_TOP_SHARE_WAIT_S", None)
    folder = pathlib.Path(tmp, "shared")
    folder.mkdir()
    fl = lambda max_age=12.0: sh.Flight(folder, "k" * 64, max_age)

    def published(ran=None, ago=0.0):
        """A snapshot begun `ago` s ago by a collection that ran for `ran` s (None: nobody measured it)."""
        f = fl()
        f.path.write_bytes(b"")
        if ran is not None:
            f.began = time.monotonic() - ran
        f.publish("x", time.time() - ago)
        head, body = read(f.path).split(b"\n", 1)
        return f.path, json.loads(head), body

    def taken(ran, ago, max_age=12.0):
        published(ran, ago)
        return fl(max_age)._read(came=time.time() - 5) == "x"

    chk("a waiter takes a 35 s collection, up to max-age older than it ran",
        taken(35, 40) and taken(35, 32, max_age=2))
    chk("a 20 s sleep during a 35 s collection is not its run: refused", taken(35, 40) and not taken(35, 55))
    chk("a 1 s collection dated 25 s ago is refused", taken(1, 8) and not taken(1, 25))
    chk("however long it ran, the age is bounded", taken(200, 90) and not taken(200, 115))
    chk("a file without a duration keeps the fixed tolerance", taken(None, 25) and not taken(None, 40))
    chk("a collection nobody measured writes no duration", "took" not in published()[1])
    spoiled = []
    for bad in (float("inf"), float("nan"), -1, "x", None):
        path, head, body = published(1)
        path.write_bytes(json.dumps({**head, "took": bad}).encode() + b"\n" + body)
        spoiled.append(fl()._read())
    chk(f"a duration that is not one makes the file one to ignore {spoiled}", spoiled == [None] * 5)
    with open(os.path.join(sys.argv[1], "..", "hooks", "agent-top.tsx")) as fh:
        limit = int(re.search(r"CALL_TIMEOUT_MS = (\d+)", fh.read())[1]) / 1000
    first, late = fl().waits
    chk(f"default waits ({first:g} + {late:g} s) leave 25 s of the mod's {limit:g} s for a collection, and a 35 s one is not doubled",
        35 + 5 <= first and first + late <= limit - 25 and sh.LONG_S == limit)


def environment():
    """Every variable a collection asks for is in the key or in ENV_ELSEWHERE: a new read must be put in one of them."""
    trace = r"""
import contextlib, importlib.machinery, importlib.util, io, json, os, sys
bin_ = os.path.realpath(sys.argv[1])
asked = set()
class Rec(type(os.environ)):
    def __getitem__(self, k):   # an unset one: a bulk copy of the environment reads only set ones
        try:
            return super().__getitem__(k)
        except KeyError:
            f = sys._getframe(1)
            while f and (os.path.basename(f.f_code.co_filename) in ("os.py", "_collections_abc.py") or "frozen" in f.f_code.co_filename):
                f = f.f_back
            if f and os.path.realpath(f.f_code.co_filename).startswith(bin_ + os.sep):
                asked.add(k)
            raise
os.environ.__class__ = Rec
sys.path.insert(0, bin_)
ld = importlib.machinery.SourceFileLoader("agent_top", os.path.join(bin_, "agent-top"))
top = importlib.util.module_from_spec(importlib.util.spec_from_loader("agent_top", ld)); ld.exec_module(top)
with contextlib.redirect_stdout(io.StringIO()):
    top.main(["--json", "--agent", "one"])
import limit_pace, shared_snapshot as sh
limit_pace.stage_lock("stage-a")
print(json.dumps([sorted(asked), sorted({*sh.ENV_KEYS, *sh.ENV_DIRS, *sh.ENV_ELSEWHERE})]))
"""
    user = os.path.join(tmp, "user")
    mkhome(os.path.join(user, "agent-hub"), "one")
    p = subprocess.run([sys.executable, "-c", trace, sys.argv[1]], capture_output=True, text=True, env={"HOME": user, "PATH": ENV["PATH"]})
    if p.returncode:
        print(p.stderr[-1500:])
    asked, known = json.loads(p.stdout or "[[], []]")
    chk(f"the trace sees the reads ({len(asked)})", {"AGENT_TOP_IDLE_S", "AGENT_HUB_LIMIT_PACE", "AGENT_BOARD_FILE", "CODEX_HOME"} <= set(asked))
    chk(f"each is in the key or accounted for {sorted(set(asked) - set(known))}", asked and not set(asked) - set(known))


def limits():
    missing = os.path.join(tmp, "nohome")
    rc, out, _ = finish(start(*A, env={"AGENT_HUB_HOME": missing}))
    chk("a home that does not exist is not created", rc == 0 and not os.path.exists(missing))
    blocked = os.path.join(tmp, "blocked")
    open(blocked, "w").close()
    chk("an unusable state directory collects as before", runs(*A, env={"AGENT_HUB_STATE_DIR": blocked})[0] == 1)
    for bad in (["--json", "--max-age", "0"], ["--json", "--max-age", "nan"], ["--json", "--max-age", "x"], ["--once", "--max-age", "5"]):
        p = subprocess.run([top, *bad], capture_output=True, text=True, env=ENV)
        chk(f"{' '.join(bad)}: usage error", p.returncode == 2 and "max-age" in p.stderr)


globals()[group]()
sys.exit(1 if fails else 0)
PY
# the groups share nothing (each has its own homes and `ps` log), so they run side by side
GROUPS_="parallel separate settings corrupt foreign killed hung slower ages flights environment limits"
for g in $GROUPS_; do
  mkdir "$S/$g"
  python3 "$S/probe.py" "$B" "$S/$g" "$g" > "$S/$g.out" 2>&1 &
  eval "pid_$g=$!"
done
for g in $GROUPS_; do
  eval "wait \$pid_$g"; rc=$?
  cat "$S/$g.out"; check $rc 0 "group $g"
done
exit $fail
