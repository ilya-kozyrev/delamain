# Reviewers

A review is a second reader of a change before it merges: a colleague's opinion that the hub checks against the code.
The hub does not hard-code who that colleague is. **By default a reviewer is an ordinary `agent spawn`** — a headless
agent with a review brief. A user who has something better to hand — a reviewer skill of their own, another vendor's
CLI, a cloud service with its own quota — plugs it in as a *reviewer skill* and lists it ahead of the default.

`hub reviewer` answers one question: *which reviewer, for this change, right now, and exactly how do I start it.*

The hub fills the review template's helper threshold from `hub reviewer` (`helper_threshold` in `--json`).
`AGENT_HUB_REVIEW_HELPER_LINES` is a non-negative integer (default 300 additions + deletions), read from env,
repository config or hub-home config; surrounding whitespace is ignored and an invalid value warns and falls back to 300.
Zero disables the size restriction, while named risks, disjoint scopes and call budgets still apply to judgement helpers. Below it, the reviewer starts no judgement-helper team; bounded mechanical
extraction is allowed. Larger deltas require named risks, disjoint scopes and call budgets before helpers start.

## Configuration

The setting `AGENT_HUB_REVIEWERS` is an ordered JSON list; the first entry that is available wins. Like every setting
it comes from the environment, a repository's `.agent-hub/config.json` or the hub home's `config.json`, in that order
([Configuration](reference.md#configuration)):

```json
{"AGENT_HUB_REVIEWERS": [
  {"name": "my-review-skill", "kind": "skill", "skill": "my-review-skill",
   "check": "my-review-quota --ok", "until": "2026-12-31", "for": ["code", "risky"]},
  {"name": "agent", "kind": "agent", "model": "opus", "effort": "high"}]}
```

| Field | | Meaning |
|---|---|---|
| `name` | required | Unique. An `agent` reviewer's role is `review-<name>`. Letters, digits, `.`, `_`, `-`; 64 characters at most. |
| `kind` | required | `agent` — a headless agent started with `agent spawn`; `skill` — a reviewer skill (contract below). |
| `skill` | kind `skill`, required | The skill's name, as the Skill tool knows it: letters, digits, `.`, `_`, `-` (64 characters at most), and one `:` for `plugin:skill`. |
| `model`, `effort` | kind `agent` | Default from `AGENT_HUB_REVIEW_MODEL` (`opus`) and `AGENT_HUB_REVIEW_EFFORT` (`high`). `model` is what `agent spawn --model` takes: `opus`, `sonnet`, `haiku`, `fable`, an alias of `AGENT_HUB_MODEL_MAP`, or a full id `claude-…` (letters, digits and `. _ : @ [ ] -` only, 100 at most — a Vertex id `claude-sonnet-4-5@20250929` is fine); `effort` one of `low`, `medium`, `high`, `xhigh`, `max`. A haiku reviewer gets its `effort` like any other (Haiku 5.5 has the setting; Haiku 4.5 ignores the flag). |
| `check` | optional | A shell command; exit 0 means "available now" — a quota probe, a login check. The verdict is the shell's own exit: a background child that keeps the output open does not hold it up. It runs in the hub home — not in the repository you are working in, whose `make`, `./script` or `npm` it would otherwise run — with a 10 s timeout (`AGENT_HUB_REVIEW_CHECK_TIMEOUT`, in seconds, finite and above 0, overrides it); on expiry its whole process group is killed. Its output is shown only by `--all`. |
| `until` | optional | `YYYY-MM-DD`: available through that day (hub time zone), not after — for a quota or a credit that expires. |
| `for` | optional | The change classes the entry serves (next section), each made of letters, digits, `.`, `_`, `-` (64 characters at most). Absent: every class. |
| `second` | optional | `true` or `false` (a JSON boolean, nothing else). `true`: the entry serves [second opinions](#a-second-opinion) only; a plain `hub reviewer` walk passes over it without running its `check`. |

Rules the tool enforces:
- **A `check` from a repository's config is never run.** A cloned repository must not run commands through the hub:
  such an entry is skipped, with a warning that names it. Put entries with a `check` in the environment or in the hub
  home's `config.json`. (An entry without a `check` works from either place.) The refusal covers the hub's own config
  files only: the environment is trusted, and a repository's `.claude/settings.json` has an `env` block that Claude
  Code applies to the session once you trust the folder — it can set `AGENT_HUB_REVIEWERS`, `check` included, and the
  hub cannot tell that from you setting it. Trust a folder only if you would run its commands.
- **Nothing a repository writes reaches the line the hub runs, or the text it reads, unchecked.** `name`, `skill`,
  `model`, `effort` and the change classes must match the patterns above whichever layer they come from; an entry that
  does not is reported and skipped, and a rejected key or value is echoed back cut to 30 characters. The `agent spawn` line the hub is told to run has every value shell-quoted. `--json` repeats the text of a `check` only for an entry whose check was run. An alias of `AGENT_HUB_MODEL_MAP` must stand for a model id too (letters, digits and `. _ : @ [ ] / -`, so a Bedrock id or an inference-profile ARN is fine); a pair outside that is reported and left out.
- **A broken entry is reported and skipped, never a crash.** Not an object, a missing or duplicate `name`, an unknown
  `kind`, a `skill` entry without a valid `skill`, a field that belongs to the other kind, a bad `model`, `effort`,
  `until` or class, a `second` that is not a boolean, an unknown field (a misspelt `for` must not quietly widen an entry to every class). A list with no valid entry — or
  not valid JSON — falls back to the built-in default.
- **The built-in default** when nothing is set is one entry, `{"name": "agent", "kind": "agent"}`, with the model and
  effort from `AGENT_HUB_REVIEW_MODEL` and `AGENT_HUB_REVIEW_EFFORT`.
- There is no implicit fallback: if every listed entry is unavailable, `hub reviewer` exits 1. Keep an `agent` entry
  last if a review must always be possible.

## Choosing

```
hub reviewer [--for CLASS] [--author ROLE|ENGINE[/MODEL]] [--stage STAGE] [--json] [--all] [--second]
```

It walks the list in order and stops at the first entry that is available now: not past its `until`, serving the
class `--for` names (without `--for` no entry is filtered by class), and — if it has a `check` — passing it. It prints
the choice and how to start it:

```
$ hub reviewer --for code
reviewer: my-review-skill (skill my-review-skill)
start: load skill `my-review-skill`; give it the brief file, the repository, the base sha and the head ref (…)

$ hub reviewer --for docs        # the skill serves code and risky only
reviewer: agent (agent opus/high)
start: agent spawn --role review-agent --cwd <REPO> --model opus --effort high --task-kind review --task-class judgement --change-class docs --brief <BRIEF>

$ AGENT_HUB_ENGINE=codex hub reviewer --for code --stage web
reviewer: agent (agent <latest-listed-astra-id>/high)
start: agent spawn --role review-agent --cwd <HUB_HOME>/web/coordinator/work --target-repo <REPO> --engine codex --sandbox workspace-write --model astra --effort high --stage web --reason 'reviewer policy: codex author -> codex reviewer' --task-kind review --task-class judgement --change-class code --brief <BRIEF>
```

For a Claude `agent` reviewer the hub fills `<REPO>` (a checkout holding the head commit) and `<BRIEF>` (the brief
file). For a Codex `agent` reviewer it prints `--sandbox workspace-write` and `--cwd` pointing to the stage's
`coordinator/work` under the hub home. Fill `--target-repo <REPO>` with the checkout holding the head commit.
Without a stage, replace `<HUB_WORK>` with a directory under the hub home.
Create that directory before spawning, and put the absolute repository path, base and head in the brief for reading.
The reviewer receives only its cwd as a writable root; wider explicit roots are refused, and temporary-directory
writes are excluded. Home configuration and other agents' inboxes stay read-only. Keep the repository outside the
hub home and the chosen cwd; do not add it to writable roots. The sandbox then lets
Codex write its report and journal, while repository writes are denied. `read-only` cannot write either; spawning a
Codex review role/tag with that policy emits one warning. Claude's review brief prohibits repository edits; it does
not acquire a Codex sandbox through this command. In both cases run the line with **no `--worktree`**: a reviewer
reads the existing checkout. With `--stage S` (else `$HUB_STAGE`) the line
carries `--stage S`, so the reviewer joins that stage whatever the shell's `HUB_STAGE` is. `agent spawn` refuses a role whose agent still
runs, so a second review at the same time takes another `--role`. For a `skill` reviewer the hub loads the skill and
gives it the four inputs of the contract.

`--author` names who wrote the change, so the reviewer is chosen by that and not by the engine of the hub that runs
the command (see [the author](#the-author-of-the-change)). `--all` judges every entry and prints why each one passed or not (check exit code, `until` passed, class mismatch,
invalid), with the output of each `check`. `--json` prints the same as JSON (`chosen`, `start`, `entries`,
`invalid`). Exit 0 with a choice, 1 when none is available, 2 on a usage error. Nothing is written. `--second` asks for
a [second opinion](#a-second-opinion) instead.

## The author of the change

A reviewer must come from who *wrote* the change, and the hub's host says nothing about that: a Claude hub reviews
Codex-written changes and the other way round. So `hub reviewer` takes the author as an argument:

| `--author` | The author is |
|---|---|
| `claude`, `codex` | that engine, model unknown |
| `claude/opus`, `codex/gpt-6.1-sol` | that engine and model (the model: letters, digits and `. _ : @ [ ] / -`) |
| a role, e.g. `fix-parser` | the agent of that role in `--stage` (else `$HUB_STAGE`): its `engine` (absent means Claude) and its `resolved_model`, else `model`, from `agents/<role>/meta.json` |

An author that is none of these (an unknown engine, a role with no `meta.json`, a role and no stage) is a usage error,
exit 2: a mistyped author must not quietly turn into the host. The output names the author and where it came from
(`author: codex/gpt-6.1-sol (role fix-parser)`); `--json` has `author` (`engine`, `model`, `source`).

**Without `--author`** the author is unknown. `hub reviewer` assumes the host engine wrote the change, says so on
stderr (`author unknown: assuming the host engine (claude) …`) and prints `author: unknown, host engine … assumed`;
`--json` has `author: null` and `assumed_author_engine`. A hub that knows the author always passes it.

**For check authors.** Every `check` runs with two more environment variables:

| Variable | Value |
|---|---|
| `AGENT_HUB_REVIEW_AUTHOR_ENGINE` | `claude` or `codex` |
| `AGENT_HUB_REVIEW_AUTHOR_MODEL` | the author's model, empty when `--author` gave only an engine |

Without `--author` both are *removed* from the check's environment, even if the caller's shell has them: absent means
"unknown", and a check then falls back to its own guess (the host engine, `engines.selected()`). A check that rules an
entry in or out by the author's engine — "a Claude reviewer only for a Codex author" — reads the variable instead of
guessing the host. The variables are also the place for the rule above ("a different model from the author").

**The built-in default** (no valid list) follows the author as well: for a Codex author it is a Claude reviewer
(`opus`), for a Claude author a Codex reviewer when the CLI is installed (`CODEX_BIN`) and the configured model is
usable. A family such as the default `astra` must be listed in the catalog. A full ID can be used without a catalog.
If the availability check fails, the built-in default uses Claude and prints the reason. Without `--author` the
host engine supplies the initial choice, with the same availability checks for Codex.

**A check should be forgiving about missing limit data.** Limits choose the engine for a launch; they rule an engine out
only when it is practically exhausted. A check that sees no observation, or one too old to trust, should report the
engine as available (exit 0) and refuse only on a known window above the threshold — otherwise a hub that has no recent
data of the other engine silently falls back to a reviewer of the author's own engine.

## Change classes

The class says how much review a change deserves; the hub decides it before asking for a reviewer. Three are
recommended; the names are free (`--for` and `for` just compare strings), so a team can add its own.

| Class | The change | Review |
|---|---|---|
| `docs` | Documentation only, or tooling and configuration whose own positive and negative controls were run and are shown in the PR | None by a model: CI and the author's controls are the check. |
| `code` | Any other change to code | One review. |
| `risky` | Money, migrations, production, permissions | One review by default, with its brief narrowed to that risk ("Look hardest at" in the template). The hub **may** add one [second opinion](#a-second-opinion) from a different vendor when a miss would be costly and that reviewer's quota allows: its decision, never a default and never required. |

*Why:* a review costs a full read of the diff and its context, and a second reviewer of the same vendor on the same
risk mostly finds the same thing twice, so one review is the default; a narrower brief gets more out of one reader than
a second reader gets out of a wide one. A reader from another vendor is a different case. In a trial on two real merge
requests (October 2026; one small, one large and risky) Google's Gemini 4 Argon and a Codex reviewer found about as many
real defects, and mostly different ones: each missed what the other found, and neither reported a defect that was not
there. That is worth a second read when a miss is expensive, and not worth one on every change, because such a reviewer
has its own quota (one Argon review in October 2026 took 6–13 % of a Pro week's Argon quota). When the author cannot
tell whether a change needs a review at all, it reviews and says why in the PR.

## A second opinion

```
hub reviewer --second [--for CLASS] [--author ROLE|ENGINE[/MODEL]] [--stage STAGE] [--json] [--all]
```

It chooses the primary reviewer exactly as the plain walk does, then walks the list again, skips that entry and returns
the first other available one, in list order: an entry marked `"second": true` and an ordinary entry alike. The output
names it (`reviewer: gemini (skill delamain:agy-review) — second opinion, the primary is skill-a`) and prints its start
line as a plain choice does. `--json` adds `"second": true` and `"primary"` (the primary's name, or null when no ordinary
entry is available; a second entry is then still returned if one is). Exit 1 means only that there is no second opinion
(no other entry is available): the primary review stands, and the hub goes on without one.

An entry with `"second": true` is skipped by a plain `hub reviewer`, so listing a costly reviewer that way keeps it out of
the default choice. The second opinion is optional and the hub's own call: no class requires it, and at most one is added.
Start it beside the primary review (an `agent` entry with its own role, a skill with its own run), and verify its findings
against the code like the primary's. The agent start line marks second opinions with `--secondary-review`;
when importing a skill review with `agent outcome`, include `"primary": false` in its data for a second opinion.
For a task with several artifacts, pass `--review-artifact ID` or import the same ID in `data.artifact_id` so
retro can identify the first primary report for each artifact.

## The reviewer is a different model from the author

Recommended rule: whoever wrote a change does not review it — `--author` is how `hub reviewer` knows who that was — and a reviewer from the same model family as the author
tends to read the code the way it was written. Pick `AGENT_HUB_REVIEW_MODEL` (and the `model` of `agent` entries)
different from the model your executors write with, or list a reviewer skill that runs another vendor's model.
*Why:* a weaker or identical reader returns a confident summary of the diff, which reads like agreement.

For Sol-authored work, prefer Claude Opus/Fable at high when its quota permits, then Codex Astra at high. Do not
substitute an older Sol merely to change the model id. Reviewer engines are independent of the implementation
engine. Put limited reviewers first with a trusted `check`, followed by the fallback; the built-in Codex agent
reviewer defaults to `astra`. `AGENT_HUB_REVIEW_MODEL` and explicit entries can supply a family or a full ID. The
reviewer output shows the resolved ID and the start command keeps the family so spawn can read the current catalog.
An unresolved family makes the entry unavailable. A stale full ID stays usable and prints the same warning as spawn.
See [Codex model selection](codex.md#spawn-message-and-resume).

## The brief

The hub writes the brief and launches the reviewer; the author of the change does neither.

`${CLAUDE_PLUGIN_ROOT}/templates/brief-review.md` is a self-contained review brief: what changed and why, the diff
(`git diff <base sha>..<head sha>`), where to look hardest, read-only, findings ranked high / medium / low with
`file:line`, a concrete failing scenario and a one-sentence fix, a verdict (`merge`, `merge after fixes`, `changes
requested`), and "say if you ran the tests". A read-only reviewer (a Codex `read-only` sandbox cannot write files or
create temp dirs) returns the review as its final answer and the caller saves it; the brief carries the author's test
commands with their exit codes and tells the reviewer not to rerun them unless a finding needs it. Its *Round N* section is for the next rounds: paste the previous round's
findings verbatim and limit the scope to the fix commits. At most three rounds per artifact (the hub skill's rule 5).

## The skill reviewer contract

A reviewer skill is any skill that follows this contract; the hub knows nothing else about it.

- **Input**, given by the hub when it loads the skill: the path of the brief file, the repository directory (a checkout
  that has the head commit), the base sha and the head ref.
- **It may run detached** — a CLI started in the background, a cloud session, a queue. It then says how the hub should
  wait for it (typically a file to watch with `jwait --file`, or a `Monitor`), and the hub waits the way its skill
  says: one waiter, no polling loop.
- **Output**: the review in a file, and the file's path in its final message (a reviewer that cannot write returns the
  review as its final answer, and the caller saves it). The format is the brief's: findings ranked, each with
  `file:line`, a scenario and a fix, then a verdict line.
- **The hub verifies each finding against the code before acting on it.** A review is a colleague's opinion: the hub
  confirms the cited line says what the finding claims, reproduces the scenario or reads it through, and only then
  hands the author a fix list — dropping what does not hold.
- It does not edit, commit or push. It may run the tests.

### Writing one

A reviewer skill is a `SKILL.md` that turns the four inputs into a call to whatever does the review. Skeleton:

```markdown
---
name: my-review-skill
description: Review a branch with <tool>. Use when the hub asks for a reviewer — it gives you a brief file, a
  repository, a base sha and a head ref.
---

Inputs: BRIEF (a file), REPO (a directory), BASE (a sha), HEAD (a ref).

1. Check the tool is usable: `my-review-quota --ok` (exit 0). If not, say so and stop — the hub picks the next reviewer.
2. Run it detached, read-only, in REPO, with BRIEF as its prompt and `git diff BASE..HEAD` as the change, writing the
   review to a file under the stage's `coordinator/work/` directory (`review-<head>.md`).
3. Say, in one message: the path of the review file, and how to know it is finished (the last line of the file is
   `VERDICT: …`).
```

Then list it: `{"name": "my-review-skill", "kind": "skill", "skill": "my-review-skill", "check": "my-review-quota --ok"}`
— the `check` lets `hub reviewer` skip it before anyone loads the skill when the quota is gone.

## The bundled Antigravity reviewer (`agy-review`)

The plugin ships a reviewer skill, `delamain:agy-review`, and the tool behind it, `bin/agy-review`: a read-only review by
a Google Gemini model through the Antigravity CLI (`agy`), by default Gemini 4 Neon (High). It is a third vendor beside
Claude and Codex, plugged in as a reviewer skill; it is not an `agent spawn` engine. Verified on macOS with a Google AI
Pro account: the permission list below with agy 1.4.0; the model check, the quota panel and a trivial headless run with
agy 1.5.21. **Linux is untested**: the review HOME links the macOS keychain (`~/Library`) and the tool guesses nothing
about another layout.

List it in the hub home's `config.json` (an entry with a `check` is never taken from a repository's config):

```json
{"AGENT_HUB_REVIEWERS": [
  {"name": "gemini", "kind": "skill", "skill": "delamain:agy-review", "second": true,
   "for": ["code", "risky"], "check": "agy-review check"},
  {"name": "agent", "kind": "agent"}]}
```

- `skill` is `plugin:skill`; the plugin is `delamain`. With `"second": true` a plain `hub reviewer` never picks it; ask for
  it with [`hub reviewer --second`](#a-second-opinion), at the hub's discretion. Drop `second` and list it ahead of the
  others only if you want it to be the primary reviewer.
- `check` runs in the hub's environment, so `agy-review` must be on that `PATH`: the plugin's `bin/` is, in Claude Code.
  Where it is not (a Codex hub, a plain terminal), `hub reviewer --all` shows `check exited 127`; write the absolute path
  of the plugin copy's `bin/agy-review` instead. Exit 0 means `agy` is on `PATH` (or `AGENT_HUB_AGY_BIN` names it), the
  model is in `agy models`, and the weekly quota of the model's group is not *known* to be below 20 %. A model list or a
  quota that cannot be read counts as available, and the output says which one was not verified. The list is read on
  every check; the quota reading is cached for 10 minutes in `<hub home>/agy-limits.json`. The two take a few seconds
  and are capped together at 6.5 s, inside the 10 s check timeout.

**The model** is `--model`, else `AGENT_HUB_AGY_REVIEW_MODEL`, else `gemini-4-neon-high`. agy's catalog changes (the
former default, Gemini 4 Argon, is no longer a model of its own), and a headless `agy` refuses an unknown id only when
the review has been started in the background. So `run` (with `--dry-run` too) and `check` first look the id up in
`agy models`. For an id that is not listed, `run` refuses (exit 3) before it creates anything and `check` exits 1; the
message names the model and lists the gemini ids that are there. `agy models` that fails, does not answer in time or
prints no id (no network, not signed in) is *unknown*, not a refusal.

**The quota.** agy's `/usage` panel has two groups, each with a weekly and a 5-hour bar: Gemini (every `gemini-*` model)
and Claude + GPT (`claude-*`, `gpt-*`). The floor applies to the weekly bar of the group that serves the selected model;
for a model of another family the quota is unknown. An older panel had a third group, for the standalone Argon: where it
is drawn, a `gemini-4-argon-*` model is judged by that bar (`gemini-pro-orchestrator-argon` stays in the Gemini group). A
panel cut off by the time limit counts for the answer it was read for and is not cached; if it stops before the Argon
heading, a standalone `gemini-4-argon-*` model's quota is unknown, because the cut panel may be the older one. `check`
and `run` read the panel again when a cached reading lacks the figure of the selected model's group;
`limits --json --max-age` returns a fresh cache as it is, so that figure can be `null` there.

`agy-review run --cwd <checkout> --brief <file> [--model M] [--name N] [--add-dir D]... [--min-left PCT] [--stage S]`
starts the review detached and prints `run: <dir>` (`<hub home>/agy-runs/<name>-<time>`), `model: <id>` and, once the
worker has installed its signal handlers and published its pid, `pid: <n>` (a SIGTERM to it stops agy and still ends in an `rc`). The directory
holds `brief.md` (the brief plus a read-only footer), `out-N.json` (agy's answer per attempt), `final.md` (the review),
`usage.json` (summed tokens, duration, attempts, conversation id, denied actions), `stderr.log`, `meta`, `pid` and `rc`,
written last. `rc`: `0` the review is in `final.md`; `2` agy finished without an answer even after two resumes; any other
value is agy's own exit code. The hub waits with one `jwait --file <dir>/rc`. With a stage the run journals a start line
and `REVIEWED <dir>/final.md — rc 0` (`EXIT agy-review …` when there is no review). `run` refuses with exit 3 when `agy`,
the checkout or the brief is missing, when the model is not in `agy models`, or when the weekly quota of its group is
known to be below `--min-left` (default 20 %). `agy-review limits [--json]` prints both groups; the JSON also has
`review_model` and `review_weekly_remaining`, the weekly figure of that model's group. `agy-review run --dry-run`
prepares everything and starts no review (it still reads the model list and the quota).

| Setting (environment or the hub home's `config.json`; never a repository's) | Default | Meaning |
|---|---|---|
| `AGENT_HUB_AGY_BIN` | `agy` on `PATH` | The agy executable. A relative path (`./tools/agy`) is resolved once, against the directory you run from, and stored absolute: agy is later started from the home directory and from the checkout. |
| `AGENT_HUB_AGY_REVIEW_MODEL` | `gemini-4-neon-high` | The model id passed to `agy --model`; `--model` wins. It must be one that `agy models` lists. |
| `AGENT_HUB_AGY_REVIEW_MIN_LEFT` | `20` | Percent of the weekly quota of the model's group below which `run` refuses and `check` fails. |

**Read-only.** The review runs under its own HOME, `<hub home>/agy-review-home`, which links only the sign-in files of
`~/.gemini` and `~/Library`. Its `settings.json` is rewritten on every run: only commands that cannot start another
program are allowed (`git diff/log/show/blame/status/ls-files/ls-tree/rev-parse/cat-file`, `grep`, `ls`, `cat`, `head`,
`tail`, `wc`, `cut`, `tr`, `nl`, `uniq`, `diff`, `jq`, `file`, `stat`, `du`, `tree`, …). Writes, the web, MCP, shells,
interpreters, build and test runners, network and database clients are denied, and so, explicitly, is everything that can
launch a program: `awk`, `find`, `sed`, `rg`, `sort`, `xargs`, `git grep`, pagers and editors, and git's `-c`, `difftool`,
`submodule`, `remote` and the like. A deny rule beats an allow rule, and a denied call is refused to the model while the
run goes on. `agy` runs with `--sandbox`, which stops shell writes (also inside the checkout) but **not the network**, so
it is this list, not the sandbox, that keeps a prompt injection in the reviewed repository from starting a program that
sends files out. For the same reason `printf` and the builtins that assign, export or alias anything are denied (`printf
-v PATH …` would swap the program the next `cat` runs), agy gets a fixed `PATH` of absolute directories outside the
checkout and the extra dirs, and git has implicit bare repositories off (`safe.bareRepository = explicit`, in the review
HOME's `.gitconfig` and in the environment), so a tracked directory with a bare-repository layout cannot name a diff
handler. That setting exists from git 2.38: `run` refuses (exit 3) when the git on that `PATH` is older or its version
cannot be read. What is left: `git diff/log/show` run an external diff or textconv driver that the checkout's own
`.git/config` names, and repository content cannot set that. The reviewer searches with `grep -rn` and reads ranges with
`cat`/`head`/`tail` or agy's file-view tool. The tool never
passes `--dangerously-skip-permissions`: with it the file tool writes outside the checkout even under `--sandbox`. The
owner's own `~/.gemini/antigravity-cli/settings.json` is never read or written. A headless `agy` ends its run without an
answer when the model calls a command that is neither allowed nor denied; the tool then resumes the same conversation, at
most twice (a real review needed one or two resumes).

**Cost.** Measured with Gemini 4 Argon, October 2026 (agy no longer offers it as a model of its own): one review of a
real change took 6–12 minutes and 6–13 % of a Pro week's Argon quota, so roughly eight to fifteen reviews a week. The
current default, `gemini-4-neon-high` (measured 2026-12-01, two reviews, one run each): 1.7–2.4 % of the Gemini weekly
quota and 7–8 % of the 5-hour window per review, 7–8.5 minutes; Neon, Carbon and Hydrogen share that group. Keep it a
second opinion for changes where a miss is expensive, not a review of every change.

### Gemini models as reviewers

Measured on two real merge requests with 14 known defects between them, one run per merge request (Neon and Hydrogen
2026-12-01, Carbon 2026-12-09). Cost is at list prices from a price aggregator, not a bill.

| Model | Known defects found, of 14 | Cost per review | Gemini quota per review: week, 5-hour window |
|---|---|---|---|
| Gemini 4 Carbon, medium | 11 | ~$4.7 | ~10 %, ~38 % |
| Gemini 4 Neon, high (default) | 10.5 | ~$2.5 | 1.7–2.4 %, 7–8 % |
| Gemini 4 Carbon, low | 10 | ~$4.5 | 8–14 %, 28–59 % |
| Gemini 4 Hydrogen, high | 8.5 | ~$1.25 | ~1 %, not recorded here |

**Carbon works in agy but is not recommended as a reviewer**: at medium it found half a defect more than Neon High for
about twice the price and four to five times the quota, which leaves room for two reviews per 5-hour window. Low effort
is not cheaper: on the larger merge request it took 14 % of the week and 59 % of the window. Neon High stays the default.

The full bench, including Codex and Claude reviewers and a worker trial, is in
[Gemini 4 in Delamain (December 2026)](benchmarks/2026-12-gemini/README.md).

## Structured outcome evidence

Reviewer start lines pass `--task-kind review --task-class judgement` and record a valid `--for` identifier as
`--change-class`. Omission records `unknown`. An invalid identifier also records `unknown` and emits a warning.
A role-based `--author` links its `task_id` via `--review-target-task-id`. An engine-only author stays
unlinked. Fill the reviewed head and target in [the brief](../templates/brief-review.md); optionally pass
`--review-head SHA` for an expected-head check. Immediately before VERDICT in both full report and final answer:

```text
REVIEW_OUTCOME: {"schema_version":1,"target_task_id":"<UUID>","head":"<SHA>","round":1,"findings":{"high":0,"medium":1,"low":0},"finding_ids":[{"id":"F1","severity":"medium"}]}
VERDICT: merge after fixes
```

Use null for an unlinked target. IDs must be distinct; severity counts must match their entries, and the copies must
agree. Rechecks retain IDs; new defects get new IDs. Missing/malformed evidence stays null with diagnostics.
V1 records reviewer-reported findings; per-finding hub adjudication is optional. Retro PR 2 labels absent adjudication
"reported, not adjudicated". A rejecting verdict does not mean the reviewer failed its task. Full schema and hub
imports: [task outcomes](reference.md#task-outcomes).
