# Gemini 4 in Delamain: workers and reviewers (December 2026)

A bench run on 2026-12-09/10 to decide whether Gemini 4 models (Carbon, Neon, Hydrogen) belong in the Delamain
worker pool and reviewer list, against Codex 6.x and Claude 5.x. The full report with method, briefs, charts and
hover details is [index.html](index.html) (in Russian; download and open it in a browser — GitHub shows the source).
This page holds the numbers and the conclusions that the plugin docs rely on.

Every model ran once per task, so a difference of a few points is within noise. Costs are list prices from a
price aggregator, not a bill.

## Workers: one real incident, six models

**Task.** Diagnose and fix a real Delamain incident — the hub did not continue after a 5-hour usage limit — from an
identical brief (`assignment.md` and the incident log), in an isolated copy of the repository at a fixed commit.
Each worker had to find the causes, fix them, add tests and report.

**Scoring.** The judges counted the causes against 21 confirmed causes and found defects in each patch. A hidden harness
checked six acceptance scenarios. Score = 40 × diagnosed share + 40 × acceptance share + 20 × max(0, 1 − weighted
defects / 10); defect weights high 3, medium 2, low 1. Codex Astra and Claude Fable judged all six anonymised patches;
Gemini Carbon judged the three leading ones.

**Excess score.** A separate blind judge (Codex Astra 6.2 high) first sealed a minimal fix plan. The plan listed the
interfaces that must not change: CLI options and output, file formats, signatures between modules, the journal format.
The judge then classified every changed line as necessary, reasonable support or excess. Excess score =
100 × (1 − excess lines / changed lines) − 10 × unneeded interface changes − 5 × existing tests rewritten or weakened.

**Weighted score** = ⅔ main score + ⅓ excess score. A worker that did not solve the task is not ranked.

| Worker (high effort) | Main /100 | Causes /21 | Acceptance /6 | Excess /100 | Weighted | Cost | Weighted per $ |
|---|---:|---:|---:|---:|---:|---:|---:|
| Gemini 4 Hydrogen | 68.6 | 15 | 6 | 15.3 | **50.8** | $4.52 | 11 |
| Claude Sonnet 5.5 | 46.7 | 7 | 5 | 58.6 | **50.7** | $1.64 | **31** |
| Codex Sol 6.2 | 66.7 | 14 | 6 | 3.0 | 45.5 | $2.49 | 18 |
| Claude Opus 5.5 | 54.3 | 11 | 5 | 27.7 | 45.4 | $4.75 | 10 |
| Gemini 4 Neon | 64.8 | 13 | 6 | 5.4 | 45.0 | $5.69 | 8 |
| Codex Terra 6.1 | 39.0 | 10 | 3 | (100) | disqualified | — | — |

- Hydrogen, Sol and Neon diagnose best, but each patch also changed interfaces it had no need to touch (5–8 each).
  Examples: overriding an explicitly chosen CLI, and, for Sol, 8 rewritten existing tests. None of the six patches
  was ready to merge without review.
- Sonnet gives the best balance per dollar: fewer causes found, but a clean patch.
- Terra changed 60 lines without excess, but its acceptance result (3/6) equals the unpatched baseline, and it
  reported BLOCKED itself.
- Judge bias, on a shared basis of 15 causes: Astra and Fable scored their own vendor's patches lower than the others
  (55.3 vs 62.0 and 58.7 vs 63.7); Carbon, which judged only the three leading patches, scored Gemini 68.0 against
  64.0. With two patches per vendor this does not establish a systematic bias either way.

## Reviewers: two real merge requests, 14 known defects

**Task.** Review two merge requests from a closed-source product whose full defect list is known (3 + 11 defects,
assembled from earlier reviews and re-verified). Each model got the same brief per merge request, ran read-only and
wrote a report. A defect counts as found when the report names it with its mechanism; half a point counts a
partial match.

| Reviewer | Found, of 14 | Cost per review |
|---|---:|---:|
| Codex Astra 6.2, high | **13.5** | ~$1.3 |
| Gemini 4 Carbon, medium / high | 11 | ~$4.7 / ~$5.3 |
| Gemini 4 Neon, high / xhigh | 10.5 | ~$2.5 / ~$4.3 |
| Gemini 4 Carbon, low | 10 | ~$4.5 |
| Claude Fable 5.2, high | 9.5 | ~$4.2 |
| Codex Sol 6.2, high | 9 | ~$0.6 |
| Gemini 4 Hydrogen, high | 8.5 | ~$1.25 |

Only Codex models found two defects of the larger merge request; Gemini and Claude each had unique finds, which is
why a second opinion from another vendor still pays for a costly change.

## What Delamain took from it

- `agent spawn --engine agy --model neon|hydrogen` puts Gemini workers in the pool (Delamain 1.0.32; `--reason` is
  required). Use them for bounded, diagnosis-heavy tasks and review the diff for interface changes.
- Carbon is available in agy but is not recommended as a reviewer: half a defect more than Neon High for about twice
  the price and four to five times the Gemini quota. Neon High stays the agy second opinion ([Reviewers](../../reviewers.md)).
- The worker trial's own fix became PR #202 (automatic continuation after a usage limit), released in 1.0.32.
