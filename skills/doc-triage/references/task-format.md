# Task Output Format

One contract, three transports. The runner (`autorun-queue.sh`) parses the
frontmatter and the `.agent/` policy files; the agent reads the body; the human
reads `.agent/PLAN-SUMMARY.md` and `.agent/DECISIONS.md` at gate 1, and the
release PR of each milestone at gate 2. In local mode the runner mirrors the
queue on GitHub (milestones, epic issues, ticket sub-issues, one PR per ticket):
the files stay the source of truth.

## Frontmatter contract (all modes)

```
---
id: p1-03                 # stable, short, unique across the whole queue
title: One line, verb-first
risk: auto|review|owner
wave: 1                   # the slice it belongs to (default 1)
deps: p1-00, p1-01        # ids; empty if none
touches: src/api/offers/**, messages/fr.json   # (optional) the files it will change
gate: npm test && ./scripts/check-ratchet.sh
decisions: D-01, D-04     # ledger entries this task depends on (optional)
verify: POST /api/offers without billing address → 201, listed by GET /api/offers   # (optional)
sensitive: money, security   # (optional) money|security|data|privacy|legal|…
skeptics: 3               # (optional) explicit count, 1–5
epic: E2                  # (optional) its epic in .agent/EPICS.md → parent issue on GitHub
covers: FR-4, FR-7        # (optional) requirement ids from the PRD it satisfies
ref: docs/specs/x/prototype/app/invoices.html   # (optional) the prototype page / source section it realises
model: best               # (optional) best | a model name — default: automatic
---
```

Rules:

- `gate` is ONE shell line, exit 0 = proven. Compose with `&&`. It must
  already exist in the repo — verified during triage, never invented — or be
  created by an earlier task in the queue. Every runnable task (`auto`,
  `review`) has one; the preflight refuses the queue otherwise.
- `deps` are ids, not titles. The runner builds a graph: it refuses cycles,
  unknown ids, deps on a later wave, and any runnable task that depends on an
  `owner` task (owner work happens after gate 2; nothing may wait for it).
  Tasks whose deps are done run in parallel, each in its own git worktree,
  longest dependency chain first.
- `touches` lists the paths the task is expected to change, comma-separated.
  Two tasks whose paths overlap never run at the same time; without the field,
  nothing holds a task back. Everything from the first `*`, `?` or `{` is
  dropped back to its folder, so `src/*.ts` means all of `src`: name precise
  files or folders. Think of the shared files parallel tasks collide on —
  translations, route tables, schema, shared types. It only schedules: use
  `deps` when one task needs the other's result, and it does not limit what the
  developer may edit. No spaces inside a path.
- `wave` groups tasks into slices. A wave starts when the previous one has
  passed its integration gate; deps may only point at the same or an earlier
  wave.
- `decisions` lists the ledger entries whose answer the task needs. The runner
  injects each row's current status into the task's prompt at launch:
  answered → binding; open/deferred → implement parametrically, mark
  `INDICATIVE(<id>)`, keep going.
- `verify` is one line: an action and its observable outcome. For any task
  that changes behavior a user or caller can observe. After the gate and the
  skeptics, a fresh agent runs the `verify` skill to demonstrate it end to
  end; FAIL sends the work back for a fix round. It is not a gate and does not
  replace one.
- `sensitive` names the dimensions where a mistake is expensive. Each tag is a
  skeptic lens; the task gets `skeptics_sensitive` skeptics (GATES.md, default
  3) unless `skeptics:` says otherwise. Use it for every task that computes
  money, touches authn/authz or tenancy, migrates or deletes data, handles
  personal data, or produces legally meaningful text.
- `risk` follows references/readiness-rubric.md §"Risk class decision table".
- `epic` groups tickets for humans: the GitHub mirror makes the epic a parent
  issue and the ticket its sub-issue, and closes the epic when its last ticket
  merges. It never affects scheduling — `deps` does.
- `covers` makes the plan traceable: every FR-n of the PRD is covered by a
  ticket or by a planned wave's source column, and `agent preflight` warns
  about the orphans. The ticket body still quotes the acceptance criteria it
  must meet.
- `ref` points at what the owner gave for this ticket: a prototype page
  (`<file>.html`, optionally `#anchor`), or a section of a source document.
  Comma-separate several. The developer reproduces it (structure, fields,
  labels, actions, states — never its fake data), the reviewer treats an
  unexplained difference as Blocking, and QA compares the running result with
  it. Give every ticket that builds or changes a screen a `ref:` when a
  prototype exists, and a `verify:`. The path must exist in the repo —
  `agent preflight` warns otherwise.

- `model` is rarely needed: `risk: review` and `sensitive:` tickets already
  get the best model (developer, reviewers, QA), and any ticket moves to it
  on its second attempt or fix round. Set `model: best` on a routine-looking
  ticket that is genuinely hard (tricky algorithm, subtle concurrency, a
  delicate refactor of shared code).

## Body template

```markdown
## Goal
What done looks like, in the agent's terms. 2–5 lines. Include the WHY in one
sentence — agents make better micro-decisions when they know the intent.

## Context
Repo facts the agent needs and could not cheaply discover: real paths, the
pattern to imitate (point at an exemplar file), auto-resolved facts and
answered decisions that bind this task. If CONTEXT.md defines relevant terms,
name them.

## Decisions
For each id in `decisions:`, one line: what it governs in THIS task and where
the parameter should live (`src/billing/config.ts: VAT_ROUNDING`). The runner
supplies the current answer or the default; the body says where it plugs in.

## Rules
The task-specific discipline. E.g. TDD: one failing test → minimal code to
pass → refactor → repeat; never write tests in bulk against imagined behavior.
E.g. ratchet: the error count may never rise; never trade it for `as any` /
`@ts-ignore` / config loosening. (The owner records the baseline once with
`check-ratchet.sh --init` in the main checkout; put `--tighten` in
`integration_test:`, never in a ticket gate.)

## Steps
- [ ] Numbered, checkable, each independently committable if possible.

## Done when
Restate the gate in words + anything the gate can't check (the agent should
self-verify these and record them in .agent/PROGRESS.md).

## NEVER
The load-bearing list. Copy faithfully from the triage session; do not
soften. Standard floor for every task:
- git push, force-push, rebase, reset --hard, filter-repo
- rm (delete tracked files with `git rm`, and only the files this task is about)
- anything touching prod, live DB, deploys, secrets, .env*
- editing generated files (name them)
- editing .agent/DECISIONS.md, .agent/GATES.md or the task's own queue file
Plus task-specific NEVERs from the triage.

If any step seems to require a NEVER item, the task is mis-specified:
write the blocker to .agent/PROGRESS.md and stop. Do not improvise around it.
```

A missing business rule is NOT a reason to stop: see "Indicative output".

## Indicative output — unanswered decisions

A task whose decision is open or deferred still runs to completion:

- the rule lives in **one named parameter** (config value, constant,
  strategy) defaulting to the ledger's recommended default — so the owner's
  answer is a one-line change, not a rewrite;
- every site that depends on it carries `INDICATIVE(<id>): <assumption>` in a
  comment, and the tests pinning the default say `(indicative, <id>)`;
- nothing presents the default as decided (docs, UI copy, commit message).

A rule the agent discovers that no row covers: same treatment with
`INDICATIVE(NEW)`, plus one line in its PROGRESS entry —

```
DECISION-NEEDED: <question> | <options> | <recommended default>
```

— which the orchestrator turns into a `deferred` ledger entry (`D-<task>-<n>`)
when it integrates the task. The release PRs list every deferred row and every
`INDICATIVE(` marker (`git grep -n 'INDICATIVE('`). Skeptics treat a rule that
is neither answered nor marked as a Blocking finding.

## `.agent/DECISIONS.md` — the ledger

Template: `assets/DECISIONS.md` (how to answer), then **one section per
decision**, appended at the end — made to be answered by hand:

```
## D-01 — VAT rounding: per line or per invoice total?

- a) per line
- b) per invoice total

Recommended: b — why, in one line
Impact: p3-12, p3-14: invoice totals, PDF

Answer:
Status: open
```

- **id** — `D-01`…; chain mode uses `D-w<N>-<k>`; the runner `D-<task>-<k>`.
- **question** — in the heading, answerable on its own.
- **options** — exhaustive, one `- a) …` bullet each.
- **Recommended** — the option applied if nobody answers, and why.
- **Impact** — the tasks and behavior it changes.
- **Answer** — the owner's only line: a letter, a letter plus details, their
  own words, `ok` (= recommended) or `later`. Agents never write here.
- **Status** — `open` | `answered` | `deferred`, maintained by the tools: a
  written answer counts as `answered`; `agent approve` defers what is empty.

The old one-table format (`| id | question | … |`) is still read, and
converted to sections the first time a tool writes the ledger.

## `.agent/GATES.md` — the gate policy

Template: `assets/GATES.md`. YAML-ish frontmatter (one `key: value` per line,
comments on their own lines) followed by prose. Keys the runner reads:

| key | meaning |
|---|---|
| `decision_gate` | `pending` until `agent approve` stamps `approved <date> by <name>` |
| `integration_build` / `integration_test` / `integration_smoke` | the cross-wave integration gate, run on the integrated head at the end of every wave and by `agent finish`. Smoke exercises the vertical slice end to end |
| `worktree_setup` | dependency install for a fresh worktree; empty = lockfile autodetect; `none` = nothing |
| `pr_mode` | `ticket` (default: one PR per ticket into the integration branch, reviewed by the agents and merged by the loop, + one release PR per milestone into the trunk) / `release` (release PRs only) / `off`. Old names: `stacked` = `ticket`, `final` = `release` |
| `tracker` | `auto` (default: mirror the local queue on GitHub when the remote is GitHub and `gh` is authenticated) / `github` / `off` |
| `auto_merge` | `on` = `gh pr merge --auto` on each release PR (still waits for required review and checks) |
| `plan` / `spec_dir` / `adr_dir` | written by `agent plan`: the plan's name (milestone titles), its spec folder, its ADR folder |
| `auto_chain` | `on` = triage the next planned wave unattended once a wave verifies |
| `slice_review` | `on-failure` (escalate only when a wave cannot verify) / `after-slice` (also pause once, after the vertical slice verifies) |
| `skeptics_default` / `skeptics_review` / `skeptics_sensitive` | skeptic counts |
| `trunk` | release PR base; empty = `origin/HEAD`, else main/master |

Each key can be overridden for one run by the matching env var
(`PR_MODE`, `TRACKER`, `AUTO_MERGE`, `AUTO_CHAIN`, `SLICE_REVIEW`, `SKEPTICS_*`).

## `.agent/WAVES.md` — the wave plan

Template: `assets/WAVES.md`. One table, `| wave | slice | source | status |`,
status `planned` → `queued` → `verified` (or `escalated`). Wave 1 is the
vertical slice; each later row names the document section it will consume.
Keep any legend out of table syntax: the runner counts `planned` rows.
Each wave is a milestone: on GitHub it is named `<plan> · M<wave> — <slice>`,
and closes when the wave verifies and its release PR opens.

## `.agent/EPICS.md` — the epics

Template: `assets/EPICS.md`. One table, `| epic | title | wave | covers |`:
the epic id tickets cite in `epic:`, a title, the first wave that touches it,
and the requirement ids it groups. Chain mode appends the epics a new wave
introduces.

## Mode selection — part of the batch

The transport is asked in the Phase 2 batch, with a recommendation ("team +
GitLab remote → gitlab mode?"); the choice is the owner's. Verify the CLI is
authenticated before emitting into it; a half-emitted queue in a broken mode is
worse than no queue.

The frontmatter contract is IDENTICAL in all three modes — only the transport
changes. In issue modes the full frontmatter block stays at the TOP of the
issue body; the runner parses it from there. `.agent/GATES.md`,
`.agent/DECISIONS.md`, `.agent/WAVES.md` and `.agent/PLAN-SUMMARY.md` are files in
every mode.

## local

Files: `.agent/queue/NNN-slug.md` (or `.agent/queue/wave-N/NNN-slug.md`), NNN in
dependency-respecting order (gaps of 10 so insertions don't renumber). State
lives in `.agent/run/state/<id>`. Prefer when: solo, no remote,
experimentation, or the team tracker must stay clean.

## github

Requires `gh` authenticated (`gh auth status`). Emit each task as:

```bash
gh issue create \
  --title "[<id>] <title>" \
  --label "agent-<risk>" \
  --body-file <tmpfile-with-frontmatter-and-body>
```

- Labels `agent-auto`, `agent-review`, `agent-owner`, `agent-parked` must
  exist; create missing ones once (`gh label create agent-auto --color 0E8A16`).
- deps reference ids; additionally write "Blocked by #<number>" in the body so
  humans see the chain in the UI.
- Runner behavior: runs open `agent-auto` and `agent-review` issues with the
  same graph/state logic; on integration it comments (with the ticket PR
  link) and closes the issue; on parking it adds `agent-parked` + a log-tail
  comment. Waves added by chain mode are published as issues by the runner.

## gitlab

Requires `glab` authenticated (`glab auth status`). Emit each task as:

```bash
glab issue create \
  --title "[<id>] <title>" \
  --label "agent-<risk>" \
  --description "$(cat <tmpfile-with-frontmatter-and-body>)"
```

- Same four labels; create missing ones once
  (`glab label create --name agent-auto --color "#0E8A16"`).
- deps reference ids; additionally write "Blocked by #<iid>" in the
  description for human visibility. GitLab issue references use the iid.
- Runner behavior mirrors github mode (`glab issue note`, `glab issue close`).

Prefer an issue mode when: >1 developer, a remote exists, or the user wants
review threads and assignment. GitHub vs GitLab follows where the repo lives —
check `git remote -v` before recommending.

## .agent/PLAN-SUMMARY.md (always, all modes)

```markdown
# Plan summary — <doc> / <scope> — <date>

## Approach
The architecture the tasks implement, in a few lines: components touched, the
pattern followed (with exemplar paths), what is deliberately out of scope.
This is what gate 1 approves.

## Waves
| wave | slice | status |  — wave 1 = the vertical slice and its smoke path.

## Queue (wave 1)
| id | title | risk | gate | deps | decisions | verify | sensitive |

## Execution order
The dependency graph: what runs in parallel, the critical path.

## Auto-resolved
Every gap resolved from evidence, one line each, with the evidence
(path:line, command, doc §). The owner audits these instead of answering them.

## Decisions
Pointer to .agent/DECISIONS.md, plus: structural rows applied to this
emission, and for each open/deferred row the tasks that will run it
indicatively.

## Splits
What was one doc item → N tasks, and the boundary logic.

## Owner items
Everything classified owner, with the reason. These are YOURS, after gate 2;
the loop never touches them.

## Gate debt
Tasks capped at review because no full gate exists; what gate would need to
be built to promote them.

## Doc drift
Every claim in the source document contradicted by the repo.
```

Chain mode appends a `## Wave <N>` section with the same sub-structure.

## Recon tasks

When sizing is unknowable (rubric Atomicity C), emit exactly one task whose
deliverable is a plan file, not code:

```
id: p1-02-recon
title: Map the type-error fallout and propose batches
risk: auto
wave: 1
gate: test -s docs/plans/p1-02-batches.md
```

Body instructs the agent to produce the batch plan (groups, counts, file
lists, proposed order) and NOT to fix anything. Plan the real batches as the
next wave in WAVES.md with `source: docs/plans/p1-02-batches.md`: chain mode
consumes the plan file and emits the batch tasks once the recon's wave
verifies. Its reviewers check the plan like any other deliverable; the owner
sees the result in the release PR.
