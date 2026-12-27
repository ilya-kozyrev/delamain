#!/bin/bash
# A hub that handed over stops waiting: when the hub role of the stage (roles.json) belongs to another session than the one
# that started the wait, jwait prints one line `REPLACED by hub-N: end the turn, arm nothing` and exits 0; it neither
# delivers nor marks as seen what it has not delivered, and the successor gets it. Every other caller and every registry
# that does not say so plainly keeps the wait. The negatives write their DONE line after the takeover: jwait looks at the
# registry before the journal, so a wait that wrongly gave up would print REPLACED, however slow the machine is.
. "$(dirname "$0")/lib.sh"
# Each part runs in a home of its own, all parts at once (they mostly wait). JWAIT_TEST_FOR: the waits' limit, shorter for a red run.
prep(){ new_home; O=$AGENT_HUB_HOME; export CLAUDE_SESSIONS_DIR=$O/desktop; mkdir -p "$CLAUDE_SESSIONS_DIR/a/b"; }
uid(){ printf '%08d-0000-4000-8000-000000000000' "$1"; }
OLD=$(uid 1); NEW=$(uid 2); EXE=$(uid 3); STEW=$(uid 4); PEER=$(uid 5)
hub(){ "$B/roles" set --stage "$1" hub "$2" --kind "${4:-cli}" --tag "$3" > /dev/null || echo "FAIL setup: roles set hub on $1"; }
stage(){ mkdir -p "$O/$1"; hub "$1" "$OLD" hub-4; "$B/jlog" --stage "$1" --tag exec-1 "an old line" > /dev/null; }
desktop(){ printf '{"sessionId":"local_%s","cliSessionId":"%s","title":"t","isArchived":false}\n' "$1" "$2" > "$CLAUDE_SESSIONS_DIR/a/b/local_$1.json"; }
# W NAME STAGE [VAR=value…] -- [jwait args…]: a hub-shaped wait in the background; its exit code goes to $O/NAME.rc
W(){ local n=$1 s=$2 envs=(X=1); shift 2; while [ "$1" != -- ]; do envs+=("$1"); shift; done; shift
  ( env "${envs[@]}" "$B/jwait" --journal --stage "$s" --tag hub-4 --tag hub --hub-events --settle 0 --for "${JWAIT_TEST_FOR:-100s}" "$@" > "$O/$n.out" 2> "$O/$n.err"
    echo $? > "$O/$n.tmp"; mv "$O/$n.tmp" "$O/$n.rc" ) &
  local i; for i in $(seq 1 600); do   # armed, or over already
    grep -q '^jwait \[.*\]: waiting for' "$O/$n.err" 2>/dev/null && return; [ -e "$O/$n.rc" ] && break; sleep 0.1; done
  echo "FAIL setup: $n never armed: $(tail -3 "$O/$n.err")"; }
rc(){ local i; for i in $(seq 1 1200); do [ -e "$O/$1.rc" ] && { cat "$O/$1.rc"; return; }; sleep 0.1; done; echo never; }
replaced(){ check "$2:$(cat "$O/$1.out")" "0:REPLACED by $3: end the turn, arm nothing" "$4"; }
stays(){ check "$2:$(grep -c 'DONE after' "$O/$1.out"):$(grep -c REPLACED "$O/$1.out")" "0:1:0" "$3"; }
C="CLAUDE_CODE_SESSION_ID"; T_OUT="$(mktemp -d)/part"

# line STAGE MINUTES-AGO TEXT: a journal line with an older stamp
line(){ python3 - "$B" "$1" "$2" "$3" <<'PY'
import datetime as dt, sys
sys.path.insert(0, sys.argv[1])
import hubcore as hc
at = hc.now() - dt.timedelta(minutes=int(sys.argv[3])); p = hc.journal_path(sys.argv[2], at.date()); p.parent.mkdir(parents=True, exist_ok=True)
with open(p, "a") as fh: fh.write(f"- {at:%H:%M} {sys.argv[4]}\n")
PY
}

# ---- 1. running waits end, whatever their form; an undelivered line stays unseen
part1(){ prep
mkdir -p "$O/peer"; hub peer "$PEER" hub-9
stage s1
env $C=$OLD "$B/jwait" --journal --stage s1 --tag hub --for 1s --caller c-bg > /dev/null 2>&1   # its first run: the baseline
W bg s1 $C=$OLD -- --caller c-bg
W st s1 $C=$OLD HUB_TAG=hub-4 -- --caller c-st --stream
W cf s1 $C=$OLD -- --caller c-cf --after-takeover
"$B/jlog" --stage s1 --tag peer-hub-9 "@hub FYI held before the takeover" > /dev/null
sleep 3   # let the waits read and hold the line: the state below must not have it as seen
t0=$(date +%s); hub s1 $NEW hub-5
r=$(rc bg); el=$(( $(date +%s) - t0 ))
replaced bg "$r" hub-5 "a running background wait of the replaced hub"
[ $el -le 30 ]; check $? 0 "…within 30 s of the takeover (${el}s)"
replaced st "$(rc st)" hub-5 "a running stream of the replaced hub"
[ -e "$O/.jwait-state/s1/c-bg.armed.json" ]; check $? 1 "…no armed file is left behind"
env $C=$OLD "$B/jwait" --journal --stage s1 --tag hub-4 --tag hub --hub-events --settle 0 --for 3s --caller c-bg --after-takeover > $O/again.out 2>&1
grep -q 'held before the takeover' $O/again.out; check $? 0 "the undelivered line was not marked as seen"
"$B/jlog" --stage s1 --tag hub-5 "DONE after: --after-takeover keeps waiting" > /dev/null
check "$(rc cf):$(grep -c 'DONE after' $O/cf.out):$(grep -c REPLACED $O/cf.out)" "0:1:0" "--after-takeover: the wait for the successor's own line goes on"
# armed anew by habit, an alarm, a file wait
env $C=$OLD "$B/jwait" --journal --stage s1 --tag hub --for ${JWAIT_TEST_FOR:-60s} > $O/re.out 2>/dev/null; replaced re $? hub-5 "a wait armed after the takeover ends at once"
env $C=$OLD HUB_STAGE=s1 HUB_TAG=hub-4 "$B/jwait" --for ${JWAIT_TEST_FOR:-60s} --note round > $O/al.out 2>/dev/null; replaced al $? hub-5 "…an alarm of the replaced hub too"
echo "AWAITING ANSWER ship?" > $O/q.log
env $C=$OLD HUB_STAGE=s1 "$B/jwait" --file $O/q.log --for ${JWAIT_TEST_FOR:-60s} --caller c-f > $O/fi.out 2>/dev/null; replaced fi $? hub-5 "…and a file wait"
"$B/jwait" --file $O/q.log --settle 0 --for 20s --caller c-f 2>/dev/null | grep -q 'ship?'; check $? 0 "…whose line is still unseen"
}

# ---- 2. negatives: other callers on the same stage, and the new holder
part2(){ prep
mkdir -p "$O/peer"; hub peer "$PEER" hub-9; stage s2; "$B/roles" set --stage s2 steward $STEW --kind cli --tag steward > /dev/null
W ex s2 $C=$EXE HUB_TAG=exec-7 -- --caller n-ex
W in s2 $C=$OLD HUB_TAG=exec-8 -- --caller n-in
W ro s2 $C=$STEW -- --caller n-ro
W ow s2 -- --caller n-ow
W ot s2 HUB_TAG=hub-4 -- --caller n-ot
W pe s2 $C=$PEER HUB_STAGE=peer -- --caller n-pe
W ne s2 $C=$NEW -- --caller n-ne
hub s2 $NEW hub-5; "$B/jlog" --stage s2 --tag exec-1 "DONE after the takeover" > /dev/null
stays ex "$(rc ex)" "negative: an executor"
stays in "$(rc in)" "negative: a caller with the hub's session id but a tag of its own"
stays ro "$(rc ro)" "negative: another role of the stage"
stays ow "$(rc ow)" "negative: an owner's shell"
stays ot "$(rc ot)" "negative: \$HUB_TAG alone does not make a caller the hub"
stays pe "$(rc pe)" "negative: another stage's hub waiting on this stage"
stays ne "$(rc ne)" "negative: the new holder"
}

# ---- 3. a registry that does not say that another session took over
part3(){ prep
broken(){ # NAME LABEL PYTHON-STATEMENTS over path p and dict d; the wait stays, then a real takeover still ends the next one
  stage "$1"; W "$1" "$1" $C=$OLD -- --caller "r-$1"
  python3 - "$O/$1/roles.json" "$3" <<'PY'
import json, os, pathlib, sys
p = pathlib.Path(sys.argv[1]); d = json.loads(p.read_text())
exec(sys.argv[2])
PY
  "$B/jlog" --stage "$1" --tag exec-1 "DONE after the damage" > /dev/null
  stays "$1" "$(rc "$1")" "negative: $2"; }
OTHER="d['roles']['hub'] = dict(d['roles']['hub'], session='$NEW', cli_session_id='$NEW', tag='hub-5')"
broken b1 "roles.json is gone" "p.unlink()" &
broken b2 "a half-written roles.json" "$OTHER; s = json.dumps(d); p.write_text(s[:len(s) // 2])" &
broken b3 "a hub role without a session" "$OTHER; d['roles']['hub'].update(session='', cli_session_id=''); p.write_text(json.dumps(d))" &
broken b4 "a hub role that is not a record" "d['roles']['hub'] = 'hub-5'; p.write_text(json.dumps(d))" &
broken b5 "a retired hub with no new one" "d['roles'].pop('hub'); p.write_text(json.dumps(d))" &
broken b6 "a registry that is not an object" "p.write_text('[]')" &
if [ "$(id -u)" != 0 ]; then broken b7 "an unreadable roles.json" "$OTHER; p.write_text(json.dumps(d)); p.chmod(0)"; chmod 600 $O/b7/roles.json; fi &
stage b8; cp $O/b8/roles.json $O/keep.json; W b8 b8 $C=$OLD -- --caller r-b8
printf '{"roles": {"hub"' > $O/b8/roles.json; sleep 3; cp $O/keep.json $O/b8/roles.json; hub b8 $NEW hub-5
replaced b8 "$(rc b8)" hub-5 "control: once the damaged registry is whole again, the takeover in it ends the wait"
wait
# a wait that starts while a registry is damaged: its own stage's, or any other's (the caller's own stage is looked up in all)
[ "$(id -u)" = 0 ] || chmod 0 $O/b7/roles.json
W b9 b6 $C=$OLD HUB_TAG=hub-4 -- --caller r-b9; W b0 b5 $C=$OLD HUB_TAG=hub-4 -- --caller r-b0
for s in b5 b6; do "$B/jlog" --stage $s --tag exec-1 "DONE after the start" > /dev/null; done; chmod 600 $O/b7/roles.json
stays b9 "$(rc b9)" "negative: a wait that starts on a damaged registry"
stays b0 "$(rc b0)" "negative: a wait that starts while other stages' registries are damaged"
}

# ---- 4. the same hub under another record of itself
part4(){ prep
X=$(uid 11); CLI1=$(uid 12); CLI2=$(uid 13)
stage i1; W i1 i1 $C=$OLD -- --caller i-1; hub i1 $OLD hub-6
"$B/jlog" --stage i1 --tag exec-1 "DONE after a resume" > /dev/null; stays i1 "$(rc i1)" "negative: a resumed session registered again under the same id"
# Desktop: the wait was started by the CLI before its restart; the registry then names the new CLI under the same local_ id
desktop $X $CLI1; stage i2; hub i2 local_$X hub-4 desktop
W i2 i2 $C=$CLI1 CLAUDE_CODE_HOST_SESSION_ID=local_$X -- --caller i-2
W i3 i2 $C=$CLI1 -- --caller i-3   # the same without the host id in its environment
desktop $X $CLI2; hub i2 local_$X hub-4 desktop
"$B/jlog" --stage i2 --tag exec-1 "DONE after a Desktop restart" > /dev/null
stays i2 "$(rc i2)" "negative: a Desktop hub whose CLI restarted under the same local_ id"
stays i3 "$(rc i3)" "…also when the wait sees no host id"
W i4 i2 $C=$CLI2 CLAUDE_CODE_HOST_SESSION_ID=local_$X -- --caller i-4; hub i2 $NEW hub-5
replaced i4 "$(rc i4)" hub-5 "control: the Desktop hub is replaced by another session"
# a hub registered by its CLI id, then under its Desktop id
desktop $X $CLI1; stage i5; "$B/roles" set --stage i5 hub $CLI1 --kind cli --tag hub-4 > /dev/null
W i5 i5 $C=$CLI1 -- --caller i-5; hub i5 local_$X hub-4 desktop
"$B/jlog" --stage i5 --tag exec-1 "DONE after a new form of the id" > /dev/null; stays i5 "$(rc i5)" "negative: the same session registered under its Desktop id"
# Codex: a self-refresh rewrites the record of the same thread; another thread is a successor
stage i6; W i6 i6 CODEX_THREAD_ID=$OLD AGENT_HUB_ENGINE=codex -- --caller i-6
python3 - $O/i6/roles.json <<'PY'
import json, pathlib, sys
p = pathlib.Path(sys.argv[1]); d = json.loads(p.read_text())
d['roles']['hub'].update(surface='desktop', host='codex-app', cwd='/x', observed={'model': 'm'}); p.write_text(json.dumps(d))
PY
"$B/jlog" --stage i6 --tag exec-1 "DONE after a self-refresh" > /dev/null; stays i6 "$(rc i6)" "negative: a Codex hub after a native self-refresh"
W i7 i6 CODEX_THREAD_ID=$OLD AGENT_HUB_ENGINE=codex -- --caller i-7; hub i6 $NEW hub-5
replaced i7 "$(rc i7)" hub-5 "control: a Codex hub replaced by another thread"
# a headless hub is registered twice: as the agent `hub-4` and as the hub; the agent's record outlives the shift
stage i8; "$B/roles" set --stage i8 hub-4 $OLD --kind headless --tag hub-4 > /dev/null
python3 - $O/i8/roles.json <<'PY'
import json, pathlib, sys
p = pathlib.Path(sys.argv[1]); d = json.loads(p.read_text()); d['roles'] = dict(sorted(d['roles'].items(), reverse=True)); p.write_text(json.dumps(d))
PY
W i8 i8 $C=$OLD HUB_TAG=hub-4 -- --caller i-8; hub i8 $NEW hub-5
replaced i8 "$(rc i8)" hub-5 "a headless hub that is also registered as an agent"
# a former hub that now plays another role of the stage
stage s1; hub s1 $NEW hub-5; "$B/roles" set --stage s1 reviewer $OLD --kind cli --tag reviewer > /dev/null
W rv s1 $C=$OLD -- --caller i-9; "$B/jlog" --stage s1 --tag exec-1 "DONE after a change of role" > /dev/null
stays rv "$(rc rv)" "negative: a former hub that waits as another role"
}

# ---- 5. the cost of the check: one stat per cycle while the file does not change
part5(){ prep; mkdir -p $O/s1; hub s1 $NEW hub-5
python3 - "$B" "$O" $NEW <<'PY'
import importlib.machinery, importlib.util, os, sys
sys.path.insert(0, sys.argv[1]); os.environ["CLAUDE_CODE_SESSION_ID"] = sys.argv[3]
import hubcore as hc
loader = importlib.machinery.SourceFileLoader("jwait_cli", sys.argv[1] + "/jwait")
jw = importlib.util.module_from_spec(importlib.util.spec_from_loader("jwait_cli", loader)); loader.exec_module(jw)
guard = jw.Replaced("s1", "hub-5"); path = str(hc.roles_path("s1")); assert guard.by() is None
calls = {"stat": 0, "load": 0}; stat, load = os.stat, hc.roles_load
def count_stat(p, *a, **k):
    calls["stat"] += str(p) == path; return stat(p, *a, **k)
def count_load(s):
    calls["load"] += 1; return load(s)
os.stat, hc.roles_load = count_stat, count_load
for _ in range(50): guard.by()
assert calls == {"stat": 50, "load": 0}, calls
os.utime(path); guard.by(); assert calls["load"] == 1, calls   # control: a changed file is read again
PY
check $? 0 "50 cycles over an unchanged registry: 50 stats, no read"
}

# ---- 6. nothing is lost between the two: `hub takeover` starts the successor's --since at the oldest held line the old hub
# never got, though it is older than the handoff
part6(){ prep; mkdir -p "$O/peer"; hub peer "$PEER" hub-9
since_age(){ python3 - "$1" <<'PY'
import datetime as dt, re, sys
t = dt.datetime.fromisoformat(re.search(r"jwait --journal .*--since (\S+)", open(sys.argv[1]).read())[1]).replace(tzinfo=dt.timezone.utc)
print(round((dt.datetime.now(dt.timezone.utc) - t).total_seconds() / 60))
PY
}
between(){ [ "$1" -ge "$2" ] && [ "$1" -le "$3" ]; check $? 0 "$4 (--since $1 min ago)"; }
shift_age(){ python3 - "$O/$1/roles.json" <<'PY'
import datetime as dt, json, pathlib, sys
p = pathlib.Path(sys.argv[1]); d = json.loads(p.read_text())
d["roles"]["hub"]["set_at"] = (dt.datetime.now(dt.timezone.utc) - dt.timedelta(hours=5)).isoformat(); p.write_text(json.dumps(d))
PY
}
for s in h1 h2; do
  stage $s; shift_age $s; printf '# Handoff "Hub %s #4" → "Hub %s #5" — %s\n\n## 0. First steps\nGo on.\n' $s $s $s > $O/$s/HANDOFF-hub-x.md
  W $s $s $C=$OLD --
done
line h1 20 "[peer-hub-9] @hub FYI held and never delivered"
line h1 300 "[peer-hub-9] @hub FYI far too old to be held"
line h2 20 "[exec-1] DONE delivered to the old hub"
check "$(rc h2):$(grep -c 'delivered to the old hub' $O/h2.out)" "0:1" "setup: the old hub of h2 got its line"
sleep 3
for s in h1 h2; do env $C=$NEW "$B/hub" takeover --stage $s --session $NEW --handoff $O/$s/HANDOFF-hub-x.md --no-project > $O/$s.dig 2>&1; check $? 0 "takeover of $s"; done
replaced h1 "$(rc h1)" hub-5 "the old hub's wait ends without the held line"
between "$(since_age $O/h1.dig)" 19 25 "the successor starts at the held line, not at the handoff nor at a line hours old"
between "$(since_age $O/h2.dig)" 0 5 "control: a line the old hub got moves nothing"
env $C=$NEW "$B/hub" takeover --stage h1 --session $NEW --handoff $O/h1/HANDOFF-hub-x.md --no-project > $O/h1r.dig 2>&1
between "$(since_age $O/h1r.dig)" 19 25 "a re-run of the takeover prints the same start"
cmd=$(grep '^jwait --journal ' $O/h1.dig | head -1 | sed 's/ --stream//; s/^jwait //')
eval "env $C=$NEW \"$B/jwait\" $cmd --settle 0 --for 20s" > $O/succ.out 2>&1
grep -q 'held and never delivered' $O/succ.out; check $? 0 "the successor's first wait delivers the held line"
}

# ---- 7. round 1 of the review: a wait of `await`, an unreadable registry of the caller's own stage, NEXT WAIT
part7(){ prep
stage a1; : > $O/ci.log
env $C=$OLD HUB_TAG=hub-4 "$B/await" --stage a1 --ok PASSED --label CI --log $O/aw.log -- "$B/jwait" --stage a1 --file $O/ci.log --settle 0 --for 100s > $O/aw.out 2>&1
for i in $(seq 1 600); do grep -q 'waiting for' $O/aw.log 2>/dev/null && break; sleep 0.1; done
hub a1 $NEW hub-5; sleep 5
check "$(grep -c '@hub PASSED CI' "$(journal a1)"):$(grep -c REPLACED $O/aw.log)" "0:0" "a wait run by await goes on after the role changed hands"
echo "pipeline is green" >> $O/ci.log
for i in $(seq 1 600); do grep -q '@hub PASSED CI' "$(journal a1)" && break; sleep 0.1; done
check "$(grep -c '@hub PASSED CI' "$(journal a1)"):$(grep -c 'pipeline is green' $O/aw.log)" "1:1" "…and journals its word once the file has the line"
env $C=$OLD AWAIT_SESSION=$EXE "$B/jwait" --journal --stage a1 --tag hub --for 5s > $O/am.out 2>/dev/null
replaced am $? hub-5 "control: the mark of another session's await does not keep a replaced hub waiting"
"$B/jlog" --stage a1 --tag exec-1 "DONE after the end" > /dev/null
env $C=$OLD "$B/jwait" --journal --stage a1 --tag hub --hub-events --settle 0 --for 20s --since 00:00 --after-takeover > $O/nw.out 2>&1
check "$?:$(grep -c 'DONE after the end' $O/nw.out):$(grep -c 'NEXT WAIT' $O/nw.out)" "0:1:0" "--after-takeover prints no NEXT WAIT"
env $C=$NEW "$B/jwait" --journal --stage a1 --tag hub --hub-events --settle 0 --for 20s --since 00:00 > $O/nx.out 2>&1
check "$?:$(grep -c 'NEXT WAIT' $O/nx.out)" "0:1" "control: an ordinary wait prints it"
[ "$(id -u)" = 0 ] && return   # root reads everything
stage u1; stage u2; hub u2 $PEER hub-9; chmod 0 $O/u1/roles.json
env $C=$OLD HUB_STAGE=u1 "$B/broadcast" --dry-run "a line" > $O/bc.out 2>&1; rc=$?
[ $rc != 0 ] && ! grep -q '\[owner\]\|as owner' $O/bc.out; check $? 0 "broadcast: a hub whose own registry cannot be read does not sign as the owner (exit $rc)"
env $C=$PEER HUB_TAG=hub-9 "$B/jwait" --journal --stage u2 --for 1s > $O/u2.out 2>&1; check $? 3 "one unreadable registry of another stage does not stop a wait"
env $C=$PEER "$B/jwait" --for 1s > $O/u3.out 2>&1; check $? 3 "…nor one that has to find its stage"
env $C=$OLD "$B/jwait" --journal --stage u1 --for 1s > $O/u1.out 2>&1; check $? 1 "the caller's own unreadable registry is an error, as before"
chmod 600 $O/u1/roles.json
# round 2: registered in two stages under different tags, and the registry with $HUB_TAG is the unreadable one
TWO=$(uid 7); mkdir -p $O/w1 $O/w2; hub w1 $TWO hub-44; "$B/roles" set --stage w2 exec $TWO --kind cli --tag exec-7 > /dev/null
env $C=$TWO HUB_TAG=hub-44 "$B/jwait" --for 1s > $O/w0.out 2>&1; check $? 3 "control: \$HUB_TAG finds its stage while the registry can be read"
chmod 0 $O/w1/roles.json
env $C=$TWO HUB_TAG=hub-44 "$B/jwait" --for 1s > $O/w1.out 2>&1; check $? 1 "\$HUB_TAG not found and a registry unreadable: an error, not the stage of another tag"
chmod 600 $O/w1/roles.json
}

# ---- 8. …and what the successor's first wait gets: no handoff file, a young shift, an inherited line, a narrow wait beside
# the hub's own, a line to the previous number
part8(){ prep; mkdir -p "$O/peer"; hub peer "$PEER" hub-9; THIRD=$(uid 6)
take(){ local s=$1 id=$2 out=$3; shift 3; env $C=$id "$B/hub" takeover --stage $s --session $id --no-project "$@" > $O/$out 2>&1 || echo "FAIL setup: takeover of $s: $(tail -2 $O/$out)"; }
first(){ # DIGEST SESSION OUT: run the first jwait that a digest prints
  local cmd; cmd=$(grep '^jwait --journal ' $O/$1 | head -1 | sed 's/ --stream//; s/^jwait //'); eval "env $C=$2 \"$B/jwait\" $cmd --settle 0 --for 5s" > $O/$3 2>&1; }
note(){ printf '# Handoff "Hub %s #4" → "Hub %s #5" — %s\n\n## 0. First steps\nGo on.\n' $1 $1 $1 > $O/$1/HANDOFF-hub-x.md; }
got(){ grep -q "$2" $O/$1; check $? "$3" "$4"; }
# F3: a takeover by hand, with no handoff file
stage k1; W k1 k1 $C=$OLD --; line k1 20 "[peer-hub-9] @hub FYI held, no handoff"; sleep 3; take k1 $NEW k1.dig
replaced k1 "$(rc k1)" hub-5 "k1: the old hub is replaced"
first k1.dig $NEW k1.new; got k1.new 'held, no handoff' 0 "no handoff file: the successor still gets the held line"
mkdir -p $O/k1b; take k1b $OLD k1b.dig; take k1b $OLD k1b2.dig
check "$(grep -c '^jwait --journal .*--since' $O/k1b2.dig)" 0 "control: the first hub of a stage, taken again, gets no --since"
# F4: the line came in the minute the old hub was registered (set_at has seconds, the journal has not)
stage k2; note k2; W k2 k2 $C=$OLD --
python3 - $O/k2/roles.json <<'PY'
import datetime as dt, json, pathlib, sys
p = pathlib.Path(sys.argv[1]); d = json.loads(p.read_text())
at = dt.datetime.now(dt.timezone.utc) - dt.timedelta(minutes=10)
d["roles"]["hub"]["set_at"] = at.replace(second=59).isoformat(); p.write_text(json.dumps(d))
PY
line k2 10 "[peer-hub-9] @hub FYI in the minute of the registration"; sleep 3; take k2 $NEW k2.dig --handoff $O/k2/HANDOFF-hub-x.md
rc k2 > /dev/null; first k2.dig $NEW k2.new; got k2.new 'in the minute of the registration' 0 "a line of the minute the old hub was registered in reaches the successor"
# F5: hub-5 inherits the line of hub-4, holds it and hands over to hub-6 at once; what hub-4 did get does not come back
stage k3; note k3; W k3 k3 $C=$OLD --; line k3 25 "[exec-1] DONE shown to hub-4"; rc k3 > /dev/null; W k3b k3 $C=$OLD --
line k3 20 "[peer-hub-9] @hub FYI inherited twice"; sleep 3; take k3 $NEW k3.dig --handoff $O/k3/HANDOFF-hub-x.md; rc k3b > /dev/null
W k3c k3 $C=$NEW HUB_TAG=hub-5 -- --since "$(utc_iso -22)"; sleep 3; take k3 $THIRD k3c.dig --handoff $O/k3/HANDOFF-hub-x.md
replaced k3c "$(rc k3c)" hub-6 "k3: the second hub is replaced while it holds the line"
first k3c.dig $THIRD k3.new; got k3.new 'inherited twice' 0 "a line held by two hubs in turn reaches the third"
got k3.new 'shown to hub-4' 1 "control: a line that the hub before last got does not come back"
# F6: the wait `hub succeed` prints runs beside the hub's own, with the same caller, and ends first
stage k4; note k4; W k4 k4 $C=$OLD --
line k4 20 "[peer-hub-9] @hub FYI held beside a narrow wait"; sleep 3
# the narrow wait of `hub succeed`: only --match, so the held line is not for it
( env $C=$OLD "$B/jwait" --journal --stage k4 --match 'narrow event' --settle 0 --for 60s --after-takeover > $O/k4n.out 2> $O/k4n.err; echo $? > $O/k4n.rc ) &
armed $O/k4n.err; "$B/jlog" --stage k4 --tag x "narrow event" > /dev/null; check "$(rc k4n)" 0 "k4: the narrow wait ended on its event"
take k4 $NEW k4.dig --handoff $O/k4/HANDOFF-hub-x.md; replaced k4 "$(rc k4)" hub-5 "k4: the old hub is replaced"
first k4.dig $NEW k4.new; got k4.new 'held beside a narrow wait' 0 "a narrow wait beside the hub's own does not take the held line from the successor"
# F7: lines to the previous number: one before the takeover that nobody got, one after it
stage k5; note k5; line k5 20 "[exec-1] @hub-4 the answer is needed"; take k5 $NEW k5.dig --handoff $O/k5/HANDOFF-hub-x.md
"$B/jlog" --stage k5 --tag exec-1 "@hub-4 one more thing" > /dev/null
first k5.dig $NEW k5.new; got k5.new 'the answer is needed' 0 "an undelivered line to the previous number reaches the successor"
got k5.new 'one more thing' 0 "…and so does one written after the takeover"
# round 2: hub-4 only passed over a line to hub-5 (and marked it as seen); hub-5 is replaced before it delivers it
stage k6; note k6; W k6 k6 $C=$OLD --; line k6 20 "[exec-1] @hub-5 written ahead"; line k6 20 "[exec-1] DONE for hub-4"; rc k6 > /dev/null
take k6 $NEW k6.dig --handoff $O/k6/HANDOFF-hub-x.md
W k6b k6 $C=$NEW HUB_TAG=hub-5 -- --tag hub-5 --settle 60 --since "$(utc_iso -22)"; sleep 3; take k6 $THIRD k6c.dig --handoff $O/k6/HANDOFF-hub-x.md
replaced k6b "$(rc k6b)" hub-6 "k6: the second hub is replaced before it delivers"
first k6c.dig $THIRD k6.new; got k6.new 'written ahead' 0 "a line that an earlier hub only passed over reaches the third"
# round 2: the state file of a hub long gone cannot be read (a directory: an error for root too)
stage k7; note k7; mkdir -p $O/.jwait-state/hub-2.json
python3 - $O/k7/roles.json <<'PY'
import json, pathlib, sys
p = pathlib.Path(sys.argv[1]); d = json.loads(p.read_text()); d["retired"].insert(0, {"role": "hub", "tag": "hub-2", "session": "gone"}); p.write_text(json.dumps(d))
PY
line k7 20 "[peer-hub-9] @hub FYI beside a broken state file"; take k7 $NEW k7.dig --handoff $O/k7/HANDOFF-hub-x.md
first k7.dig $NEW k7.new; got k7.new 'beside a broken state file' 0 "an unreadable state file of an old hub does not stop the search"
wait; }

PARTS="${JWAIT_TEST_PARTS:-1 2 3 4 5 6 7 8}"
for i in $PARTS; do ( fail=0; "part$i"; echo "rc=$fail" ) > "$T_OUT.$i" 2>&1 & done; wait
for i in $PARTS; do grep -v '^rc=' "$T_OUT.$i"; grep -q '^rc=0$' "$T_OUT.$i" && ! grep -q '^FAIL' "$T_OUT.$i" || fail=1; done
exit $fail
