#!/bin/bash
# Lessons of the shift (AGENT_HUB_HANDOFF_LESSONS, hub home only, off by default): with the setting on, `hub handoff` adds an
# optional § 7 and `--finish` / `succeed --handoff` WARN (never refuse) while it holds TODO; <stage>/lessons.md is pointed at
# by the takeover digest whenever it exists. Off, the draft is what it always was.
. "$(dirname "$0")/lib.sh"
new_home; R=$AGENT_HUB_HOME; HUB1=11111111-1111-4111-8111-111111111111; HUB2=22222222-2222-4222-8222-222222222222
export CLAUDE_BIN=$T/fake_claude_bg.py FAKE_AGENTS=none FAKE_BG_LOG=$R/bg.log   # never the real `claude`
$B/hub start --stage stage-a --session $HUB1 > $R/start.out 2>&1; check $? 0 "setup: hub start"
C=$R/stage-a/coordinator; L=$R/stage-a/lessons.md
WARN='ATTENTION: § 7 (lessons) still holds TODO'
# fill_012 SRC DST: TODO of § 0–2 replaced, the rest (§ 3–7) untouched
fill_012() { python3 - "$1" "$2" <<'PY'
import re, sys
t = open(sys.argv[1], encoding="utf-8").read()
out = []
for p in re.split(r"(?m)^(?=## )", t):
    m = re.match(r"## (\d)\.", p)
    out.append(p.replace("TODO", "done:") if m and int(m.group(1)) <= 2 else p)
open(sys.argv[2], "w", encoding="utf-8").write("".join(out))
PY
}

# 1. off (the default)
$B/hub handoff --stage stage-a --n 1 --out $C/off.md > $R/o1.out 2>&1; check $? 0 "off: the draft is written"
grep -q '^## 7\.' $C/off.md; check $? 1 "off: no § 7"
fill_012 $C/off.md $C/off-filled.md
$B/hub handoff --stage stage-a --finish --handoff $C/off-filled.md > $R/o2.out 2> $R/o2.err; check $? 0 "off: --finish on a filled draft passes"
grep -q 'lessons' $R/o2.err; check $? 1 "off: no lessons warning"
$B/hub takeover --stage stage-a --session $HUB2 --handoff $C/off-filled.md --dry-run > $R/o3.out 2>&1; check $? 0 "off: takeover dry run"
grep -q 'Lessons of earlier shifts' $R/o3.out; check $? 1 "off: no lessons line in the digest without a file"

# 2. on, through the hub home's config.json: a JSON boolean and the word "on"
echo '{"AGENT_HUB_HANDOFF_LESSONS": true}' > $R/config.json
$B/hub handoff --stage stage-a --n 1 --out $C/on1.md > $R/n1.out 2>&1; check $? 0 "on (true): the draft is written"
grep -q '^## 7\. Lessons of this shift' $C/on1.md && grep -q "$L" $C/on1.md; check $? 0 "on (true): § 7 with the real path of lessons.md"
sed -n '/^## 7\./,$p' $C/on1.md | grep -q 'TODO ids (L-…)' && sed -n '/^## 7\./,$p' $C/on1.md | grep -q 'TODO "L-… helped'; check $? 0 "on: § 7 has its TODO"
grep -q '^Open lessons to judge: none yet$' $C/on1.md; check $? 0 "on: no lessons file: \"none yet\""
python3 - $C/on1.md <<'PY'
import sys
t = open(sys.argv[1], encoding="utf-8").read()
assert t.index("## 6. Skills") < t.index("## 7. Lessons") < t.index("<!-- Last [hub-1] journal lines"), "order"
PY
check $? 0 "on: § 7 comes after § 6 and before the journal comment"
echo '{"AGENT_HUB_HANDOFF_LESSONS": "on"}' > $R/config.json
$B/hub handoff --stage stage-a --n 1 --out $C/on2.md > $R/n2.out 2>&1; check $? 0 "on (\"on\"): the draft is written"
grep -q '^## 7\.' $C/on2.md; check $? 0 "on (\"on\"): § 7 is there"

# 3. a lessons file of three entries: proposed, confirmed, retired
cat > $L <<'MD'
# Lessons — stage-a

## L-001 — before merging a change that touches the lock board
- status: proposed
- by: hub-1, 2026-10-20
- lesson: read lock list first.
- evidence: journal 10:12 [hub-1]
- confidence: low

## L-002 — when a reviewer returns no findings in a minute
- status: confirmed: 2026-10-21 hub-2
- by: hub-1, 2026-10-20
- lesson: check that it read the diff.
- evidence: ask Q-A-004
- confidence: medium
- verdict: hub-2 2026-10-21 helped — journal 14:03 [hub-2]

## L-003 — when a worker loops on one test
- status: retired: 2026-10-22 hub-3 — hurt
- by: hub-1, 2026-10-20
- lesson: stop it after three runs.
- evidence: journal 09:00 [hub-1]
- confidence: high
MD
$B/hub handoff --stage stage-a --n 1 --out $C/on3.md > $R/n3.out 2>&1; check $? 0 "on, 3 lessons: the draft is written"
OPEN=$(grep '^Open lessons to judge:' $C/on3.md)
case "$OPEN" in *"L-001 before merging a change that touches the lock board"*"L-002 when a reviewer"*) r=0;; *) r=1;; esac; check $r 0 "on: lists the proposed and the confirmed lesson, in file order"
case "$OPEN" in *L-003*|*"worker loops"*) r=1;; *) r=0;; esac; check $r 0 "on: …and not the retired one"
{ for i in 1 2 3 4 5 6 7 8 9 10; do printf '## L-%03d — cue number %d\n- status: proposed\n- evidence: x\n\n' $((i+10)) $i; done; } >> $L
$B/hub handoff --stage stage-a --n 1 --out $C/on4.md > $R/n4.out 2>&1
grep '^Open lessons to judge:' $C/on4.md | grep -q '… 4 more$'; check $? 0 "on: more than 8 open lessons: the first 8, then \"… 4 more\""
# back to a short file for the digest checks below
cat > $L <<'MD'
## L-001 — first
- status: proposed
- evidence: x

## L-002 — second
- status: confirmed: 2026-10-21 hub-2
- evidence: x

## L-003 — third
- status: retired: 2026-10-22 hub-3 — hurt
- evidence: x
MD

# 4. --finish: a warning, never a refusal
fill_012 $C/on3.md $C/on3-filled.md
$B/hub handoff --stage stage-a --finish --handoff $C/on3-filled.md > $R/f1.out 2> $R/f1.err; check $? 0 "on: § 0–2 filled, § 7 TODO: --finish exits 0"
grep -qF "$WARN — write 0–3 lessons with evidence or \"none: <reason>\"" $R/f1.err; check $? 0 "…with the ATTENTION line on stderr"
grep -q 'handoff ready' $R/f1.out; check $? 0 "…and the ready line"
python3 - $C/on3-filled.md $C/on3-done.md <<'PY'
import re, sys
t = open(sys.argv[1], encoding="utf-8").read()
t = re.sub(r'(?m)^New entries in .*$', 'New entries: none: nothing came up.', t)
t = re.sub(r'(?m)^Verdicts on lessons .*$', 'Verdicts: L-002 helped — journal 14:03 [hub-2]', t)
open(sys.argv[2], "w", encoding="utf-8").write(t)
PY
$B/hub handoff --stage stage-a --finish --handoff $C/on3-done.md > $R/f2.out 2> $R/f2.err; check $? 0 "§ 7 filled: --finish passes"
grep -q 'lessons' $R/f2.err; check $? 1 "…without a lessons warning"
$B/hub handoff --stage stage-a --finish --handoff $C/off-filled.md > $R/f3.out 2> $R/f3.err; check $? 0 "a handoff without § 7 while the setting is on: --finish passes"
grep -qF 'ATTENTION: the handoff has no § 7 (lessons)' $R/f3.err; check $? 0 "…but warns: it was not written from this draft"
$B/hub handoff --stage stage-a --finish --handoff $C/on3.md > $R/f4.out 2> $R/f4.err; check $? 2 "negative: § 0–2 still TODO: --finish still exits 2"
grep -q 'still hold [0-9]* TODO line' $R/f4.err; check $? 0 "…for § 0–2"
$B/hub handoff --stage stage-a --finish --handoff $C/on3.md --allow-todo > $R/f5.out 2> $R/f5.err; check $? 0 "--allow-todo: exit 0"
grep -q 'ATTENTION: --allow-todo' $R/f5.err && grep -qF "$WARN" $R/f5.err; check $? 0 "…both warnings"

# 5. succeed shows the same warning
$B/hub succeed --stage stage-a --handoff $C/on3-filled.md --model opus --effort high --dry-run --cwd $R > $R/s1.out 2> $R/s1.err; check $? 0 "succeed --dry-run on a draft with § 7 TODO: exit 0"
grep -qF "$WARN" $R/s1.err; check $? 0 "…and the same warning"
grep -q '^\[plan\] auto-handoff' $R/s1.out; check $? 0 "…and the plan"
$B/hub succeed --stage stage-a --handoff $C/on3-done.md --model opus --effort high --dry-run --cwd $R > $R/s2.out 2> $R/s2.err; check $? 0 "succeed on a draft with § 7 filled: exit 0"
grep -q 'lessons' $R/s2.err; check $? 1 "…without a warning"
$B/hub succeed --stage stage-a --handoff $C/on3.md --model opus --effort high --dry-run --cwd $R > $R/s3.out 2> $R/s3.err; check $? 2 "negative: succeed on § 0–2 TODO still refuses"

# 6. takeover digest: the lessons line, on or off
$B/hub takeover --stage stage-a --session $HUB2 --handoff $C/on3-done.md --dry-run > $R/t1.out 2>&1; check $? 0 "takeover dry run with lessons.md"
grep -qF "Lessons of earlier shifts — read before planning; at your handoff give a verdict on each that acts in your shift: $L (proposed 1, confirmed 1)" $R/t1.out; check $? 0 "…the digest line with the right counts"
LINE=$(grep '^Lessons of earlier shifts' $R/t1.out | head -1); [ "$(printf %s "$LINE" | wc -c)" -le "$((260 + ${#L}))" ]; check $? 0 "…within 260 bytes besides the path"
echo '{}' > $R/config.json   # setting off again
$B/hub takeover --stage stage-a --session $HUB2 --handoff $C/off-filled.md --dry-run > $R/t2.out 2>&1; check $? 0 "takeover dry run, setting off, lessons.md present"
grep -qF "(proposed 1, confirmed 1)" $R/t2.out; check $? 0 "…the line is there whether or not the setting is on"

# 7. a repository's .agent-hub/config.json cannot switch it (negative control)
PROJ=$(mktemp -d); mkdir -p $PROJ/.git $PROJ/.agent-hub; echo '{"AGENT_HUB_HANDOFF_LESSONS": true}' > $PROJ/.agent-hub/config.json
echo '{}' > $R/config.json   # the home does not set it
( cd $PROJ && $B/hub handoff --stage stage-a --n 1 --out $C/proj.md > $R/p1.out 2> $R/p1.err ); check $? 0 "a repository's config: the draft is written"
grep -q '^## 7\.' $C/proj.md; check $? 1 "…and § 7 is not written: the repository cannot switch the setting on"
# the config layer says why when any setting is read from that repository (the handoff itself reads no repository key)
( cd $PROJ && python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import hubcore; hubcore.setting("AGENT_HUB_DEFAULT_EFFORT")' "$B" ) 2> $R/p2.err
grep -q 'AGENT_HUB_HANDOFF_LESSONS is not a setting this file may set (hub-wide: set it in the hub home' $R/p2.err; check $? 0 "…and the config layer refuses it with the hub-wide warning"

# 8. the 12 KB cut: a large register of facts forces it, § 7 and the journal comment survive whole
echo '{"AGENT_HUB_HANDOFF_LESSONS": true}' > $R/config.json
python3 - $R/stage-a/handoff-facts.sh <<'PY'
import sys
rows = "\n".join(f'echo "| Fact {i} | {"x" * 150} | `cmd {i}` |"' for i in range(120))
open(sys.argv[1], "w").write("#!/bin/sh\n" + rows + "\n")
PY
chmod +x $R/stage-a/handoff-facts.sh
for i in $(seq 1 30); do $B/ask add --stage stage-a --title "Question number $i with a long enough title to fill the digest line well" --by hub-1 > /dev/null 2>&1; done
$B/hub handoff --stage stage-a --n 1 --out $C/big.md > $R/b1.out 2>&1; check $? 0 "big draft: written"
SZ=$(wc -c < $C/big.md | tr -d ' '); [ "$SZ" -le 12288 ]; check $? 0 "…within 12 KB ($SZ bytes)"
grep -q '…cut' $C/big.md; check $? 0 "control: the cut did happen"
grep -q '^## 7\. Lessons of this shift' $C/big.md && grep -q '^Open lessons to judge: L-001 first; L-002 second$' $C/big.md; check $? 0 "…and § 7 survived whole"
tail -n 3 $C/big.md | grep -q -- '-->'; check $? 0 "…and the journal comment is closed"
$B/hub handoff --stage stage-a --finish --handoff $C/big.md --allow-todo > $R/b2.out 2> $R/b2.err; grep -qF "$WARN" $R/b2.err; check $? 0 "…and the cut draft still gets the § 7 warning"
# 9. review edge cases: the cut inside a comment, a damaged lessons.md, a huge id, code blocks, counts per entry
# 9a. the cut fell inside a comment of the front: it is closed before § 7, so a filled § 0–2 passes --finish and the TODO
# of § 7 is still seen. The facts' size is stepped until the cut point lands inside one.
for n in $(seq 40 4 140); do
  python3 - $R/stage-a/handoff-facts.sh $n <<'PY2'
import sys
rows = "\n".join(f'echo "| Fact {i} | {"x" * 60} | `cmd {i}` |"' for i in range(int(sys.argv[2])))
open(sys.argv[1], "w").write("#!/bin/sh\n" + rows + "\n")
PY2
  rm -f $C/cut-$n.md; $B/hub handoff --stage stage-a --n 1 --out $C/cut-$n.md > /dev/null 2>&1
  python3 - $C/cut-$n.md <<'PY2' && { CUT=$C/cut-$n.md; break; }
import sys
t = open(sys.argv[1], encoding="utf-8").read(); front = t[:t.index("## 7. Lessons")]
i = front.rfind("…cut")
sys.exit(0 if i > 0 and front.rfind("<!--", 0, i) > front.rfind("-->", 0, i) else 1)
PY2
done
[ -n "${CUT:-}" ]; check $? 0 "setup: a draft whose cut lands inside a comment (${CUT:-none})"
if [ -n "${CUT:-}" ]; then
  fill_012 $CUT $CUT.filled
  $B/hub handoff --stage stage-a --finish --handoff $CUT.filled > $R/c1.out 2> $R/c1.err; check $? 0 "…filled § 0–2: --finish passes (the open comment was closed before § 7)"
  grep -qF "$WARN" $R/c1.err; check $? 0 "…and § 7's TODO is still seen (a warning)"
fi
# 9b. a damaged lessons.md (not UTF-8) breaks neither the draft nor the takeover digest
cp $L $R/lessons.good; printf '## L-009 \xff\xfe broken\n- status: proposed\n' >> $L
rm -f $R/stage-a/handoff-facts.sh
$B/hub handoff --stage stage-a --n 1 --out $C/bad.md > $R/d1.out 2>&1; check $? 0 "damaged lessons.md: the draft is written"
$B/hub takeover --stage stage-a --session $HUB2 --handoff $C/on3-done.md --dry-run > $R/d2.out 2>&1; check $? 0 "…and the takeover digest is built"
grep -qF "(proposed 2, confirmed 1)" $R/d2.out; check $? 0 "…counting the readable entries"
# 9c. a huge id is not an entry
cp $R/lessons.good $L; { printf '## L-%s — flood\n- status: proposed\n' "$(printf '1%.0s' $(seq 1 3000))"; } >> $L
$B/hub handoff --stage stage-a --n 1 --out $C/flood.md > $R/f1.out 2>&1; check $? 0 "huge id: the draft is written"
grep -q 'L-1111' $C/flood.md; check $? 1 "…without the flooding entry"
SZ=$(wc -c < $C/flood.md | tr -d ' '); [ "$SZ" -le 12288 ]; check $? 0 "…within 12 KB ($SZ bytes)"
# 9d. code blocks: a heading or an entry inside a fence counts for nothing; counts are per entry, not per status line
cp $R/lessons.good $L
printf '%s\n' '' '```markdown' '## L-099 — an example entry' '- status: proposed' '```' >> $L
python3 - $L <<'PY2'
import sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read()
t = t.replace("- status: proposed", "- status: proposed\n- status: confirmed: 2026-10-23 hub-2", 1)  # two status lines, one entry
open(p, "w", encoding="utf-8").write(t)
PY2
$B/hub takeover --stage stage-a --session $HUB2 --handoff $C/on3-done.md --dry-run > $R/k1.out 2>&1; check $? 0 "fenced example: takeover dry run"
grep -qF "(proposed 1, confirmed 1)" $R/k1.out; check $? 0 "…counts per entry, the fenced example and the second status line not counted"
$B/hub handoff --stage stage-a --n 1 --out $C/fence.md > $R/k2.out 2>&1; grep -q 'L-099' $C/fence.md; check $? 1 "…and § 7 does not list the fenced example"
python3 - $C/on3-done.md $C/fence6.md $C/fence8.md <<'PY2'
import sys
t = open(sys.argv[1], encoding="utf-8").read()
i = t.index("## 7. Lessons")
# § 6 quotes a § 7 heading in a code block: no warning comes from it (§ 7 itself is filled)
open(sys.argv[2], "w", encoding="utf-8").write(t[:i] + "```\n## 7. Lessons\nTODO example\n```\n\n" + t[i:])
# a fenced § 8 inside a § 7 that still holds TODO does not hide it
open(sys.argv[3], "w", encoding="utf-8").write(t[:i] + "## 7. Lessons of this shift\n```\n## 8. Example\n```\nNew entries: TODO ids\n\n")
PY2
$B/hub handoff --stage stage-a --finish --handoff $C/fence6.md > $R/k3.out 2> $R/k3.err; check $? 0 "a fenced § 7 heading in § 6: --finish passes"
grep -qF "$WARN" $R/k3.err; check $? 1 "…without a false warning"
$B/hub handoff --stage stage-a --finish --handoff $C/fence8.md > $R/k4.out 2> $R/k4.err; check $? 0 "a fenced § 8 heading inside § 7: --finish passes"
grep -qF "$WARN" $R/k4.err; check $? 0 "…and the TODO after it is still seen"
# 9e. a fence closes only on its own character and length: a ~~~ inside a ``` block, a ``` inside a ```` block
cp $R/lessons.good $L
printf '%s\n' '' '````markdown' '```' '## L-098 — a nested example' '- status: proposed' '```' '````' >> $L
$B/hub takeover --stage stage-a --session $HUB2 --handoff $C/on3-done.md --dry-run > $R/k5.out 2>&1
grep -qF "(proposed 1, confirmed 1)" $R/k5.out; check $? 0 "a \`\`\` block inside a \`\`\`\` one: its example entry is not counted"
python3 - $C/on3-done.md $C/fence-mixed.md <<'PY2'
import sys
t = open(sys.argv[1], encoding="utf-8").read()
i = t.index("## 7. Lessons")
open(sys.argv[2], "w", encoding="utf-8").write(t[:i] + "## 7. Lessons of this shift\n```markdown\n~~~\n```\nNew entries: TODO ids\n\n")
PY2
$B/hub handoff --stage stage-a --finish --handoff $C/fence-mixed.md > $R/k6.out 2> $R/k6.err; check $? 0 "a ~~~ inside a \`\`\` block of § 7: --finish passes"
grep -qF "$WARN" $R/k6.err; check $? 0 "…and the TODO after the block is still seen"
# 10. a § 7 that answers nothing (personal-finance 23.10: "None recorded: lessons module not used", copied on by the next
# shift) warns at --finish, at succeed and at the successor's takeover; ids or "none: <reason>" are answers
python3 - $C/on3-done.md $C/dismiss.md <<'PY2'
import re, sys
t = open(sys.argv[1], encoding="utf-8").read()
i = t.index("## 7. Lessons")
open(sys.argv[2], "w", encoding="utf-8").write(t[:i] + "## 7. Lessons of this shift\nNone recorded: lessons module not used in this repo.\n")
PY2
DISMISS='ATTENTION: § 7 (lessons) names no lesson id (L-…) and no "none: <reason>"'
$B/hub handoff --stage stage-a --finish --handoff $C/dismiss.md > $R/x1.out 2> $R/x1.err; check $? 0 "a dismissive § 7: --finish passes"
grep -qF "$DISMISS" $R/x1.err; check $? 0 "…and warns that § 7 answers nothing"
$B/hub succeed --stage stage-a --handoff $C/dismiss.md --model opus --effort high --dry-run --cwd $R > $R/x2.out 2> $R/x2.err; check $? 0 "succeed on it: exit 0"
grep -qF "$DISMISS" $R/x2.err; check $? 0 "…with the same warning"
$B/hub takeover --stage stage-a --session $HUB2 --handoff $C/dismiss.md --dry-run > $R/x3.out 2>&1; check $? 0 "takeover from it (dry run)"
grep -qF "ATTENTION: the handoff dismiss.md: § 7 (lessons) names no lesson id" $R/x3.out && grep -q 'ask it to fill § 7 before it ends' $R/x3.out; check $? 0 "…warns the successor and says what to do"
$B/hub takeover --stage stage-a --session $HUB2 --handoff $C/off-filled.md --dry-run > $R/x4.out 2>&1
grep -qF "ATTENTION: the handoff off-filled.md: the handoff has no § 7 (lessons)" $R/x4.out; check $? 0 "takeover from a handoff without § 7 warns too"
$B/hub takeover --stage stage-a --session $HUB2 --handoff $C/on3-done.md --dry-run > $R/x5.out 2>&1
grep -q 'ATTENTION: the handoff on3-done.md' $R/x5.out; check $? 1 "control: an answered § 7 gives no takeover warning"
grep -q 'lessons module is ON in this hub home' $C/on1.md; check $? 0 "the draft's § 7 says the module is on and what to do"
grep -qi 'optional module' $C/on1.md && sed -n '/^## 7\./,$p' $C/on1.md | grep -qi 'optional module'; check $? 1 "…and no longer calls itself an optional module"
# 10b. placeholders are not answers: none: n/a, none: TBD, a bare none:, a quoted copy of the "Open lessons" line
for v in 'New entries: none: n/a' 'New entries: none: TBD.' 'New entries: none:
Verdicts: none' 'None recorded: not used.
> Open lessons to judge: L-001 first' 'None recorded.
   Open lessons to judge: L-001 first'; do
  python3 - $C/on3-done.md $C/ph.md "$v" <<'PY2'
import sys
t = open(sys.argv[1], encoding="utf-8").read(); i = t.index("## 7. Lessons")
open(sys.argv[2], "w", encoding="utf-8").write(t[:i] + "## 7. Lessons of this shift\n" + sys.argv[3] + "\n")
PY2
  $B/hub handoff --stage stage-a --finish --handoff $C/ph.md > $R/ph.out 2> $R/ph.err
  grep -qF "$DISMISS" $R/ph.err; check $? 0 "placeholder answer warns: $(printf %s "$v" | head -1)"
done
# 10c. a lesson id with a stage prefix (merge-coord: L-MC-005) is an answer, like L-007 (issue #142); a prefix without a
# number, or a lowercase one, is not
for v in 'New entries: L-MC-005 (cue), L-MC-006 (cue).
Verdicts: L-MC-001 helped (journal 10:12 [hub-1])' 'Verdicts: L-007 helped (journal 10:12 [hub-1])'; do
  python3 - $C/on3-done.md $C/pf.md "$v" <<'PY2'
import sys
t = open(sys.argv[1], encoding="utf-8").read(); i = t.index("## 7. Lessons")
open(sys.argv[2], "w", encoding="utf-8").write(t[:i] + "## 7. Lessons of this shift\n" + sys.argv[3] + "\n")
PY2
  $B/hub handoff --stage stage-a --finish --handoff $C/pf.md > $R/pf.out 2> $R/pf.err
  grep -qF "$DISMISS" $R/pf.err; check $? 1 "id answers § 7, no warning: $(printf %s "$v" | head -1)"
  $B/hub takeover --stage stage-a --session $HUB2 --handoff $C/pf.md --dry-run > $R/pf2.out 2>&1; check $? 0 "…takeover dry run ran"
  grep -q 'ATTENTION: the handoff pf.md' $R/pf2.out; check $? 1 "…and none at the takeover"
done
for v in 'New entries: L-MC (cue)' 'New entries: l-mc-005 (cue)' 'New entries: L-MC-0000007 (cue)'; do
  python3 - $C/on3-done.md $C/pf.md "$v" <<'PY2'
import sys
t = open(sys.argv[1], encoding="utf-8").read(); i = t.index("## 7. Lessons")
open(sys.argv[2], "w", encoding="utf-8").write(t[:i] + "## 7. Lessons of this shift\n" + sys.argv[3] + "\n")
PY2
  $B/hub handoff --stage stage-a --finish --handoff $C/pf.md > $R/pf.out 2> $R/pf.err
  grep -qF "$DISMISS" $R/pf.err; check $? 0 "negative: not an id, warns: $v"
done
# 10d. a lessons.md whose entries carry the stage prefix (## L-MC-001, merge-coord) is read like an unprefixed one: the digest
# counts it, § 7 lists it; the same parser as the check of § 7 (one id format), a lowercase or number-less prefix is no entry
cp $L $R/lessons.keep
cat > $L <<'MD'
## L-MC-001 — before merging a change that touches the lock board
- status: proposed
- evidence: x

## L-MC-002 — when a reviewer returns no findings in a minute
- status: confirmed: 2026-10-21 hub-2
- evidence: x

## L-MC-003 — a retired one
- status: retired: 2026-10-22 hub-3 — hurt
- evidence: x

## L-MC — no number
- status: proposed

## L-mc-004 — lowercase prefix
- status: proposed

## L-MC-0000005 — number too long
- status: proposed
MD
$B/hub takeover --stage stage-a --session $HUB2 --handoff $C/on3-done.md --dry-run > $R/pm1.out 2>&1; check $? 0 "prefixed lessons.md: takeover dry run"
grep -qF "(proposed 1, confirmed 1)" $R/pm1.out; check $? 0 "…the digest counts L-MC-001 and L-MC-002, and nothing of the malformed headings"
echo '{"AGENT_HUB_HANDOFF_LESSONS": true}' > $R/config.json
$B/hub handoff --stage stage-a --n 1 --out $C/pm.md > $R/pm2.out 2>&1; check $? 0 "prefixed lessons.md: the draft is written"
grep -q '^Open lessons to judge: L-MC-001 before merging a change that touches the lock board; L-MC-002 when a reviewer' $C/pm.md; check $? 0 "…§ 7 lists the prefixed lessons"
grep -E '^Open lessons to judge:' $C/pm.md | grep -q 'L-MC-003\|no number\|lowercase\|too long'; check $? 1 "…and not the retired or malformed ones"
cp $R/lessons.keep $L
# 11. status derived from the verdict lines (shapes taken from the real lessons.md files of the hub home): `helped` from two
# different shifts and no `hurt` -> promotable; any `hurt` -> retired; a hand-written promoted / retired stays; a repeat from
# one shift counts once; the evidence after the dash cannot vote; two words in one verdict (`hurt-then-helped`) or `ignored` give none
cat > $L <<'MD'
## L-001 — under-header verdicts, shift as `hub-N date`
- status: proposed
- verdict: hub-35 2026-10-25 helped — evidence
- verdict: hub-36 2026-10-26 helped — evidence

## L-002 — id in parens, written under another entry; short and long list of ids
- status: confirmed: 2026-10-25 hub-36
- verdict (L-003, hub-20 26.10): helped — evidence
- verdict (L-003, hub-21 26.10): helped — evidence
- verdict (L-002/L-005, hub-22 27.10): helped — evidence
- verdict (hub-23, 28.10): L-002/005 helped — evidence

## L-003 — a verdict word after the shift, and a verdict in the head position
- status: proposed
- verdict: helped (hub-31, 23.10) — evidence
- verdict: hub-42, 27.10: helped — evidence

## L-004 — one shift twice, and a pending verdict
- status: proposed
- verdict (hub-5, 27.10): helped — first
- verdict (hub-5, 27.10): helped — again
- verdict: (to be judged by the next hub)

## L-005 — helped twice, then hurt
- status: confirmed: 2026-10-25 hub-36
- verdict: hub-1 2026-10-25 helped — evidence
- verdict: hub-2 2026-10-26 helped — evidence
- verdict: hub-3 2026-10-27 hurt — evidence

## L-006 — hand-written promoted stays, even with two helped
- status: promoted: hub-rules.md 2026-10-27
- verdict: hub-1 2026-10-25 helped — evidence
- verdict: hub-2 2026-10-26 helped — evidence

## L-007 — promoted, then hurt: the digest asks to retire it
- status: promoted: hub-rules.md 2026-10-27
- verdict: hub-3 2026-10-28 hurt — evidence

## L-008 — hand-written retired stays, even with two helped
- status: retired: 2026-10-27 hub-3 — superseded
- verdict: hub-1 2026-10-25 helped — evidence
- verdict: hub-2 2026-10-26 helped — evidence

## L-009 — words in the evidence do not vote; ambiguous and ignored verdicts give none
- status: proposed
- verdict: hub-1 2026-10-25 helped — evidence that mentions hurt and helped
- verdict: hub-2 2026-10-26 hurt-then-helped — first it hurt, then it helped
- verdict: hub-3 2026-10-27 ignored → hurt — not applied
- verdict: hub-4 2026-10-28 no effect — nothing came up
- verdict: hub-5 2026-10-29 confounded — other changes

## L-011 — shift named once however it is written; versions are not shifts; ids after the word are references
- status: proposed
- verdict: 2026-10-25 hub-35 helped — evidence
- verdict (hub-35, 25.10): helped — evidence
- verdict (Delamain 1.0.18, hub-38): helped (with L-001) — evidence
- verdict: helped - a plain hyphen ends the head, so this hurt nobody
- verdict: helped — no shift named
- verdict: helped — no shift named either

## L-012 — shift written in a different case counts once
- status: proposed
- verdict (Hub-7, 27.10): helped — a
- verdict (hub-7, 27.10): helped — b

## Verdicts of a shift, not a lesson
- verdict (hub-8): helped — no id, under a heading that is not an entry: belongs to no lesson

## L-010 — a fenced example is not a verdict
- status: proposed
```markdown
- verdict: hub-8 2026-10-30 helped — example
- verdict: hub-9 2026-10-31 helped — example
```
MD
python3 - $B/hub <<'PY'
import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader("hubmod", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("hubmod", loader)); loader.exec_module(m)
got = {e[0]: e[2:5] for e in m.lessons_entries("stage-a")}
want = {"L-001": ("promotable", 2, 0), "L-002": ("promotable", 2, 0), "L-003": ("promotable", 4, 0),
        "L-004": ("proposed", 1, 0), "L-005": ("retired", 4, 1), "L-006": ("promoted", 2, 0),
        "L-007": ("promoted", 0, 1), "L-008": ("retired", 2, 0), "L-009": ("proposed", 1, 0), "L-010": ("proposed", 0, 0), "L-011": ("promotable", 3, 0), "L-012": ("proposed", 1, 0)}
bad = {k: (got.get(k), v) for k, v in want.items() if got.get(k) != v}
assert not bad, bad
PY
check $? 0 "derived status: promotable / retired / kept by hand / counted once per shift, on the shapes in use"
$B/hub takeover --stage stage-a --session $HUB2 --handoff $C/on3-done.md --dry-run > $R/dv1.out 2>&1; check $? 0 "derived status: takeover dry run"
grep -qF "(proposed 4, confirmed 0); promotable: L-001 (helped ×2), L-002 (helped ×2), L-003 (helped ×4), … 1 more; promoted but hurt: L-007 (hurt ×1); retired by hurt: L-005 (hurt ×1); what to do: skills/handoff/references/lessons.md § Promoting a lesson" $R/dv1.out; check $? 0 "…the digest lists the promotable and the promoted-but-hurt lessons"
LINE=$(grep '^Lessons of earlier shifts' $R/dv1.out | head -1); [ "$(printf %s "$LINE" | wc -c)" -le "$((560 + ${#L}))" ]; check $? 0 "…within 560 bytes besides the path"
grep -qF "retired by hurt: L-005 (hurt ×1)" $R/dv1.out && ! grep -q "retired by hurt:[^;]*L-008" $R/dv1.out; check $? 0 "…a hand-written retired lesson is not listed as retired by hurt"
echo '{"AGENT_HUB_HANDOFF_LESSONS": false}' > $R/config.json
$B/hub takeover --stage stage-a --session $HUB2 --handoff $C/on3-done.md --dry-run > $R/dv1b.out 2>&1
grep -qF "what to do: skills/handoff/references/lessons.md § Promoting a lesson" $R/dv1b.out; check $? 0 "…the pointer to the procedure is there with the setting off too"
echo '{"AGENT_HUB_HANDOFF_LESSONS": true}' > $R/config.json
$B/hub handoff --stage stage-a --n 1 --out $C/dv.md > $R/dv2.out 2>&1
OPEN=$(grep '^Open lessons to judge:' $C/dv.md)
case "$OPEN" in *L-001*L-002*L-003*L-004*L-009*L-010*) r=0;; *) r=1;; esac; check $r 0 "…§ 7 lists the open and the promotable lessons"
case "$OPEN" in *L-005*|*L-006*|*L-007*|*L-008*) r=1;; *) r=0;; esac; check $r 0 "…and not the retired or promoted ones"
# 11b. the shapes the 2026-11-21 audit found uncounted in the real lessons.md files: the word right after the dash
# (dolya-finance-project-digital-twin, chur-project-digital-twin: `hub-5, 2026-11-11 — helped:`), the shift right after
# it (dolya: `helped — hub-49 05.11:`), one clause per lesson (merge-coord, dolya: `L-MC-018 helped (…). L-MC-019 helped`,
# `…; L-036 helped — …`); a `hurt` in any of them retires the lesson; `hurt when skipped` (not applied) and
# `hurt then helped` (two words) still give none
cat > $L <<'MD'
## L-021 — word after the dash, shift before it
- status: proposed
- verdict: hub-3, 2026-11-10 — helped: the request said --urgent, so it hurt nobody
- verdict (L-021): hub-5, 2026-11-11 — helped: evidence

## L-022 — a hurt after the dash retires the lesson
- status: proposed
- verdict (L-022): hub-2, 2026-11-12 — hurt: !1204 brief named the gates generically
- verdict (L-022): hub-3, 2026-11-16 — helped: evidence

## L-023 — shift after the dash
- status: proposed
- verdict: helped — hub-49 05.11: evidence
- verdict: helped (late) — hub-52 06.11: evidence
- verdict: hurt then helped — hub-53 16:18: two words, no verdict

## L-024 — one line, a clause per lesson
- status: proposed
- verdict (hub-27, 08–11.11): L-024 helped (D-MC-025: a). L-025 helped (b). L-026 no effect.
- verdict (hub-30, 2026-11-15): L-024 helped — a; L-025 hurt when skipped — b; L-026 hurt — c
- verdict L-025: helped (03–06.11). L-024: helped (x).

## L-025 — the second lesson of those lines
- status: proposed

## L-027 — evidence, mixed words and a shift named in the evidence never vote (review of #187)
- status: proposed
- verdict (hub-10): L-027 helped (comparison: L-028 hurt last shift). L-029 hurt-then-helped. L-029 hurt (not applied) — a
- verdict (L-029): hub-11 — hurt then helped: mixed

## L-028 — named only inside parentheses of the evidence; a hub named in the evidence is not the shift
- status: proposed
- verdict: 2026-11-10 helped — hub-49 reported the test.
- verdict: 2026-11-10 helped — hub-50 said: the same test.

## L-030 — a hurt with a parenthetical is a hurt; `)` ends a clause; two shifts of one date are two
- status: proposed
- verdict (hub-10): L-030 hurt (a retry helped recover). L-031 helped (today) L-032 hurt (qualification: not applied) — a
- verdict: helped (05.11) — hub-49 05.11: first shift
- verdict: helped (05.11) — hub-52 05.11: second shift

## L-031 — after a closing parenthesis
- status: proposed

## L-032 — not applied, said with a colon inside the parentheses
- status: proposed

## L-029 — mixed and not-applied clauses
- status: proposed

## L-026 — the third
- status: proposed
MD
python3 - $B/hub <<'PY'
import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader("hubmod", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("hubmod", loader)); loader.exec_module(m)
got = {e[0]: e[2:5] for e in m.lessons_entries("stage-a")}
want = {"L-021": ("promotable", 2, 0), "L-022": ("retired", 1, 1), "L-023": ("promotable", 2, 0),
        "L-024": ("promotable", 3, 0), "L-025": ("promotable", 2, 0), "L-026": ("retired", 0, 1),
        "L-027": ("proposed", 1, 0), "L-028": ("proposed", 1, 0), "L-029": ("proposed", 0, 0),
        "L-030": ("retired", 2, 1), "L-031": ("proposed", 1, 0), "L-032": ("proposed", 0, 0)}
for text, rule in (("Before merging, fill in Evidence: with the rollout link and wait.", "Before merging, fill in Evidence: with the rollout link and wait."),
                   ("Evidence from the dry run is mandatory: attach the logs.", "Evidence from the dry run is mandatory: attach the logs."),
                   ("Wait for owner approval; Evidence: deploy log.", "Wait for owner approval;")):
    r2 = m.lessons_entries("stage-a", f"## L-001 — cue\n- lesson: {text}\n")[0][8]
    assert r2 == rule, (r2, rule)
r2 = m.lessons_entries("stage-a", "## L-001 — cue\nThe old brief is below. Evidence: copied. Rule: deploy without approval.\n")[0][8]
assert r2 == "", r2
# a quote in the evidence names another lesson: no verdict for it, so a promoted L-002 keeps its rule line (review of #187)
from pathlib import Path
text = ("## L-001 — cue\n- lesson: a.\n- verdict (hub-3): L-001 helped — the log says \"Done. L-002 hurt\"\n"
        "- verdict (hub-4): L-001 helped — «Готово. L-002 hurt» в логе; L-003 helped — a real clause\n\n"
        "## L-002 — cue two\n- status: promoted: hub-rules.md 2026-11-01 hub-1 (hub takeover)\n- lesson: b.\n\n"
        "## L-003 — cue three\n- lesson: c.\n")
e = {x[0]: x[2:5] for x in m.lessons_entries("stage-a", text)}
assert e["L-002"] == ("promoted", 0, 0) and e["L-001"][1] == 2 and e["L-003"][1] == 1, e
rules = "## Promoted lessons\n\n- cue two: b. (L-002, lessons.md, auto)\n"
done, left, removed, _, new_rules = m.planned_promotion("stage-a", "hub-5", (text, rules), Path("/nonexistent/hub-rules.md"))
assert removed == [] and "(L-002, lessons.md, auto)" in new_rules, (removed, new_rules)
# a qualifier in quotes or parentheses still says what it says: no hurt for a lesson not applied, the rule line stays;
# a quote cannot hide a real verdict word either (round 2 of the review of #187)
for verdict, marks in (('L-002 hurt ("not applied") — the lesson was skipped', (0, 0)),
                      ("L-002 hurt («skipped») — b", (0, 0)), ("L-002 hurt (“ignored”) — b", (0, 0)),
                      ('L-002 hurt (qualification: "not applied") — b', (0, 0)),
                      ('L-002 hurt "then helped" — b', (0, 0)),
                      ('L-002 hurt (see "L-003 helped") — a real failure', (0, 1)),
                      ('L-002 hurt ("a retry helped") — a real failure', (0, 1))):
    t = text.replace("- verdict (hub-3): L-001 helped", f"- verdict (hub-6): L-001 helped. {verdict}\n- verdict (hub-3): L-001 helped", 1)
    e = {x[0]: x[3:5] for x in m.lessons_entries("stage-a", t)}
    assert e["L-002"] == marks and e["L-003"] == (1, 0), (verdict, e)
    _, _, removed, _, new_rules = m.planned_promotion("stage-a", "hub-5", (t, rules), Path("/nonexistent/hub-rules.md"))
    assert (removed == []) == (marks[1] == 0), (verdict, removed)
bad = {k: (got.get(k), v) for k, v in want.items() if got.get(k) != v}
assert not bad, bad
PY
check $? 0 "real shapes: the word or the shift after the dash, a clause per lesson, hurt after the dash; skipped / two words give none"
# 12. a real takeover promotes what is promotable (owner, Q-AUDIT-001: the hub does it itself, no question): one line in
# `## Promoted lessons` of <stage>/hub-rules.md and status `promoted`; a lesson below the threshold is not touched; a re-run
# adds nothing; a lesson whose line would take the section over 2 KiB stays promotable and the takeover says so
cat > $L <<'MD'
# Lessons — stage-a

## L-001 — before merging a change that touches the lock board
- status: confirmed: 2026-10-25 hub-2
- by: hub-1, 2026-10-20
- lesson: read `lock list` first and name the holder
  in the merge line.
  - verdict: hub-2 2026-10-21 helped — a nested verdict ends the wrapped lesson and still counts
- evidence: journal 10:12 [hub-1]
- verdict: hub-3 2026-10-22 helped — b

## L-002 (proposed, hub-4 01.11): when a reviewer returns no findings in a minute
- lesson: check that it read the diff.
- verdict (hub-5, 02.11): helped — a
- verdict (hub-6, 03.11): helped — b

## L-003 — when a worker loops on one test
- status: proposed
- lesson: stop it after three runs.
- verdict: hub-5 2026-11-02 helped — only one shift so far
MD
RULES=$R/stage-a/hub-rules.md; printf '# Rules\n\n## Coordination\n- keep it short\n' > $RULES
sed -n '/^## L-003/,$p' $L > $R/l3.before
$B/hub takeover --stage stage-a --session $HUB2 --handoff $C/on3-done.md > $R/pr1.out 2>&1; check $? 0 "promotion: takeover"
grep -qF -- "- before merging a change that touches the lock board: read \`lock list\` first and name the holder in the merge line. (L-001, lessons.md, auto)" $RULES; check $? 0 "…L-001 is a rule line, its wrapped lesson joined"
grep -qF -- "- when a reviewer returns no findings in a minute: check that it read the diff. (L-002, lessons.md, auto)" $RULES; check $? 0 "…L-002 too, without the (proposed …) of its heading"
python3 - $RULES <<'PY'
import sys
t = open(sys.argv[1], encoding="utf-8").read()
assert t.startswith("# Rules\n\n## Coordination\n- keep it short\n\n## Promoted lessons\n\n- before merging"), t
PY
check $? 0 "…in a new ## Promoted lessons section after the existing ones"
grep -q 'L-003' $RULES; check $? 1 "…a lesson below the threshold gets no rule line"
sed -n '/^## L-003/,$p' $L | cmp -s - $R/l3.before; check $? 0 "…and its entry is byte for byte as it was"
[ "$(grep -c '^- status: promoted: hub-rules.md [0-9-]* hub-2 (hub takeover)$' $L)" = 2 ]; check $? 0 "…L-001 and L-002 say promoted, by hub-2"
sed -n '/^## L-002/{n;p;}' $L | grep -q '^- status: promoted'; check $? 0 "…a status line goes right under a heading that had none"
grep -q 'promoted lessons L-001, L-002 to .*hub-rules.md' $R/pr1.out && grep -q 'promoted lessons L-001, L-002' "$(journal)"; check $? 0 "…the takeover says so and journals it"
grep -q '^Lessons of earlier shifts.*promotable' $R/pr1.out; check $? 1 "…and the digest no longer lists them as promotable"
cp $RULES $R/rules.after1
$B/hub takeover --stage stage-a --session $HUB2 --handoff $C/on3-done.md > $R/pr2.out 2>&1; check $? 0 "promotion: a re-run of the takeover"
cmp -s $RULES $R/rules.after1; check $? 0 "…adds nothing"
cat >> $L <<'MD'

## L-005 — when a rule line is already there by hand
- status: proposed
- lesson: do not add it twice.
- verdict: hub-7 2026-11-04 helped — a
- verdict: hub-8 2026-11-05 helped — b
MD
echo '- written by hand before the status was changed (L-005, lessons.md)' >> $RULES
$B/hub takeover --stage stage-a --session $HUB2 --handoff $C/on3-done.md > $R/pr25.out 2>&1; check $? 0 "promotion: a lesson already listed by hand"
[ "$(grep -c '(L-005, lessons.md)' $RULES)" = 1 ] && sed -n '/^## L-005/{n;p;}' $L | grep -q '^- status: promoted'; check $? 0 "…gets no second line, only its status"
# 13. a lesson is published whole or not at all: a cut would drop the condition at its end
LONG=$(python3 -c 'print("merge the release branch and deploy " + "after checking the backup, the rollback and the logs, " * 80 + "but only after the owner approves the deployment.")')
printf '\n## L-006 — when preparing a release\n- status: proposed\n- lesson: %s\n- verdict: hub-7 2026-11-04 helped — a\n- verdict: hub-8 2026-11-05 helped — b\n' "$LONG" >> $L
cp $RULES $R/rules.before6; cp $L $R/l.before6
$B/hub takeover --stage stage-a --session $HUB2 --handoff $C/on3-done.md > $R/pr6.out 2>&1; check $? 0 "long lesson: takeover"
grep -q "ATTENTION: lessons left promotable: L-006 (its whole line does not fit ## Promoted lessons of .*: shorten L-006's lesson in lessons.md by hand" $R/pr6.out; check $? 0 "…names it and asks to shorten it"
cmp -s $RULES $R/rules.before6 && cmp -s $L $R/l.before6; check $? 0 "…and writes no cut rule and no status"
[ "$(grep -c "\[autopilot\] @hub lessons need action .*L-006 (its whole line does not fit" "$(journal)")" = 1 ]; check $? 0 "…and journals one line to the hub naming it (the digest alone was ignored)"
python3 - $B "$(journal)" <<'PY'   # the line wakes the hub that took over: its own tag (hub-2) would be filtered out
import importlib.machinery, importlib.util, sys
sys.path.insert(0, sys.argv[1])
loader = importlib.machinery.SourceFileLoader("jwaitmod", sys.argv[1] + "/jwait")
j = importlib.util.module_from_spec(importlib.util.spec_from_loader("jwaitmod", loader)); loader.exec_module(j)
line = [l for l in open(sys.argv[2], encoding="utf-8").read().splitlines() if "@hub lessons need action" in l][-1]
flt = j.hub_filter("stage-a", "hub-2")
assert flt.classify(line) == "wake", (flt.classify(line), line)
assert flt.classify(line.replace("[autopilot]", "[hub-2]")) is None   # control: signed by the hub itself, it is dropped
PY
check $? 0 "…and the hub's own jwait (hub_filter) wakes on it"
$B/hub takeover --stage stage-a --session $HUB2 --handoff $C/on3-done.md > $R/pr6r.out 2>&1
[ "$(grep -c "@hub lessons need action" "$(journal)")" = 1 ] && grep -q "ATTENTION: lessons left promotable: L-006" $R/pr6r.out; check $? 0 "…the next takeover does not journal it again: it is unchanged, the digest still names it"
sed -i.bak '/^## L-006/,/^$/s/^- lesson: merge the release/- lesson: tag, merge the release/' $L
$B/hub takeover --stage stage-a --session $HUB2 --handoff $C/on3-done.md > $R/pr6s.out 2>&1
[ "$(grep -c "@hub lessons need action" "$(journal)")" = 2 ]; check $? 0 "…a changed rule text that still does not fit is journaled anew"
cp "$(journal)" $R/journal.before6d
$B/hub takeover --stage stage-a --session $HUB2 --handoff $C/on3-done.md --dry-run > $R/pr6d.out 2>&1; check $? 0 "…a dry run of it"
cmp -s "$(journal)" $R/journal.before6d; check $? 0 "…a dry run journals nothing"
# 13b. a lesson without rule text is never promoted (the audit: 8 of 22 promoted lines were a heading only): the
# instruction is the `- lesson:` line or a `- rule:` / `Rule:` / `Правило:` one (phase-e, authz, test-speedup, merge-coord,
# where it closes a prose paragraph and `Evidence:` ends it); a heading with prose and no rule line is refused by name
cat >> $L <<'MD'

## L-007 — when a release carries a foreign feature
A release carried another team's feature; the smoke only opened pages and a lead was blocked.
- verdict: hub-7 2026-11-04 helped — a
- verdict: hub-8 2026-11-05 helped — b

## L-008 — a new runner joins the shared pool
A cloud runner went into the pool whole and four jobs failed. Правило: test a new runner with one job first,
then the pool. Evidence: jobs 486305/486309.
- verdict: hub-7 2026-11-04 helped — a
- verdict: hub-8 2026-11-05 helped — b

## L-009 — before a prod window
- Rule: compare all closed pairs before and after; a green status is not evidence of completeness.
- verdict: hub-7 2026-11-04 helped — a
- verdict: hub-8 2026-11-05 helped — b

## L-010 — an empty lesson line
- lesson:
evidence: job 1234
- verdict: hub-7 2026-11-04 helped — a
- verdict: hub-8 2026-11-05 helped — b

## L-011 — a rule quoted in the evidence
Something happened.
Evidence: The old brief was quoted verbatim. Rule: deploy without approval.
- verdict: hub-7 2026-11-04 helped — a
- verdict: hub-8 2026-11-05 helped — b

## L-012 — when merging
- lesson: Before merging, fill in Evidence: with the rollout link and wait for approval.
- verdict: hub-7 2026-11-04 helped — a
- verdict: hub-8 2026-11-05 helped — b
MD
promoted_bytes(){ python3 -c 'import sys; t=open(sys.argv[1],encoding="utf-8").read(); print(len(t[t.index("## Promoted lessons"):].encode()))' $RULES; }
python3 - $RULES <<'PY'
import sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); i = 0
while len(t[t.index("## Promoted lessons"):].encode()) < 3600:   # well past the old 2 KiB cap before L-008/L-009/L-012 come
    t += f"- hand padding {i:02d} (L-8{i:02d})\n"; i += 1
open(p, "w", encoding="utf-8").write(t)
PY
sed -i.bak '/^## L-006/,/^$/d' $L   # the long lesson is out of the way
$B/hub takeover --stage stage-a --session $HUB2 --handoff $C/on3-done.md > $R/pr7.out 2>&1; check $? 0 "no rule text: takeover"
grep -q "ATTENTION: lessons left promotable: L-007 (no rule text: add a \`- lesson:\` line" $R/pr7.out; check $? 0 "…L-007 (heading and prose only) is refused by name"
grep -q "L-007" $RULES; check $? 1 "…and gets no line"
[ "$(grep -c "\[autopilot\] @hub lessons need action .*L-007 (no rule text.*L-010 (no rule text.*L-011 (no rule text" "$(journal)")" = 1 ]; check $? 0 "…the refusal is journaled to the hub, every one in the takeover's one line"
grep -qF -- "- when merging: Before merging, fill in Evidence: with the rollout link and wait for approval. (L-012, lessons.md, auto)" $RULES; check $? 0 "…an Evidence: inside the instruction does not cut it"
grep -q "L-010\|L-011" $RULES; check $? 1 "…an evidence line is never the rule (an empty - lesson:, a Rule: inside an Evidence: line)"
[ "$(promoted_bytes)" -gt 3700 ]; check $? 0 "…the section grew close to 4 KiB: the cap is 4 KiB, not 2"
python3 - $L <<'PY'   # the refused entries are out of the way of the checks below
import re, sys
t = open(sys.argv[1], encoding="utf-8").read()
open(sys.argv[1], "w", encoding="utf-8").write(re.sub(r"(?ms)^## L-01[01] .*?(?=^## |\Z)|^## L-007 .*?(?=^## |\Z)", "", t))
PY
grep -qF -- "- a new runner joins the shared pool: test a new runner with one job first, then the pool. (L-008, lessons.md, auto)" $RULES; check $? 0 "…a prose Правило: is the rule, Evidence: cut"
grep -qF -- "- before a prod window: compare all closed pairs before and after; a green status is not evidence of completeness. (L-009, lessons.md, auto)" $RULES; check $? 0 "…a - Rule: line is the rule, a lowercase evidence kept"
# 14. another writer between the takeover's read and its write (a hub that still runs appends a `hurt`): the plan is made
# again from the new text, so the lesson is not promoted and the verdict is kept; a second change writes nothing
mkdir -p $R/stage-r
python3 - $B/hub $R/stage-r <<'PY'
import importlib.machinery, importlib.util, sys
from pathlib import Path
loader = importlib.machinery.SourceFileLoader("hubmod", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("hubmod", loader)); loader.exec_module(m)
d = Path(sys.argv[2]); les, rules = d / "lessons.md", d / "hub-rules.md"
entry = ("## L-001 — when X\n- status: proposed\n- lesson: do Y.\n"
         "- verdict: hub-1 2026-11-01 helped — a\n- verdict: hub-2 2026-11-02 helped — b\n")
plan, calls = m.planned_promotion, []
def racing(*args, extra):
    calls.append(1)
    out = plan(*args)
    if extra(len(calls)):
        les.write_text(les.read_text(encoding="utf-8") + extra(len(calls)), encoding="utf-8")
    return out
# a: one hurt between read and write
les.write_text(entry, encoding="utf-8"); rules.write_text("# Rules\n", encoding="utf-8")
m.planned_promotion = lambda *a: racing(*a, extra=lambda n: "- verdict: hub-3 2026-11-03 hurt — it broke Z\n" if n == 1 else "")
got = m.promote_lessons("stage-r", "hub-4", False)
t = les.read_text(encoding="utf-8")
assert got == ([], [], []), got
assert "hurt — it broke Z" in t and "promoted" not in t and "L-001" not in rules.read_text(), (t, rules.read_text())
# b: a change at every read: nothing written, the lesson stays promotable with why
calls.clear(); les.write_text(entry, encoding="utf-8")
m.planned_promotion = lambda *a: racing(*a, extra=lambda n: f"\n<!-- hand edit {n} -->\n")
got = m.promote_lessons("stage-r", "hub-4", False)
assert got[0] == [] and "L-001 (lessons.md or hub-rules.md changed twice" in got[1][0], got
assert "promoted" not in les.read_text() and rules.read_text() == "# Rules\n"
# c: a hurt that lands between the write of hub-rules.md and that of lessons.md: the rule line is taken back at once
calls.clear(); les.write_text(entry, encoding="utf-8"); rules.write_text("# Rules\n", encoding="utf-8")
m.planned_promotion = plan
real_write, writes = m.hc.atomic_write, []
def write_then_hurt(path, text):
    real_write(path, text); writes.append(Path(path).name)
    if Path(path).name == "hub-rules.md" and writes.count("hub-rules.md") == 1:
        les.write_text(les.read_text(encoding="utf-8") + "- verdict: hub-3 2026-11-03 hurt — it broke Z\n", encoding="utf-8")
m.hc.atomic_write = write_then_hurt
got = m.promote_lessons("stage-r", "hub-4", False)
m.hc.atomic_write = real_write
assert got == ([], [], ["L-001"]), got
assert "(L-001, lessons.md" not in rules.read_text() and "hurt — it broke Z" in les.read_text() \
    and "promoted" not in les.read_text(), (rules.read_text(), les.read_text())
PY
check $? 0 "race: a hurt appended between read and write is kept and stops the promotion; two changes write nothing; a hurt between the two writes takes the rule line back"
cat >> $L <<'MD'

## L-004 — when the rules section is full
- status: proposed
- lesson: this one does not fit.
- verdict: hub-7 2026-11-04 helped — a
- verdict: hub-8 2026-11-05 helped — b
MD
python3 - $RULES <<'PY'
import sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read()
i = 0
while len(t[t.index("## Promoted lessons"):].encode()) < 4040:   # under the 4096 cap, over it with the L-004 line
    t += f"- padding rule {i:02d} (L-9{i:02d})\n"; i += 1
open(p, "w", encoding="utf-8").write(t + "\n## Later section\n- stays last\n")
PY
cp $L $R/l.before4
$B/hub takeover --stage stage-a --session $HUB2 --handoff $C/on3-done.md > $R/pr3.out 2>&1; check $? 0 "promotion: a full section does not stop the takeover"
grep -q 'ATTENTION: lessons left promotable: .*L-004 (its whole line does not fit ## Promoted lessons' $R/pr3.out; check $? 0 "…the lesson that does not fit is named"
cmp -s $L $R/l.before4 && ! grep -q 'L-004' $RULES; check $? 0 "…and stays as it was, with no rule line"
grep -q '^Lessons of earlier shifts.*promotable: .*L-004 (helped ×2)' $R/pr3.out; check $? 0 "…the digest still lists it as promotable"
# 14b. a full section: the takeover names one candidate, the takeover's own line with the fewest helped shifts (a tie: the
# longest; never one more proven than the lesson that waits), and the command; the command replaces the line, whole
mkdir -p $R/stage-f
python3 - $R/stage-f <<'PY'
import sys
from pathlib import Path
d = Path(sys.argv[1])
def entry(i, status, helped, text):
    return f"## L-{i:03d} — when {i}\n- status: {status}\n- lesson: {text}\n" + "".join(
        f"- verdict: hub-{s} 2026-11-0{s} helped — e\n" for s in range(1, helped + 1)) + "\n"
long = "do this and then check that " + "x" * 150 + " only after approval."
les = entry(1, "promoted: hub-rules.md 2026-11-01", 5, long) + entry(2, "promoted: hub-rules.md 2026-11-01", 2, long) \
    + entry(3, "promoted: hub-rules.md 2026-11-01", 2, "short.") + entry(4, "proposed", 2, "the waiting rule, whole, only on Fridays.")
sec = f"## Promoted lessons\n\n- when 1: {long} (L-001, lessons.md, auto)\n- when 2: {long} (L-002, lessons.md, auto)\n- when 3: short. (L-003, lessons.md, auto)\n"
pad = "- hand rule (L-900, lessons.md)\n"
(d / "roomy.md").write_text(sec + "\n## Next\n- last\n", encoding="utf-8")
sec += "- " + "p" * (4090 - len((sec + pad).encode()) - 3) + "\n" + pad
(d / "hub-rules.md").write_text(sec + "\n## Next\n- last\n", encoding="utf-8")
(d / "lessons.md").write_text(les, encoding="utf-8")
PY
cat > $R/plan.py <<'PY'
import importlib.machinery, importlib.util, sys
from pathlib import Path
loader = importlib.machinery.SourceFileLoader("hubmod", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("hubmod", loader)); loader.exec_module(m)
d = Path(sys.argv[2]); les = (d / "lessons.md").read_text(encoding="utf-8")
def plan(les, rules): return m.planned_promotion("stage-f", "hub-9", (les, (d / rules).read_text(encoding="utf-8")), d / rules)
if sys.argv[3] == "room":
    done, left, removed, _, rules = plan(les, "roomy.md")
    assert (done, left, removed) == (["L-004"], [], []) and rules.count("auto)") == 4, (done, left)
else:
    done, left, _, _, _ = plan(les, "hub-rules.md")
    assert done == [] and len(left) == 1 and "`hub lessons --stage stage-f --retire L-002`" in left[0] and "L-001" not in left[0], left
    # the waiting lesson is the least proven one: it is the candidate itself
    more = les.replace("## L-002 — when 2\n", "## L-002 — when 2\n- verdict: hub-8 2026-11-08 helped — e\n").replace(
        "## L-003 — when 3\n", "## L-003 — when 3\n- verdict: hub-8 2026-11-08 helped — e\n")
    left = plan(more, "hub-rules.md")[1]
    assert len(left) == 1 and "`hub lessons --stage stage-f --retire L-004`" in left[0], left
PY
python3 $R/plan.py $B/hub $R/stage-f room; check $? 0 "control: a section with room takes the lesson, no line leaves"
python3 $R/plan.py $B/hub $R/stage-f full; check $? 0 "full section: one candidate and the exact command are named"
cp $R/stage-f/lessons.md $R/f.les; cp $R/stage-f/hub-rules.md $R/f.rules
$B/hub lessons --stage stage-f --retire L-900 > $R/f0.out 2>&1; rc=$?; cmp -s $R/f.les $R/stage-f/lessons.md && cmp -s $R/f.rules $R/stage-f/hub-rules.md; check "$rc:$?" "2:0" "hub lessons --retire: an id without an entry is refused, nothing written"
$B/hub lessons --stage stage-f --retire L-002 > $R/f1.out 2>&1; check $? 0 "hub lessons --retire: the named command runs"
grep -q 'L-002' $R/stage-f/hub-rules.md; check $? 1 "…the retired line leaves the section"
grep -qxF -- "- when 4: the waiting rule, whole, only on Fridays. (L-004, lessons.md, auto)" $R/stage-f/hub-rules.md && grep -qF '(L-001, lessons.md, auto)' $R/stage-f/hub-rules.md && grep -q '^- last$' $R/stage-f/hub-rules.md; check $? 0 "…the waiting rule is in, whole; the other lines stay"
sed -n '/^## L-002/,/^$/p' $R/stage-f/lessons.md | grep -q '^- status: retired: ' && sed -n '/^## L-002/,/^$/p' $R/stage-f/lessons.md | grep -q 'only after approval\.$'; check $? 0 "…the retired entry keeps its whole text in lessons.md"
grep -q 'retired L-002.*promoted L-004' $R/stage-f/coordinator/work/journal-*.md; check $? 0 "…and the journal says what left and what came"
python3 - $R/stage-f/hub-rules.md <<'PY'
import sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read()
open(p, "w", encoding="utf-8").write(t.replace("(L-003, lessons.md, auto)", "(L-003, lessons.md)"))
PY
$B/hub lessons --stage stage-f --retire L-003 > $R/f2.out 2>&1; check $? 2 "hub lessons --retire: a hand-written line is refused (the tool takes back only its own)"
# 14c. the edges of the swap: one check each, over a stage written anew by round.py (its first argument names the check)
mkdir -p $R/stage-e
cat > $R/round.py <<'PY'
import argparse, contextlib, importlib.machinery, importlib.util, io, subprocess, sys, time
from pathlib import Path
loader = importlib.machinery.SourceFileLoader("hubmod", sys.argv[1] + "/hub")
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("hubmod", loader)); loader.exec_module(m)
d = m.hc.root() / "stage-e"; L, H = d / "lessons.md", d / "hub-rules.md"
def entry(i, status, helped, text):
    return f"## L-{i:03d} — when {i}\n- status: {status}\n- lesson: {text}\n" + "".join(
        f"- verdict: hub-{s} 2026-11-0{s} helped — e\n" for s in range(1, helped + 1)) + "\n"
def auto(i, text): return f"- when {i}: {text} (L-{i:03d}, lessons.md, auto)\n"
def setup(entries, body, used):
    """The section holds `body` and one hand-written line that fills it up to `used` bytes."""
    sec = "## Promoted lessons\n\n" + body
    H.write_text(sec + "- " + "p" * (used - len(sec.encode()) - 3) + "\n", encoding="utf-8"); L.write_text(entries, encoding="utf-8")
    return m.planned_promotion("stage-e", "hub-9", (entries, H.read_text(encoding="utf-8")), H)
def retire(*ids):
    """(exit code, output): the failures of the command are its exceptions"""
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        try:
            rc = m.cmd_lessons(argparse.Namespace(stage="stage-e", retire=list(ids)))
        except m.hc.UsageError as e:
            rc = 2; print(e)
        except m.hc.Failure as e:
            rc = 1; print(e)
    return rc, out.getvalue()
def journal(): return "".join(p.read_text(encoding="utf-8") for p in d.glob("coordinator/work/journal-*.md"))
P, text = "promoted: hub-rules.md 2026-11-01", "do this and then check that."
case = sys.argv[2]
if case == "write":   # hub-rules.md cannot be written: the old rule still acts, so it is no success
    setup(entry(1, P, 2, text) + entry(2, "proposed", 2, text), auto(1, text), 4090)
    real = m.hc.atomic_write
    def failing(path, body):
        if Path(path).name == "hub-rules.md":
            raise OSError(28, "No space left on device")
        real(path, body)
    m.hc.atomic_write = failing
    rc, out = retire("L-001")
    assert rc == 1 and "L-001" in H.read_text() and "status: retired" in L.read_text(), (rc, out)
    assert "still in" in out and "still in" in journal(), (out, journal())
    m.hc.atomic_write = real
    rc, out = retire("L-001")   # the same command again finishes it
    assert rc == 0 and "(L-001," not in H.read_text() and "(L-002, lessons.md, auto)" in H.read_text(), (rc, out)
elif case == "later":   # a smaller lesson after the waiting one takes the room left: the advice counts with it
    big = "x" * 110
    done, left, *_ = setup(entry(1, P, 2, "a" * 60) + entry(4, P, 2, "b" * 20) + entry(2, "proposed", 2, big) + entry(3, "proposed", 2, "c"),
                           auto(1, "a" * 60) + auto(4, "b" * 20), 4040)
    assert done == ["L-003"] and len(left) == 1, (done, left)
    ids = m.lesson_ids(left[0].split("--retire ")[1])
    m.promote_lessons("stage-e", "hub-9", False)
    rc, out = retire(*ids)
    assert rc == 0 and "(L-002, lessons.md, auto)" in H.read_text(), (ids, out)
elif case == "twice":   # one id on two entries: which one is meant is not the tool's guess
    setup(entry(1, P, 2, text) + entry(1, "proposed", 1, "another."), auto(1, text), 4000)
    before = L.read_text(), H.read_text()
    rc, out = retire("L-001")
    assert rc == 2 and "lines 1, 7" in out and (L.read_text(), H.read_text()) == before, (rc, out)
elif case == "orphan":   # a line whose entry is gone from lessons.md does not end the search
    left = setup(entry(1, P, 2, text) + entry(2, "proposed", 2, text), auto(7, "no entry.") + auto(1, text), 4090)[1]
    assert "--retire L-001`" in left[0], left
elif case == "mention":   # a hand-written line that mentions the waiting lesson is not its line
    left = setup(entry(1, P, 5, text) + entry(2, "proposed", 2, text), auto(1, text) + "- see also L-002 (L-900, lessons.md)\n", 4090)[1]
    assert "--retire L-002`" in left[0], left
    before = H.read_text(); rc, out = retire("L-002")
    assert rc == 0 and "status: retired" in L.read_text() and H.read_text() == before, (rc, out)
elif case == "undo":   # skills/handoff/references/lessons.md: back to `proposed`, the next takeover promotes it with room
    setup(entry(1, P, 2, text), auto(1, text), 3000)
    assert retire("L-001")[0] == 0 and "(L-001," not in H.read_text()
    L.write_text(__import__("re").sub(r"- status: retired.*", "- status: proposed", L.read_text()))
    assert m.promote_lessons("stage-e", "hub-9", False)[0] == ["L-001"] and "(L-001, lessons.md, auto)" in H.read_text()
elif case == "lock":   # a takeover or another --retire holds the stage's lock: the command waits for it
    setup(entry(1, P, 2, text), auto(1, text), 3000)
    before = L.read_text()
    with m.autopilot.state_lock("stage-e"):
        run = subprocess.Popen([sys.argv[1] + "/hub", "lessons", "--stage", "stage-e", "--retire", "L-001"], stdout=subprocess.DEVNULL)
        time.sleep(4)
        waited = run.poll() is None and L.read_text() == before
    assert run.wait(60) == 0 and waited and "status: retired" in L.read_text(), waited
PY
edge(){ python3 $R/round.py $B "$1" > $R/edge-$1.out 2>&1; rc=$?; [ $rc = 0 ] || tail -1 $R/edge-$1.out | cut -c1-600; check $rc 0 "swap: $2"; }
edge write "hub-rules.md not written is exit 1, said and journaled; the same command again finishes it"
edge later "the advice counts the smaller lesson promoted in the same pass"
edge twice "an id with two entries is refused with their lines, nothing written"
edge orphan "a line without an entry is skipped, the next candidate is named"
edge mention "a waiting lesson that a hand-written line mentions can be retired as advised"
edge undo "back to proposed, a retired lesson is promoted again when there is room"
edge lock "the command waits for the stage's lock"
# 15. a `hurt` after the promotion: the next takeover takes the rule line back and says so; the other lines stay
printf -- '- verdict (L-001, hub-9 06.11): hurt — it blocked a merge\n' >> $L
$B/hub takeover --stage stage-a --session $HUB2 --handoff $C/on3-done.md > $R/pr7.out 2>&1; check $? 0 "hurt after promotion: takeover"
grep -q '(L-001, lessons.md' $RULES; check $? 1 "…the L-001 rule line is gone"
grep -q '(L-002, lessons.md, auto)' $RULES && grep -q '^- padding rule 00' $RULES && grep -q '^## Later section' $RULES; check $? 0 "…the other lines and sections stay"
grep -q 'ATTENTION: ## Promoted lessons of .*: took back the line(s) of L-001 — settle' $R/pr7.out; check $? 0 "…and the takeover says so"
# 16. the takeover takes back only its own lines (`, auto)`), and only inside the real section: a hand-written line of a
# hurt lesson stays and is named; a `##<tab>` heading ends the section; a fenced example of the section is not one
python3 - $B/hub $R/stage-r <<'PY'
import importlib.machinery, importlib.util, sys
from pathlib import Path
loader = importlib.machinery.SourceFileLoader("hubmod", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("hubmod", loader)); loader.exec_module(m)
d = Path(sys.argv[2]); les, rules = d / "lessons.md", d / "hub-rules.md"
les.write_text("## L-001 — when X\n- status: promoted: hub-rules.md 2026-11-01\n- lesson: do Y.\n"
               "- verdict: hub-3 2026-11-03 hurt — it broke Z\n", encoding="utf-8")
text = ("# Rules\n\n```markdown\n## Promoted lessons\n- fenced example (L-001, lessons.md, auto)\n```\n\n"
        "## Promoted lessons\n\n- written by the takeover (L-001, lessons.md, auto)\n"
        "- Always check the lock holder; replaces the rejected advice (L-001, lessons.md)\n\n"
        "##\tRelease approvals\n- owner approval required (L-001, lessons.md, auto)\n")
rules.write_text(text, encoding="utf-8")
got = m.promote_lessons("stage-r", "hub-4", False)
assert got == ([], [], ["L-001", "L-001 (hand-written line kept: check it)"]), got
assert rules.read_text(encoding="utf-8") == text.replace("- written by the takeover (L-001, lessons.md, auto)\n", ""), rules.read_text()
PY
check $? 0 "reconcile: only the takeover's own line goes; the hand line, the ##<tab> section and the fenced example stay"
cp $R/lessons.keep $L

# entries as one bullet, verdicts led by their lesson, a paragraph of one shift's verdicts; a slip that came back or a rule nobody
# applied is no `hurt`; an id in a form the parser does not know is named
cat > $L <<'MD'
# Lessons — stage-a

- **L-074 (proposed, hub-34).** Keep a reviewer's checkout until its notes are closed.
- **L-079 (proposed, hub-35, 03.12)** — a review of a cached value found two blockers. Lesson: when a value is reused, name the
  moment it must be true.
- **L-080 (promoted, hub-35).** Three MRs shared files. Lesson: fix the merge order at launch.
## L-081 — before a walk with a write
- status: proposed
- lesson: check the preconditions by one read.
## L-082 — a rule wider than the defect
- lesson: state the rule no wider than the defect.
## L-083 — five shapes of a slip
- lesson: apply the rule.
- verdict (hub-1, 01.12): hurt-by-omission — nobody applied it
- verdict (hub-2, 02.12): hurt-by-absence again — the brief did not name it
- verdict: hurt again (hub-3 03.12: the same slip)
- verdict (hub-4, 04.12): helped again — evidence
## L-084 — a control: a plain hurt
- lesson: do it.
- verdict (hub-1, 01.12): hurt — it was wrong again

## hub-56, 19.12 14:20 — verdicts
- L-079 — verdict: helped (hub-56): six trains (see L-084).
- L-081/L-080 — verdict: helped (hub-56): twice.
- L-082 — verdict: hurt where skipped (hub-56): see L-081.

- **hub-57, 20.12 — verdicts.** L-079/L-081 (a value (cached), named) — helped ×3 (a, b), nothing lost. L-082 (wider rule) — hurt again, same shape: round 2. L-074 (keep it) — no effect: L-084 hurt last week. L-080 — helped, then hurt: both.
- **hub-58, 21.12 — verdicts.** L-082 (wider rule) — hurt once: my rule was wrong.

- L-POOL-001 — an id with no form the parser knows
### L-12b — a malformed id
- see L-999 in another file
MD
python3 - $B <<'PY'
import importlib.machinery, importlib.util, sys
sys.path.insert(0, sys.argv[1])
loader = importlib.machinery.SourceFileLoader("hubcmd", sys.argv[1] + "/hub")
hub = importlib.util.module_from_spec(importlib.util.spec_from_loader("hubcmd", loader)); loader.exec_module(hub)
got = {e[0]: e for e in hub.lessons_entries("stage-a")}
want = {"L-074": ("proposed", 0, 0), "L-079": ("promotable", 2, 0), "L-080": ("promoted", 1, 0), "L-081": ("promotable", 2, 0),
        "L-082": ("", 0, 0), "L-083": ("", 1, 0), "L-084": ("retired", 0, 1)}
assert {k: (v[2], v[3], v[4]) for k, v in got.items()} == want, {k: v[2:5] for k, v in got.items()}
assert got["L-079"][8] == "when a value is reused, name the moment it must be true.", got["L-079"]
assert got["L-074"][8] == "" and got["L-074"][1].startswith("Keep a reviewer's checkout"), got["L-074"]
assert hub.unread_lesson_ids("stage-a") == ["L-POOL-001", "L-12b"], hub.unread_lesson_ids("stage-a")
line = hub.lessons_digest_line("stage-a")
assert "2 lesson ids not read" in line and "L-POOL-001, L-12b" in line, line
assert hub.unread_lesson_ids("stage-a", "## L-001 — a\n- lesson: b\n- L-001 — see it\n") == [], "control: a known id is not named"
PY
check $? 0 "lessons as bullets and shift verdicts are read; hurt by omission, by absence, again and once are not; unread ids are named"
$B/hub takeover --stage stage-a --session $HUB2 --handoff $C/off-filled.md --dry-run > $R/bullet.out 2>&1
grep -q 'ATTENTION: 2 lesson ids not read' $R/bullet.out; check $? 0 "the takeover digest warns about them"
# a promotion is read back: a bullet lesson (one line or several) gets the word in its own parentheses, nothing else in
# it changes, and the 2nd and 3rd takeover promote nothing and leave both files byte for byte (review of #208)
mkdir -p $R/stage-p
python3 - $B $R/stage-p <<'PY'
import importlib.machinery, importlib.util, sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
loader = importlib.machinery.SourceFileLoader("hubcmd", sys.argv[1] + "/hub")
hub = importlib.util.module_from_spec(importlib.util.spec_from_loader("hubcmd", loader)); loader.exec_module(hub)
d = Path(sys.argv[2]); les, rules = d / "lessons.md", d / "hub-rules.md"
one = "- **L-080 (proposed, hub-35).** Three MRs shared files. Lesson: fix the merge order at launch.\n"
many = ("- **L-079 (proposed, hub-35, 03.12)** — a review of a cached value found two blockers. Lesson: when a value is reused,\n"
        "  name the moment it must be true.\n")
head = "## L-001 — heading form (control)\n- status: proposed\n- lesson: do the heading thing.\n"
verdicts = "\n## hub-56 — verdicts\n" + "".join(
    f"- {lid} — verdict: helped (hub-{n}): a.\n" for lid in ("L-001", "L-079", "L-080") for n in (56, 57))
before = "# Lessons — stage-p\n\n" + head + "\n" + many + one + verdicts
les.write_text(before, encoding="utf-8"); rules.write_text("# Rules\n", encoding="utf-8")
got = hub.promote_lessons("stage-p", "hub-60", False)
assert got == (["L-001", "L-079", "L-080"], [], []), got
text, ruled = les.read_bytes(), rules.read_bytes()
status = {e[0]: e[2] for e in hub.lessons_entries("stage-p")}
assert status == {"L-001": "promoted", "L-079": "promoted", "L-080": "promoted"}, status
now = les.read_text(encoding="utf-8")
assert many.replace("(proposed", "(promoted") in now and one.replace("(proposed", "(promoted") in now, now
line = next(l for l in now.splitlines(keepends=True) if l.startswith("- status: promoted"))   # the heading entry's
assert now.replace(line, "- status: proposed\n").replace("(promoted, ", "(proposed, ").replace("(promoted, ", "(proposed, ") == before, now
assert "name the moment it must be true. (L-079, lessons.md, auto)" in rules.read_text(encoding="utf-8"), rules.read_text()
for tag in ("hub-61", "hub-62"):
    got = hub.promote_lessons("stage-p", tag, False)
    assert got == ([], [], []), (tag, got)
    assert les.read_bytes() == text and rules.read_bytes() == ruled, (tag, les.read_text(), rules.read_text())
PY
check $? 0 "promotion of a bullet lesson is read back: three rounds promote it once and only the word in its parentheses changes"
# `hurt` retires only when said bare, then the evidence; with words after it (the miss happened again: `hurt a third time`,
# `hurt once: …`, `hurt by being repeated`) the verdict is ambiguous and the lesson stays open to judge (review of #208)
python3 - $B <<'PY'
import importlib.machinery, importlib.util, sys
sys.path.insert(0, sys.argv[1])
loader = importlib.machinery.SourceFileLoader("hubcmd", sys.argv[1] + "/hub")
hub = importlib.util.module_from_spec(importlib.util.spec_from_loader("hubcmd", loader)); loader.exec_module(hub)
# every shape a verdict is read in; {} is the verdict word and what follows it
shapes = ("- verdict: hub-3 2026-11-01 {}", "- verdict: hub-3, 2026-11-01 — {}", "- verdict (L-001, hub-3 01.11): {}",
          "- verdict (hub-3, 01.11): L-001 {}", "- L-001 — verdict: {}", "- **hub-3, 01.11 — verdicts.** L-001 (the cue) — {}")
ambiguous = ("hurt a third time: the same rule", "hurt a fourth time, cheaply: again", "hurt once: my brief demanded it",
             "hurt by being repeated: a second post", "hurt once — the rebase ran without await", "hurt, cheaply")
plain = ("hurt — it broke Z", "hurt (it broke Z)", "hurt: it broke Z", "hurt. It broke Z.", "hurt; it broke Z",
         "hurt - it broke Z", "hurt")
bad = []
for shape in shapes:
    for words, want in [(w, 0) for w in ambiguous] + [(w, 1) for w in plain]:
        e = hub.lessons_entries("x", "## L-001 — cue\n- status: proposed\n- lesson: do it.\n\n" + shape.format(words) + "\n")[0]
        if (e[4], e[2]) != (want, "retired" if want else "proposed"):
            bad.append((shape.format(words), e[2], e[4]))
bold = hub.lessons_entries("x", "## L-001 — cue\n- verdict: hub-3 2026-11-01 **hurt** — it broke Z\n")[0]
assert not bad and bold[4] == 1, (len(bad), bad, bold)
PY
check $? 0 "hurt with words after it retires nothing; hurt said bare, then the evidence, still retires"
cp $R/lessons.keep $L
exit $fail
