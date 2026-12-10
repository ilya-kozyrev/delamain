#!/bin/bash
# The end of a run without a status word (WP9, N1-11 / DAY-12 / C-12 / D-06 / D-12): a run that ended with code 0 and a
# successful result is journaled as the neutral `ENDED <role>` (`REVIEWED <role>` for a review role), never as an
# alarm-looking `EXIT`; EXIT stays for an abnormal end; the hub's default wake pattern includes the new words; a progress
# line is not a status word. Both engines (stand-in CLIs, no model).
. "$(dirname "$0")/lib.sh"
new_home; export HUB_STAGE=stage-a HUB_TAG=hub-test CLAUDE_BIN=$T/fake_claude.py CODEX_BIN=$T/fake_codex.py
R=$AGENT_HUB_HOME; W=$R/w; mkdir -p $W; echo "brief: do the thing" > $W/b.md
J(){ journal stage-a; }
wait_dead(){ for i in $(seq 1 60); do $B/agent status "$1" | grep -q 'ALIVE' || return 0; sleep 0.5; done; }
spawn(){ FAKE_HOLD=1 FAKE_CODEX_HOLD=1 $B/agent spawn --role "$@" --cwd $W --brief $W/b.md > /dev/null 2>&1; }
ended(){ grep -c "^- [0-9:]* \[${2:-$1}\] ENDED $1: " "$(J)"; }
reviewed(){ grep -c "^- [0-9:]* \[${2:-$1}\] REVIEWED $1: " "$(J)"; }
exits(){ grep -c "EXIT $1: " "$(J)"; }
PAT=$(python3 -c "import sys; sys.path.insert(0, '$B'); import hubcore as hc; print(hc.status_pattern())")
PAT_OWN=$(python3 -c "import sys; sys.path.insert(0, '$B'); import hubcore as hc; print(hc.status_pattern(exit_word=False))")

# 1. a clean run with no status word: ENDED under the agent's tag, no EXIT, and the hub's default pattern wakes on it
spawn plain --model haiku; wait_dead plain; sleep 1
check "$(ended plain)" 1 "claude: a clean run without a status word journals ENDED"
check "$(exits plain)" 0 "…and no EXIT line"
LINE=$(grep "ENDED plain: " "$(J)")
echo "$LINE" | grep -q 'ENDED plain: finished, no status word in the journal; code 0, turns 1; last: echo: .* — agent status plain'; check $? 0 "…the line says what ended, the code, the turns and the last text"
echo "$LINE" | grep -Eq "$PAT"; check $? 0 "the hub's default wake pattern matches it (the agent stopped: the hub wakes)"
echo "$LINE" | grep -Eq "$PAT_OWN"; check $? 1 "…but it is not counted as an agent's own status word"
echo "- 10:00 [plain] ENDED plain: x" | grep -Eq "$PAT_OWN"; check $? 1 "…nor is REVIEWED"
echo "- 10:00 [plain] DONE report" | grep -Eq "$PAT_OWN"; check $? 0 "positive control: DONE is"

# 2. a review role: REVIEWED. Names that merely contain the letters are not review roles
spawn review-pr34 --model haiku; wait_dead review-pr34; sleep 1
check "$(reviewed review-pr34)" 1 "a review role (review-pr34) journals REVIEWED"
check "$(ended review-pr34)" 0 "…not ENDED"
# …and its assembled prompt has one delivery contract: the brief and the review footer both send the review to the report
# path and end the final answer with the VERDICT line; the executor footer's journal-on-events demands are absent
FAKE_HOLD=1 $B/agent spawn --role review-tpl --cwd $W --brief $B/../templates/brief-review.md --model haiku > /dev/null 2>&1; wait_dead review-tpl
prompt_of(){ python3 - "$W/prompts.log" "$1" <<'PY'
import sys
for block in open(sys.argv[1], encoding="utf-8").read().split("\n=====\n"):
    if f'You are "{sys.argv[2]}"' in block: print(block); break
PY
}
prompt_of review-tpl | tr -s ' \n' '  ' > $R/prompt-review.txt  # one line: the footer wraps its sentences
grep -q 'launched by `agent spawn` writes the review .* to the report path its footer names and ends its final answer' $R/prompt-review.txt; check $? 0 "review role: the brief sends the review to the report path its footer names"
grep -q 'to `[^`]*/review-tpl-REPORT.md`, and end your final answer with the same VERDICT line' $R/prompt-review.txt; check $? 0 "…and the footer names that path and the VERDICT line"
grep -q 'The full report goes to\|Write only on events\|Talk to the hub only' $R/prompt-review.txt; check $? 1 "…the executor footer's report/journal-on-events demands are absent"
prompt_of plain > $R/prompt-plain.txt
grep -q 'The full report goes to' $R/prompt-plain.txt && ! grep -q 'end your final answer with the same VERDICT line' $R/prompt-plain.txt; check $? 0 "control: an executor keeps the executor footer"
spawn desktop-review --model haiku; wait_dead desktop-review; sleep 1
check "$(reviewed desktop-review)" 1 "desktop-review journals REVIEWED too"
spawn preview --model haiku; wait_dead preview; sleep 1
check "$(ended preview)" 1 "negative: preview is not a review role (ENDED)"
check "$(reviewed preview)" 0 "…no REVIEWED"
spawn reviewfix --model haiku; wait_dead reviewfix; sleep 1
check "$(ended reviewfix)" 1 "negative: reviewfix is not a review role (ENDED)"

# 3. a status word of the agent's own: no line at all; a progress word is not one
cat > $W/jl.md <<'B'
brief
B
FAKE_HOLD=3 $B/agent spawn --role fin --tag hub-test-fin --cwd $W --model haiku --brief $W/jl.md > /dev/null 2>&1
$B/jlog --tag hub-test-fin "DONE report at work/fin-REPORT.md" > /dev/null
wait_dead fin; sleep 1
check "$(grep -c 'ENDED fin\|EXIT fin\|REVIEWED fin' "$(J)")" 0 "a DONE line of its own: no ENDED, no EXIT"
FAKE_HOLD=3 $B/agent spawn --role prog --tag hub-test-prog --cwd $W --model haiku --brief $W/jl.md > /dev/null 2>&1
$B/jlog --tag hub-test-prog "PROGRESS 2 of 5 packages written, tests next" > /dev/null
wait_dead prog; sleep 1
check "$(ended prog hub-test-prog)" 1 "a PROGRESS line is not a status word: the run's end is still reported (ENDED)"
grep -q 'PROGRESS 2 of 5' "$(J)" && ! grep 'PROGRESS' "$(J)" | grep -Eq "$PAT"; check $? 0 "…and the PROGRESS line itself wakes nobody"

# 4. abnormal ends stay EXIT: a killed run (no result), a failing CLI result
spawn dead --model haiku; python3 - "$B" <<'PY'
import json, os, sys, time
p = json.load(open(os.path.join(os.environ["AGENT_HUB_HOME"], "stage-a/agents/dead/meta.json")))["pid"]
os.killpg(p, 9)
PY
sleep 1; $B/agent status dead > /dev/null 2>&1
check "$(grep -c 'EXIT dead: killed (no result)' "$(J)")" 1 "a killed run: EXIT killed (no result), as before"
check "$(ended dead)" 0 "…never ENDED"
# the exit-note itself, fed a hand-made log: an error result with code 1, and code 0 with no result at all
exit_note(){  # exit_note ROLE CODE [LOG TEXT [ENGINE]]
python3 - "$R" "$B" "$1" "$2" "${3:-}" "${4:-claude}" <<'PY'
import json, os, sys, subprocess
R, B, role, code, result, engine = sys.argv[1:]
d = f"{R}/stage-a/agents/{role}"; os.makedirs(d, exist_ok=True)
json.dump({"role": role, "tag": role, "stage": "stage-a", "session_id": f"s-{role}", "dir": d, "runs": [{"at": "2026-01-01T00:00:00+00:00"}],
           "pid": 1, "model": "haiku", "engine": engine, "cwd": R}, open(f"{d}/meta.json", "w"))
open(f"{d}/log.jsonl", "w").write((result + "\n") if result else "")
subprocess.run([f"{B}/agent", "exit-note", role, "--stage", "stage-a", "--code", code], check=True)
PY
}
exit_note errd 1 '{"type": "result", "subtype": "error_max_turns", "is_error": true, "num_turns": 3, "result": "stopped"}' > /dev/null
grep -q '\[errd\] EXIT errd: error_max_turns, error; code 1' "$(J)"; check $? 0 "an error result with code 1 stays EXIT"
exit_note errn 0 > /dev/null
grep -q 'EXIT errn: no result — died or killed; code 0' "$(J)"; check $? 0 "code 0 without a result stays EXIT (died or killed)"
exit_note errc 1 '{"type": "result", "subtype": "success", "is_error": false, "num_turns": 1, "result": "ok"}' > /dev/null
grep -q 'EXIT errc: .*code 1' "$(J)"; check $? 0 "a success result with a non-zero code stays EXIT"
exit_note errok 0 '{"type": "result", "subtype": "success", "is_error": false, "num_turns": 1, "result": "ok"}' > /dev/null
grep -q 'ENDED errok: .*code 0' "$(J)"; check $? 0 "positive control: the same result with code 0 is ENDED"
asst(){ python3 -c 'import json,sys; print(json.dumps({"type": "assistant", "message": {"id": "m1", "content": [{"type": "text", "text": sys.argv[1]}]}}))' "$1"; }
export TZ=UTC  # Codex renders a bare reset clock in the CLI timezone
# a run the usage limit stopped (audit 2026-11-21 § 7 item 6): EXIT stays the first word, the line says LIMIT and the reset
# time instead of "success, error"; a recorded Claude result, a recorded Codex failed turn, no time, an ordinary error
LIM='{"type": "result", "subtype": "success", "is_error": true, "api_error_status": 429, "terminal_reason": "api_error", "num_turns": 7, "result": "You\u2019ve hit your 5-hour limit \u00b7 resets 6:20pm (Europe/Moscow)"}'
exit_note lim-c 1 "$(asst "You've hit your 5-hour limit · resets 6:20pm (Europe/Moscow)")
$LIM" > /dev/null
grep -q '\[lim-c\] EXIT lim-c: LIMIT, resets [0-9-]* 15:20 UTC; code 1, turns 1 — agent status lim-c' "$(J)"; check $? 0 "a Claude usage-limit end: EXIT <role>: LIMIT, resets <time>"
grep 'EXIT lim-c: ' "$(J)" | grep -Eq "$PAT"; check $? 0 "…EXIT is still the first word: the hub's wake pattern matches"
grep 'EXIT lim-c: ' "$(J)" | grep -q 'success, error'; check $? 1 "…and it no longer says success, error"
exit_note lim-s 1 '{"type": "result", "subtype": "success", "is_error": true, "api_error_status": 429, "result": "You'"'"'ve hit your session limit \u00b7 resets 9pm (Europe/Moscow)"}' > /dev/null
grep -q 'EXIT lim-s: LIMIT, resets [0-9-]* 18:00 UTC; code 1' "$(J)"; check $? 0 "the session-limit wording, a time without minutes"
exit_note lim-n 1 '{"type": "result", "subtype": "success", "is_error": true, "api_error_status": 429, "result": "You'"'"'ve hit your limit"}' > /dev/null
grep -q 'EXIT lim-n: LIMIT, reset unknown; code 1' "$(J)"; check $? 0 "a limit message without a time: LIMIT, reset unknown"
exit_note lim-x 1 '{"type": "thread.started", "thread_id": "t1"}
{"type": "turn.started"}
{"type": "error", "message": "You\u2019ve hit your usage limit. Visit https://chatgpt.com/settings/usage to purchase more credits or try again at Oct 29th, 2026 11:21 PM."}
{"type": "turn.failed", "error": {"message": "You\u2019ve hit your usage limit. Visit https://chatgpt.com/settings/usage to purchase more credits or try again at Oct 29th, 2026 11:21 PM."}}' codex > /dev/null
grep -q 'EXIT lim-x: LIMIT, resets 2026-10-29 23:21 UTC; code 1' "$(J)"; check $? 0 "a Codex failed turn (usage limit): LIMIT, resets <time>"
# Codex: the failure's own message decides, not the assistant's last text (review of #185)
CXA='{"type": "item.completed", "item": {"type": "agent_message", "text": "Investigating the hit your limit message in the log"}}'
exit_note lim-xa 1 '{"type": "thread.started", "thread_id": "t1"}
{"type": "turn.started"}
'"$CXA"'
{"type": "turn.failed", "error": {"message": "network connection lost"}}' codex > /dev/null
grep -q 'EXIT lim-xa: error, error; code 1' "$(J)" && ! grep 'EXIT lim-xa: ' "$(J)" | grep -q LIMIT; check $? 0 "codex: an assistant text that mentions the limit does not make an ordinary failure a LIMIT"
exit_note lim-xb 1 '{"type": "thread.started", "thread_id": "t1"}
{"type": "turn.started"}
{"type": "item.completed", "item": {"type": "agent_message", "text": "Checking the hit your limit wording, back shortly"}}
{"type": "turn.failed", "error": {"message": "You\u2019ve hit your usage limit. Visit https://chatgpt.com/settings/usage to purchase more credits or try again at 12:14 PM."}}' codex > /dev/null
grep -q 'EXIT lim-xb: LIMIT, resets [0-9-]* 12:14 UTC; code 1' "$(J)"; check $? 0 "codex: the reset time comes from the failure's message even after an unrelated assistant text"
exit_note lim-e 1 '{"type": "result", "subtype": "success", "is_error": true, "api_error_status": 429, "result": "API Error: 429 too many requests, retry later"}' > /dev/null
grep -q 'EXIT lim-e: success, error; code 1' "$(J)" && ! grep -q 'LIMIT' <(grep 'EXIT lim-e: ' "$(J)"); check $? 0 "control: an ordinary 429 error stays \"success, error\", not LIMIT"
exit_note lim-t 0 '{"type": "result", "subtype": "success", "is_error": false, "num_turns": 1, "result": "I read about the hit your limit message: ok"}' > /dev/null
grep -q 'ENDED lim-t: ' "$(J)"; check $? 0 "control: a clean run that merely mentions the words is not a limit stop"
# the quoted `last:` is the line with the outcome (VERDICT, a status word, a report path), not a closing delegation line
RES='{"type": "result", "subtype": "success", "is_error": false, "num_turns": 1, "result": "ok"}'
exit_note review-qv 0 "$(asst $'Review done.\nVERDICT: merge after fixes\nDelegation: nothing delegated, level 3')
$RES" > /dev/null
grep -q 'REVIEWED review-qv: .*; last: VERDICT: merge after fixes ' "$(J)"; check $? 0 "last: quotes the VERDICT line, not the delegation line after it"
grep -q 'REVIEWED review-qv: finished, outcome in its last answer; ' "$(J)"; check $? 0 "…and the line does not claim there is no outcome when the quote is one"
grep -q 'review-qv: finished, no status word' "$(J)"; check $? 1 "…(no \"no status word\" next to a VERDICT)"
exit_note quote-r 0 "$(asst $'Wrote the report to /w/x-REPORT.md.\nDelegation: Haiku for the probe')
$RES" > /dev/null
grep -q 'ENDED quote-r: .*; last: Wrote the report to /w/x-REPORT.md\. ' "$(J)"; check $? 0 "…a *-REPORT.md path counts too"
exit_note quote-n 0 "$(asst $'All green.\nSee you.')
$RES" > /dev/null
grep -q 'ENDED quote-n: .*; last: See you\. ' "$(J)"; check $? 0 "control: no outcome line anywhere → the last line, as before"
grep -q 'ENDED quote-n: finished, no status word in the journal; ' "$(J)"; check $? 0 "…and then \"no status word\" is true and said"
# quoted lines and fenced blocks are not the agent's result; a mid-sentence "VERDICT:" is not a verdict line
exit_note review-qf 0 "$(asst $'VERDICT: changes requested\n```\nVERDICT: merge\n```\nDelegation: nothing')
$RES" > /dev/null
grep -q 'REVIEWED review-qf: .*; last: VERDICT: changes requested ' "$(J)"; check $? 0 "last: a VERDICT inside a fenced example does not replace the real verdict"
exit_note review-qq 0 "$(asst $'VERDICT: merge after fixes\n> DONE all checks passed\nDelegation: nothing')
$RES" > /dev/null
grep -q 'REVIEWED review-qq: .*; last: VERDICT: merge after fixes ' "$(J)"; check $? 0 "…nor does a quoted (>) status line"
exit_note review-qm 0 "$(asst $'VERDICT: merge\nThe rule says VERDICT: x is final, see you.')
$RES" > /dev/null
grep -q 'REVIEWED review-qm: .*; last: VERDICT: merge ' "$(J)"; check $? 0 "…nor does a line that only mentions VERDICT: mid-sentence"
exit_note review-qb 0 "$(asst $'**VERDICT: merge**\nDelegation: nothing')
$RES" > /dev/null
grep -q 'REVIEWED review-qb: .*; last: \*\*VERDICT: merge\*\* ' "$(J)"; check $? 0 "positive control: a bold verdict line is a verdict line"
exit_note review-qd 0 "$(asst $'VERDICT: merge\nDelegation: level 3, Haiku digested status-footer-REPORT.md')
$RES" > /dev/null
grep -q 'REVIEWED review-qd: .*; last: VERDICT: merge ' "$(J)"; check $? 0 "last: a delegation line that names a *-REPORT.md does not replace the verdict"
exit_note review-qe 0 "$(asst $'Done with the probe.\nSee x-REPORT.md for details.\nSigned off.')
$RES" > /dev/null
grep -q 'REVIEWED review-qe: .*; last: See x-REPORT.md for details\. ' "$(J)"; check $? 0 "…and a report path still beats a plain last line when there is no verdict or status line"
# a resumed run that exits 0 before any answer of its own: the log still ends with the PREVIOUS run's result
OLD_RESULT='{"type": "result", "subtype": "success", "is_error": false, "num_turns": 1, "result": "ok"}'
INIT='{"type": "system", "subtype": "init", "session_id": "s-stale"}'
exit_note stale 0 "$OLD_RESULT
$INIT" > /dev/null
grep -q 'EXIT stale: no result — died or killed; code 0' "$(J)" && ! grep -q 'ENDED stale' "$(J)"; check $? 0 "claude: a resumed run with no result of its own (init after the old result) is EXIT, not ENDED"
check "$(exits stale)" 1 "…one line, the exit-note's own"
exit_note stale-ok 0 "$OLD_RESULT
$INIT
$OLD_RESULT" > /dev/null
grep -q 'ENDED stale-ok: ' "$(J)"; check $? 0 "positive control: the same log with the resumed run's own result is ENDED"
CDX_RUN='{"type": "thread.started", "thread_id": "t1"}
{"type": "turn.started"}
{"type": "item.completed", "item": {"id": "a", "type": "agent_message", "text": "done it"}}
{"type": "turn.completed", "usage": {"input_tokens": 1, "output_tokens": 1}}'
CDX_RESUME='{"type": "thread.started", "thread_id": "t1"}
{"type": "turn.started"}'
exit_note cdx-stale 0 "$CDX_RUN
$CDX_RESUME" codex > /dev/null
grep -q 'EXIT cdx-stale: no result — died or killed; code 0' "$(J)" && ! grep -q 'ENDED cdx-stale' "$(J)"; check $? 0 "codex: a resumed run with no turn.completed of its own is EXIT, not ENDED"
exit_note cdx-ok 0 "$CDX_RUN" codex > /dev/null
grep -q 'ENDED cdx-ok: ' "$(J)"; check $? 0 "positive control: a Codex log whose last turn completed is ENDED"

# 5. Codex parity: the same classification for a Codex run
FAKE_CODEX_HOLD=1 $B/agent spawn --engine codex --role cdx --cwd $W --brief $W/b.md > /dev/null 2>&1; wait_dead cdx; sleep 1
check "$(ended cdx)" 1 "codex: a clean run without a status word journals ENDED"
check "$(exits cdx)" 0 "…no EXIT"
FAKE_CODEX_HOLD=1 $B/agent spawn --engine codex --role review-cdx --cwd $W --brief $W/b.md > /dev/null 2>&1; wait_dead review-cdx; sleep 1
check "$(reviewed review-cdx)" 1 "codex: a review role journals REVIEWED"
FAKE_CODEX=error FAKE_CODEX_HOLD=1 $B/agent spawn --engine codex --role cdx-bad --cwd $W --brief $W/b.md > /dev/null 2>&1; wait_dead cdx-bad; sleep 1
check "$(grep -c 'EXIT cdx-bad: error' "$(J)")" 1 "codex: an API failure stays EXIT"

# 6. a custom wake word still counts as the agent's own status
export AGENT_HUB_JWAIT_MATCH='PENDING OWNER'
FAKE_HOLD=3 $B/agent spawn --role pend --tag hub-test-pend --cwd $W --model haiku --brief $W/jl.md > /dev/null 2>&1
$B/jlog --tag hub-test-pend "PENDING OWNER: which branch?" > /dev/null; wait_dead pend; sleep 1
check "$(grep -c 'ENDED pend\|EXIT pend' "$(J)")" 0 "an extra wake word counts as a status word (no ENDED)"
unset AGENT_HUB_JWAIT_MATCH
for r in plain review-pr34 desktop-review preview reviewfix fin prog dead pend cdx review-cdx cdx-bad; do $B/agent stop $r > /dev/null 2>&1; done
exit $fail
