# § 7 Lessons of this shift

Read this when the draft has a `## 7. Lessons of this shift` (the hub home's `AGENT_HUB_HANDOFF_LESSONS` is on), and,
whatever that setting is, § "Promoting a lesson" when the takeover promoted lessons or its digest lists promotable, hurt
or retired ones. At a
handoff your context still holds the whole shift; after it that is gone and the journal keeps only events. A lesson is
what you would tell the next hub about how to work, with the moment it rests on.

## Procedure

1. Open `<hub home>/<stage>/lessons.md` (the draft prints the path; create it if absent). It is kept across handoffs —
   never delete it with them. You edit it by hand; there is no command. The takeover digest reads it and lists what to act on
   (below).
2. Judge the lessons listed under "Open lessons to judge". For each that actually acted in your shift, append a
   `verdict:` line (below). A lesson that did not come up gets none.
3. Write 0–3 new entries. "No lesson" is a valid answer: write `none: <reason>` in § 7. A lesson without `evidence`
   is not written.
4. Fill § 7 of the draft: the new ids (or `none: <reason>`) and the verdicts (or `none`). Never carry § 7 over from an
   earlier handoff, and never answer "module not used": with the setting on, the look back is due every shift.
   `hub handoff --finish`, `hub succeed --handoff` and the successor's `hub takeover` warn — never refuse — when § 7
   is missing, still holds `TODO`, or names neither a lesson id nor `none: <reason>`.

## Entry format

```markdown
## L-001 — <cue: when the lesson applies, one line>
- status: proposed        (you write only this, and later `promoted: <file> DATE` or `retired: DATE hub-N — reason`)
- by: hub-3, 2026-10-22
- lesson: one or two sentences, an instruction the next hub can follow
- evidence: the moment it rests on — a journal line (time + tag), an MR/PR, an ask id, a session id
- confidence: low | medium | high
- verdict: hub-4 2026-10-23 helped — evidence     (appended by later shifts; repeatable)
- verdict (L-001, hub-4 2026-10-23): helped — evidence    (a verdict on another entry: its id in the parentheses)
- verdict (hub-4, 23.10): L-001 helped (evidence). L-003 no effect.   (several lessons: a clause each)
```

The takeover promotes the `- lesson:` line (`- rule:`, `Rule:` or `Правило:` are read the same way); an entry without
one, only a heading and prose, is never promoted.

Three compact forms are read too: an entry as one bullet, `- **L-079 (proposed, hub-35, 03.12)** — what happened. Lesson: the
instruction` (without `Lesson:` it has no rule line); a verdict led by its lesson, `- L-127 — verdict: helped (hub-56): evidence`; and one
paragraph of a shift, `- **hub-57, 20.12 — verdicts.** L-059/L-113 (cue) — helped: evidence. L-061 — no effect.` An id that leads a
heading or a bullet in any other form is not read; the takeover digest names it ("lesson ids not read"): rewrite that entry.

Ids run on from the last one in the file. An id is `L-<digits>` (`L-007`) or carries the stage's prefix, as ask ids do
(`L-MC-005`): `L-<LETTERS>-<digits>`, capitals only. The check of § 7 accepts both and takes either as an answer. A verdict is `helped | hurt | no effect | confounded`; use `confounded` when
something else changed in the same shift and you cannot tell.

## What a verdict does

The hub derives the status from the verdict lines (`hub takeover` reads them; nobody keeps it by hand). A shift is the
`hub-N` of the verdict line, so several verdicts of one shift count once.

| verdicts | effect |
|---|---|
| `helped` from 2 different shifts, no `hurt` | promotable: the next `hub takeover` promotes it (below) |
| any `hurt` said bare, then the evidence: `hurt — …`, `hurt (…)`, `hurt: …` | retired: it leaves "Open lessons to judge"; the digest lists "retired by hurt: L-…" until you settle it (below) |
| `no effect`, `confounded`, `ignored`/`skipped`, `hurt by omission`, `hurt by absence`, `hurt again` (the rule was not applied, or the slip came back: the rule itself did no harm), or two words in one verdict | counts for nothing |
| words after `hurt` (`hurt a third time`, `hurt once: …`, `hurt by being repeated`, `hurt by vagueness`): the miss repeating and the rule doing harm read alike | counts for nothing: the lesson stays open to judge. To retire it write the bare form |

## Promoting a lesson

`hub takeover` promotes every promotable lesson itself; it does not go to the owner, and it does not depend on
`AGENT_HUB_HANDOFF_LESSONS`. Each becomes one line in the `## Promoted lessons` section of the stage's
`<hub home>/<stage>/hub-rules.md` (created when absent): the cue, the whole lesson and the source id, e.g.
`- handing a ready MR to merge-coord: send … (L-003, lessons.md, auto)`; a lesson is never cut. The entry's first `- status:` line becomes
`- status: promoted: hub-rules.md DATE hub-N (hub takeover)` (one is added under the heading when it has none), and
the takeover's start line in the journal names the ids. In an entry written as one bullet the status is the word in its
parentheses: the takeover turns `(proposed, hub-4)` into `(promoted, hub-4)` and changes nothing else; where this page
says to replace a `- status:` line, change that word there. Before planning, read the new lines:

1. A line that reads badly: reword it in place, never longer (the `handoff_size` hook refuses a section over 4 KiB);
   keep its `(L-…, lessons.md, auto)` tail, so that a later `hurt` takes it back.
2. A lesson a tool could catch (a hook, a script, a check in `hub`) is not a prose rule: delete its line, put a pointer
   in the plugin backlog (an entry in the plugin repository's `ROADMAP.md` or a GitHub issue, naming the lesson and its
   evidence) and change the status to `- status: promoted: backlog <entry or issue URL> DATE`.

A line that would take the section over 4 KiB is not written, nor one of an entry without a rule line: the lesson
stays promotable, the takeover prints "lessons left promotable: L-… (its whole line does not fit …)" or "(no rule text
…)", and the digest keeps listing them. The journal gets one line `@hub lessons need action — …` per lesson, once: again only
when its rule text or the reason changes (`<stage>/lessons-left.json`). For a full section the line names the least proven
rule (fewest helped shifts) and the command that swaps them, `hub lessons --stage S --retire L-…`: run it if that rule is
worth less than the waiting one. The retired entry keeps its text in lessons.md. To undo, set its status
back to `proposed` and keep its `helped` verdicts: the next takeover promotes it when there is room (`promoted` alone does
not bring the line back: restore the line by hand with it). If lessons.md or
hub-rules.md changes while the takeover writes (a hub that still runs adds a verdict), it plans again once, and after a
second change writes nothing and says so.

A promoted lesson keeps its entry. If a later shift gives it a `hurt` verdict, the next takeover takes its line out of
`## Promoted lessons` itself (only a line it wrote, ending `, auto)`, of a lesson with a `hurt` or a written `retired`,
which also heals a promotion that raced a `hurt`; a line you wrote is kept and named) and says so; the digest lists it under "promoted but hurt": delete the backlog
entry if it went there, replace its `- status:` line with `retired: DATE hub-N — reason`, and journal it. A
`hurt` on any other lesson retires it in the derived view, and the digest lists it as "retired by hurt" so that you look
at it once: if the `hurt` was right, replace the entry's `- status:` line with `retired: DATE hub-N — reason` (the digest
stops listing it); if it was not (another cause, a misread), change that verdict's word to `confounded` and add the
reason after the dash. Nothing else contests a `hurt`.

## Writing a good lesson

- The cue says WHEN: a situation the next hub can recognise ("before merging a PR that touches the lock board"), not a
  topic.
- The lesson is an instruction the next hub can follow, not a description of what happened.
- The evidence is a pointer, not a story: a journal line (time and tag), an MR/PR, an `ask` id, a session id.
- If it would read "be more careful" or "check more", it is not a lesson; leave it out.
- When the lesson is mechanical (the same slip can be caught by a check), prefer a hook, a script or a skill change
  over a prose rule: put it in the plugin backlog and write the lesson as a pointer to that.
