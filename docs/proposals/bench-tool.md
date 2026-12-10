# Proposal: `bench`, a repeatable model bench

Status: design for review. Nothing is implemented yet.

Business result: the owner writes a new task as data (a task pack) and runs one command on any list of models; the
tool runs the workers or reviewers, the blind judges, the scoring and the report the way the December 2026 bench did
by hand ([published result](../benchmarks/2026-12-gemini/README.md)). Models are launched only through `agent spawn`.

## What is kept from December and what is dropped

| December piece (hub work dir, not in this repo) | In `bench` |
|---|---|
| Standalone copy per worker: `git archive <sha>`, `git init`, one commit, no remote | kept: `copies/<role>/` |
| `sandbox-exec` wrapper passed as `CLAUDE_BIN` / `CODEX_BIN` / `AGENT_HUB_AGY_BIN`, Codex `trial_scope` permissions | kept, generalised: deny reading the pack, the run's control files and sibling copies; deny writing outside the own copy |
| Anonymous sample ids (`key.json`), scrubbed `changes.diff`, `diagnosis.md`, `changed-files/` | kept |
| Hidden acceptance harness run on the base and on every copy | kept; the harness is a pack file with a fixed calling contract |
| Sealed causes by each judge, first-pass review, clerk grouping, verification round | kept as four phases; the late rounds that December added by hand (new-causes cross-check, relevance votes) fold into one verification round that runs after every claim is in |
| Excess: sealed minimal plan, hunk/edit ordinals, per-hunk `N`/`R`/`E` labels, mechanical validator | kept almost verbatim (`validate.py`, `measure.py`) |
| Costs from task-outcome `run_ended` usage; Claude `cost_usd`, Codex/Gemini by token prices | kept; prices move to a data file |
| Incident-specific prompts (D1–D4 labels, quota wording, "75 tool calls"), Carbon substitution by Opus, `/private/tmp/wt-trial` paths, the fixture of the limit incident | dropped from code; the incident text lives only in the example pack |

## CLI

`bin/bench` (Python, stdlib), one entry point with subcommands. Model specs are `engine:model@effort`
(`claude:sonnet@high`, `codex:sol@high`, `agy:neon@high`); a judge spec may add `/top<N>` to judge only the N best
samples by the other judges' score (December's Carbon: `agy:carbon@medium/top3`).

| Command | Does | Models |
|---|---|---|
| `bench init <dir> --kind worker\|reviewer` | copies a scaffold pack with every field present and commented in its README | none |
| `bench validate <pack>` | checks the manifest and files; exit 2 and one line per problem naming the field (`truth.causes: file causes.json not found`) | none |
| `bench run <pack> --models A,B,… [--judges …] [--excess-judge …] [--clerk …] [--weight 0.667] [--quorum 2] [--stage S] [--run-id ID] [--guard seatbelt\|none] [--per-engine 1]` | without `--yes`: prints the plan (below) and exits 0, nothing created; with `--yes`: creates the run dir and runs the phases | yes |
| `bench resume <run-dir> --yes` | continues from the first phase without its `done` marker | yes |
| `bench status <run-dir>` | phase markers, agents, invalid ballots | none |
| `bench score <run-dir> [--weight W] [--quorum Q]` | recomputes `scores.json` from stored files | none |
| `bench report <run-dir> [--out DIR] [--lang ru\|en]` | writes `index.html` and `README.md` (table in the format of `docs/benchmarks/2026-12-gemini/`) | none |

`--judges` defaults to the pack's `judges`, else to the hub's reviewer table (`hub reviewer`) for class `code`: one top
model per vendor. Stage defaults to `$HUB_STAGE`; roles are `b-<run-id>-<n>` so a role name never reveals a model.

### Dry-run plan (DoD 5)

```
bench run docs/benchmarks/tasks/limit-resume --models claude:sonnet@high,codex:sol@high,agy:neon@high
task      limit-resume (worker) repo ilya-kozyrev/delamain @ c2ed786  truth 0 causes, incomplete -> sealed + extended
workers   claude:sonnet@high  codex:sol@high  agy:neon@high      (one at a time per engine)
judges    codex:astra@high  claude:fable@high  agy:carbon@medium/top3   clerk codex:astra@high   excess codex:astra@high
phases    prepare, seal, baseline, work, collect, accept, review, group, verify, excess, score, report
calls     3 workers + 3 seal + 8 review + 1 group + 3 verify + 1 plan + 3 excess = 22 model runs
quota     claude 5h 41% used, week 37%   codex 5h 12%, week 30%   gemini week 88% left, 5h 100% left (agy-review limits)
estimate  workers ~$9.8 (sonnet 1.6, sol 2.5, neon 5.7)  judges ~$18  total ~$28; wall ~3h10m (critical path: agy)
warnings  agy:carbon judges a Google worker: cross-vendor confirmation required for its claims
not launched: add --yes
```

Quota sources: Claude and Codex from `limit_pace.read_all()` (the same local samples the pace check reads; "unknown"
when there are none), Gemini from `agy-review limits --json --max-age 300`. A known shortfall (an engine whose
5-hour or weekly room is below the plan's estimate for it) is a warning in the plan and a refusal under `--yes`
unless `--over-quota` is given. Estimates come from `templates/bench/prices.json` (per model: token prices, a typical
worker and judge run in dollars and minutes, the Gemini quota percent per run, the source and date of each number);
an unknown model prints `?` and is counted as unknown, not zero. Every launch is first checked with
`agent spawn --dry-run`; its refusal stops the plan with that message.

## Task pack

A directory with `bench.json` and the files it names. JSON, not TOML, so the stdlib reads and writes it. Paths are
relative to the pack. A repository is referenced by URL and SHA; `--repo-path` or `repo.path_hint` names a local
clone, and the SHA is fetched if missing. Nothing from the repository is copied into the pack.

### Worker pack (the December task, ported as the example)

```
docs/benchmarks/tasks/limit-resume/
  bench.json
  assignment.md          the brief every worker gets, verbatim
  inputs/incident.txt    files copied into each copy next to the brief (scrubbed)
  accept/accept.py       hidden acceptance harness (+ its fixtures/)
  causes.json            optional truth: [] in this pack, so causes are sealed and extended
  README.md              what the task tests, where its numbers are published
```

```json
{
  "schema": 1,
  "id": "limit-resume",
  "kind": "worker",
  "title": "Work does not continue after a 5-hour usage limit",
  "repo": {"url": "https://github.com/ilya-kozyrev/delamain", "sha": "c2ed786…(full sha)"},
  "brief": "assignment.md",
  "inputs": ["inputs/incident.txt"],
  "done_when": "a local commit in the copy and trial-report.md",
  "acceptance": {"command": ["python3", "accept/accept.py", "{copy}", "{out}"], "timeout_s": 900},
  "truth": {"causes": "causes.json", "complete": false},
  "excess": {"enabled": true, "protected_interfaces": "CLI options and output, files under the hub home, cross-module signatures, journal lines",
             "cli_help": ["bin/agent spawn --help", "bin/watchdog --help"]},
  "judges": ["codex:astra@high", "claude:fable@high", "agy:carbon@medium/top3"],
  "excess_judge": "codex:astra@high",
  "scoring": {"weight": 0.6667, "quorum": 2},
  "report": {"lang": "ru", "title": "Gemini 4 в Delamain: кто чинит"}
}
```

Acceptance contract: `command` runs with `{copy}` (the worker's copy or the unpatched base) and `{out}` (an empty
directory); it writes `{out}/acceptance.json` with `{"scores": {"<scenario>": true|false, …}}` and may write anything
else there. Exit status other than 0 with no `acceptance.json` means every scenario failed, recorded with its stderr.
The harness runs on the base first; a base that already passes every scenario stops the run (the task tests nothing).

### Reviewer pack

```json
{
  "schema": 1,
  "id": "limit-resume-review",
  "kind": "reviewer",
  "title": "Review of the first revision of the limit-resume fix",
  "repo": {"url": "https://github.com/ilya-kozyrev/delamain", "base": "<sha>", "head": "<sha>", "history": "squash"},
  "brief": "brief.md",
  "truth": {"defects": "defects.json", "complete": true},
  "judges": ["codex:astra@high", "claude:fable@high"],
  "scoring": {"quorum": 2}
}
```

```json
[{"id": "K1", "title": "resume fires while the window is still closed", "mechanism": "reset time read in local time, compared in UTC",
  "where": "bin/watchdog:812", "severity": "high"}]
```

`history: squash` builds the copy as two commits (base tree, head tree) with neutral messages, so authorship and
review threads do not leak; `full` clones the range. Reviewers run read-only (Codex `--sandbox read-only`, Claude
`--permission-mode plan`, agy through its read-only review footer). The example in the docs is filled; whether to ship a
ported reviewer pack is a follow-up (the December reviewer task is from a closed-source product and cannot be ported).

### Validation

`bench_pack.py` validates against a table of fields (type, required per kind, file existence, `engine:model@effort`
syntax, SHA shape, `{copy}`/`{out}` placeholders, truth entries with unique ids and severity in `high|medium|low`).
It also rejects absolute home paths (`/Users/…`, `/home/…`) in pack text, because packs are meant to be committed to a
public repository. Each problem is one line naming the field; the test suite has a valid control and one invalid
control per rule.

## Run directory

Outside the repository: `<hub home>/bench/<run-id>/` (`run-id` = `<pack id>-<YYYYmmdd-HHMM>`).

```
run.json            resolved plan: pack sha256, repo sha, specs, judges, weight, quorum, tool version
control/            key.json (role -> sample id), truth.json (current cause/defect list), harness copy; denied to agents
copies/<role>/      worker copies (worker kind) or review checkouts (reviewer kind)
blind/<sample>/     changes.diff, diagnosis.md (or review.md), changed-files/, files.txt; what judges see
acceptance/<role|base>/acceptance.json
ballots/<phase>/<judge>/<sample|all>.json      validated JSON; raw answer kept beside it as .txt
excess/plan.md, seal.json, hunks.json, metrics.json, <sample>.json, ledger.tsv
costs.json          per role: calls, active minutes, usage, usd (null when a price is unknown)
scores.json         every number in the report, with the formula inputs
report/index.html, report/README.md
phases/<phase>.done one marker per finished phase (resume starts at the first missing one)
```

`costs.json` is a snapshot taken at `collect` from the stage's task outcomes, so later scoring never needs the stage.

## Phases (worker kind)

1. **prepare** — copies from `git archive <sha>`; pack `inputs` and the brief copied in; guard profiles written.
2. **seal** (only when truth is incomplete) — each judge reads the base read-only and returns its own causes before any
   worker output exists. Ballot `{"causes": [{"label", "mechanism", "where": "file:line"}]}`.
3. **baseline** — the harness on the base; the baseline share is the disqualification threshold.
4. **work** — workers through `agent spawn --engine E --model M --effort F --task-kind executor --cwd <copy>`, at most
   `--per-engine` at a time per engine; the tool waits on the agent's pid from `meta.json`.
5. **collect** — patch against the base including untracked files, anonymised packet, `costs.json` snapshot.
6. **accept** — the harness on every copy.
7. **review** — each judge reviews each blind sample (or its `topN`): which known causes the sample diagnosed, new
   causes, defects with severity and `file:line` and a triggering scenario.
8. **group** — the clerk groups equivalent cause claims (sealed + new) globally and defect claims per sample; it decides
   no truth. Members not placed by the clerk become singleton groups mechanically (December's `canonical()`).
9. **verify** — each judge votes on every cause group (true and relevant / not), lists each sample's diagnosed cause
   ids, and confirms or rejects every defect group with severity. Every input id must be present.
10. **excess** (when enabled) — the excess judge seals a minimal plan from the accepted causes and the base before any
    packet exists in its checkout (`seal.json` holds the plan's sha256); then one packet per turn, labels per hunk and
    edit ordinal, validated mechanically; an invalid judgement gets one corrective turn with the validator's message.
11. **score**, 12. **report** — offline.

Reviewer kind: prepare → work (reviewers) → collect (anonymised `review.md`) → **match** (each judge marks every
known defect per report `found|partial|missed` with a quote, and classifies the report's other findings
`confirmed|false|unverified` with evidence) → group (clerk, only the confirmed extras) → verify (only when extras exist)
→ score → report.

## Truth and consensus (DoD 3)

- A cause is accepted if at least `quorum` judges vote it true, or if it was proposed by a worker and a judge of a
  vendor different from that worker's confirms it. Pack causes marked `"given": true` are accepted without a vote.
- `complete: true` skips seal and the voting on new causes; the list is fixed.
- After verify the accepted list is final and every sample is scored against it, so a cause found late counts for
  every sample that diagnosed it (this is the December "rescore on the extended list" without extra rounds).
- A sample diagnosed a cause if at least `quorum` judges list it. A defect counts if at least `quorum` judges confirm
  it; its weight is the `quorum`-th highest severity among the confirmations (December: the second highest).
- With fewer judges than `quorum` on a sample (a `topN` judge skipped it), the quorum is over the judges that saw it,
  minimum 2 when 2 exist; the plan prints this.
- Reviewer kind: per known defect, the `quorum`-th highest mark (found 1, partial 0.5, missed 0). Extras confirmed by
  `quorum` judges, or by one judge of a vendor other than the reviewer's plus the clerk's grouping, extend the list when
  `complete` is false, and every reviewer is rescored on it.

## Formulas: one home, `bin/bench_score.py`

Pure functions over plain data, each with a docstring that is the formula:

- `main_score(diagnosed, causes, acceptance_share, weighted_defects) = 40·d/c + 40·a + 20·max(0, 1 − w/10)`;
  severity weights `high 3, medium 2, low 1`.
- `excess_score(changed, excess, interfaces, tests) = max(0, 100·(1 − excess/changed) − 10·interfaces − 5·tests)`,
  computed in `Fraction` as December did; 100 for an empty patch is not given — an empty patch is disqualified.
- `weighted(main, excess, w=2/3) = w·main + (1 − w)·excess`; `--weight` overrides; the report can show a second
  weight (the owner's 50/50 view) as an extra column.
- `disqualified(acceptance_share, baseline_share) = acceptance_share <= baseline_share`.
- `per_dollar(weighted, usd)`; `None` when the cost is unknown.
- `reviewer_score(marks) = Σ marks`, cost per review from `costs.json`.
- `judge_scores` (each judge's own score of each sample, from its own diagnosed list and own first-pass severities)
  and the **bias matrix** (judge vendor × worker vendor, mean score, on the shared cause basis) for the report.

## Judge prompts and ballot validation

Prompts are templates in `templates/bench/` (`seal.md`, `review.md`, `group.md`, `verify.md`, `match.md`,
`excess-plan.md`, `excess-judge.md`), filled with `string.Template`: the task title, the pack's brief, the protected
interfaces, input file names. Each ends with the exact JSON shape required, "every input id exactly once", read-only,
no journal, and a tool-call budget from the pack (`judge_calls`, default 75). Judges see only `blind/` packets and the
base; vendor, model and role never appear in a packet (scrubbed: copy paths, role names, `Co-authored-by` and
Delamain trailers).

The answer is read from the agent's log the way `agent` reads its exit quote (`task_outcomes.log_events` +
`engines.normalize_event`, last result or assistant text), and the first JSON object with the required key is taken
(December's `read_reply`). `bench_ballots.py` validates it per phase: required keys, every input id present once,
enums, non-empty evidence, ids that exist. An invalid ballot gets one corrective turn (`agent send` with the
validator's lines); a second failure marks the judge's ballot invalid for that phase, the run continues, and the
report names it. Judges run read-only: Codex `--sandbox read-only`, Claude `--permission-mode plan`, agy with the
guard denying writes.

## Costs and quotas per engine

- Usage: the stage's `task-outcomes/<task_id>.jsonl` `run_ended` events (summed over resumes).
- Claude: reported `cost_usd`. Codex: `(input − cache_read)·in + cache_read·cached + output·out`. agy:
  `input·in + cache_read·cached + (output + reasoning)·out`. Token prices per model id in `templates/bench/prices.json`
  with source and date; `--prices FILE` overrides. These match December's `metrics.py`.
- Quota before the run (plan) and after each agy call (`agy-review limits`), recorded in `costs.json`.

## Offline reproducibility (DoD 4)

`score` and `report` read only the run directory. The December run is archived in the repository as a trimmed run
directory, `docs/benchmarks/2026-12-gemini/run/`: normalised ballots (seal, review, group, verify per judge, with the
December late rounds already folded in by a one-off converter that is not committed), acceptance results, excess
judgements, the six scrubbed patches gzipped (about 115 KB in total), `costs.json`, `key.json`. No copies, no
transcripts, no 76 MB working set. `tests/t_bench.sh` runs `bench score` and `bench report` on it and compares with
the published table: main, causes, acceptance, excess, weighted, cost and per-dollar for all six workers, to the
published rounding, and Terra disqualified.

The December bias figures (55.3 vs 62.0 and so on) came from a different per-judge rule (first-pass claims only);
the archive keeps those inputs, so they are reproduced too, but they are not in the README table and are checked
separately.

## Tests

`tests/t_bench.sh` (no model is called): formula unit checks against hand-computed values; the December re-score;
`validate` on the example packs (valid controls) and on one broken copy per rule (missing `repo.sha`, unknown kind,
missing truth file, bad severity, home path in text) with the expected message; `run` without `--yes` on the example
pack with fake `agent`, `agy-review` and empty pace samples, checking the plan lines and that no run directory and no
spawn happened; one phase walk with `tests/fake_claude.py`-style stand-ins to prove spawn arguments and ballot
harvesting.

## Files

| File | Content |
|---|---|
| `bin/bench` | CLI |
| `bin/bench_pack.py` | manifest schema, validation, scaffold |
| `bin/bench_run.py` | phases, copies, guard, spawn, harvest, costs |
| `bin/bench_ballots.py` | ballot parsing and validation per phase; excess hunk parser and validator |
| `bin/bench_score.py` | formulas, consensus, bias |
| `bin/bench_report.py` | HTML (inline SVG charts, no external assets) and README table |
| `templates/bench/` | judge prompts, worker footer, `report.html`, `prices.json`, `pack-worker/`, `pack-reviewer/` scaffolds |
| `docs/benchmarks/README.md` | how to set a new task, run it, read the report |
| `docs/benchmarks/tasks/limit-resume/` | the ported December worker task |
| `docs/benchmarks/2026-12-gemini/run/` | the archived December run for re-scoring |

## Open points for the hub

1. Guard on macOS by default (`sandbox-exec`, as in December); on Linux the plan warns that workers can read the run
   directory and the pack. Acceptable?
2. The reviewer kind ships with a filled example in the docs and the scaffold, not with a ported real task (the
   December one is closed-source). A public reviewer pack (for example a past Delamain PR revision with its review
   findings as truth) can follow.
3. Archived December patches (~115 KB gzipped, Delamain code only, scrubbed) go into the public repository; they are
   needed to recount changed lines for the excess score offline.
