---
name: doc-triage
description: Transform any planning document (roadmap, PRD, spec, audit report, TODO list, migration plan) into atomic, gated, risk-classified tasks — plus a batched decision ledger, a gate policy and a wave plan — that an autonomous agent loop (Ralph loop / claude-autorun) executes unattended between exactly two human gates. Use this skill whenever the user wants to run a document with an agent loop, asks "can Claude autorun this doc", wants to turn a roadmap/PRD/spec into tasks or GitHub issues for agents, mentions doc-triage, grilling a document, or preparing work for overnight/non-stop agent execution. Also trigger when a user drops a planning document and asks to "make this runnable", "split this into tasks", or "prepare this for the loop" — even if they don't name the skill. Also used non-interactively by `agent plan` (plan mode — from the agent team's PRD, architecture and ADRs) and by the runner (chain mode — to triage the next planned milestone).
---

# Doc Triage

Compile a human planning document into an execution queue for autonomous coding
agents. The output is a set of atomic tasks — each with a risk class, a gate
command, dependencies and the decisions it hinges on — plus the three files
that let a loop run from start to finish with a human involved exactly twice.

The core problem this skill solves: planning documents are written for humans
reading over weeks. Agents get a fresh context every iteration and a bounded
number of turns. "Migrate views in domain batches" is a fine roadmap line and a
terrible task. The gap between the two is closed by **resolution, not
parsing**: most gaps are answerable from the repository and the document
itself, and you answer them. The few that only the owner can answer are
gathered into **one batch**, answered once — never trickled out as an
interrogation, and never guessed.

## The two human gates

Everything this skill emits serves a loop with exactly two places where a human
is required (declared in `.agent/GATES.md`):

| Gate | When | What the human does |
|---|---|---|
| **1 — Decisions & plan** | before the loop | answers the decision batch once, reads `.agent/PLAN-SUMMARY.md`, runs `agent approve` |
| **2 — Releases** | each time a milestone (wave) verifies | reviews and merges the release PR the loop opened — whenever they like; the loop never waits |

Between the two, everything proceeds on green, ticket by ticket: a developer
agent implements it in its own worktree, its shell gate passes, a pull request
opens for it (linked to its GitHub issue, in its milestone), one or more
reviewer agents must fail to refute it — their reviews are posted on the PR —,
a QA agent demonstrates it end to end when the ticket declares `verify:`, and
the merge train lands it on the integration branch. At the end of each wave an
integration gate (build + test + smoke) runs, the milestone's release PR opens,
and the next wave is triaged by this skill in **chain mode**, unattended. The
only mid-run escalation is **slice-review**: a wave that cannot verify.

A wave is a **milestone**. Tasks are grouped into **epics** (`.agent/EPICS.md`),
and the loop mirrors the three levels on GitHub: milestone → epic issue →
ticket sub-issues, one PR per ticket.

Two consequences shape every phase below:

- **A question you ask the human is expensive; a question you answer wrongly
  is worse.** Resolve everything the evidence resolves; batch only what it
  cannot; guess nothing that is a business rule.
- **Nothing in the queue may assume a human will step in mid-run.** `review`
  tasks run autonomously under reinforced reviewers and are flagged in the
  release PR. `owner` tasks never run: they are the release PR's checklist
  (and a GitHub issue assigned to the owner), so no runnable task may depend
  on one.

## The three phases

Work through these in order. Do not skip the assessment; do not emit tasks
before the decision batch has been put to the user.

### Phase 1 — Assess (never a yes/no)

Read the document fully. Then explore the repository to verify its claims —
documents drift, and a task built on a stale claim fails confusingly at 3am.
Check: do the paths it names exist? Do the npm/CI scripts it references exist
in package.json? Are counts it cites ("70 edge functions") still true?

Score the document against `references/readiness-rubric.md` (read it now if
you haven't). The rubric yields a per-item verdict, not a document verdict.
Produce a short assessment for the user:

- Items already atomic + gateable (can compile directly)
- Items too big (need splitting — say into roughly how many)
- Items with no honest gate (the gate exists but wouldn't prove the work,
  or no verification command exists at all)
- Items that are irreversible or outside the repo (prod, history, deleting
  what git cannot restore, secrets) — these will be classified `owner` no
  matter what. Deleting tracked files on the task branch (`git rm`) is not:
  dropping the branch restores them
- Items touching money, security, personal data or legal wording — these get
  a `sensitive:` tag and reinforced skeptics
- Claims in the doc that contradict the actual repo state
- Vocabulary that is ambiguous or project-specific (candidates for CONTEXT.md)
- **Every open question you found, tagged** `resolvable` (the repo, the doc,
  CONTEXT.md or a convention answers it — say where) or `decision` (only the
  owner can answer it)

Also sketch the **waves**: the slices the document will be consumed in. Wave 1
is a **vertical slice** — the thinnest path through every layer the document
touches (schema → logic → API → UI, or whatever the layers are here), proven
end to end by a smoke command. Later waves widen it. Only wave 1 is emitted
now; the others are planned in `.agent/WAVES.md` and triaged in chain mode once
the previous wave verifies, against the repository as it will be then.

### Phase 2 — Resolve, then batch

Full protocol in `references/grilling-guide.md` — read it before resolving
anything. The essentials:

1. **Resolve everything the evidence resolves, yourself.** Contradictions the
   repo settles, paths, scripts, counts, conventions an exemplar file already
   shows, gate commands, sizing, sequencing a dependency makes obvious,
   vocabulary the code uses consistently. Record each in
   `.agent/PLAN-SUMMARY.md` § Auto-resolved, with its evidence (a path, a
   command, a doc line) so the owner can audit the call in seconds. Do not
   ask the user any of these.
2. **What remains is a decision** only if *all* hold: the repo and the
   document cannot answer it; a different answer would change a task, a gate,
   a risk class, or behavior a user or customer can observe; and getting it
   wrong costs more than a parameter change. Business rules (pricing, tax,
   rounding, eligibility, limits, retention, permissions, legal wording) are
   decisions by default — never infer them from "what's usual".
3. **Write each decision as a section** of `.agent/DECISIONS.md` (template:
   `assets/DECISIONS.md`, format in `references/task-format.md`): heading
   `## D-NN — question`, options as `- a) …` bullets, `Recommended:`,
   `Impact:`, an empty `Answer:`, `Status: open`. Every decision carries a
   recommended option and the reason for it — a guess to correct beats a
   blank to fill.
4. **Put the whole batch to the user in ONE message**: the setup choices
   (queue mode, see Phase 3; integration branch), then the decisions,
   ordered by impact, each answerable in one line. Tell them they can answer
   inline, accept all defaults, edit the file, or leave decisions open — open ones
   become `deferred` at `agent approve`, and the loop implements them
   parametrically with the recommended default, marked indicative, to be
   settled when the owner reviews the release PRs.
5. **Apply the answers, once.** Record them in the ledger (the answer after
   `Answer:`, `Status: answered`), restate each in one line, never re-ask. Structural answers
   (scope, splits, ordering, a risk relaxation) shape the emission;
   rule-level answers are read by the loop at run time, so a row the user
   leaves open costs nothing now.

No countdown of thirty questions, no "one question per message". If a reply
opens a genuinely new decision, add it to the ledger and ask it in one
follow-up batch — at most once more. Everything after that is `deferred`.

### Phase 3 — Emit

Format spec and templates in `references/task-format.md` (read it before
emitting). Three transports — the choice is part of the Phase 2 batch, with a
recommendation (solo vs team, which remote the repo has, whether the tracker
should stay clean); never infer it silently:

- **local**: `.agent/queue/NNN-slug.md` files in the repo
- **github**: GitHub issues via `gh`, labeled by risk class
- **gitlab**: GitLab issues via `glab`, labeled by risk class

Before promising an issue mode, verify the CLI is present and authenticated
(`gh auth status` / `glab auth status`). If it isn't, offer to pause while they
authenticate or **fall back to local mode** — deps resolve by task id, so a
local queue can be re-emitted as issues later. Never emit half a queue into a
broken mode, and never silently switch modes.

Emit, in this order:

1. **The wave-1 tasks.** Frontmatter contract: `id`, `title`, `risk`
   (auto|review|owner), `deps`, `gate`, `wave`, and when they apply
   `decisions` (ledger ids the task depends on), `verify` (a one-line
   end-to-end scenario for behavioral tasks), `sensitive` (money, security,
   data, privacy, legal…), `skeptics` (an explicit count), `epic` (its epic
   id in `.agent/EPICS.md`), `covers` (the requirement ids it satisfies,
   when the source has ids such as FR-n) and `touches` (the files it will
   change, so that two tickets editing the same file never run together). A wrong risk class
   is the single most dangerous mistake this skill can make; when unsure,
   classify stricter.
2. **The smoke path.** If the repo has no command that exercises the slice end
   to end, wave 1 includes a task that writes one (e.g. `scripts/smoke.sh`:
   boot, one real request through the slice, assert the response, tear down),
   gated on running it.
3. **`.agent/GATES.md`** from `assets/GATES.md`: fill `integration_build`,
   `integration_test`, `integration_smoke` with real commands you ran or
   verified exist, `worktree_setup` if the lockfile autodetect is wrong, and
   leave `decision_gate: pending` — only `agent approve` changes it.
4. **`.agent/DECISIONS.md`** — the ledger with the user's answers applied.
5. **`.agent/WAVES.md`** from `assets/WAVES.md`: one row per wave, wave 1
   `queued`, the rest `planned`, each with the source section (and the
   requirement ids) it consumes. Each wave becomes a GitHub milestone.
   **`.agent/EPICS.md`** from `assets/EPICS.md`: one row per epic (id, title,
   first wave, requirement ids). Each epic becomes a parent issue whose
   sub-issues are its tickets.
6. **`.agent/PLAN-SUMMARY.md`**: the approach (the architecture the tasks
   implement, in a few lines a reviewer can approve or reject), the
   auto-resolved list with evidence, the task table, waves, splits, owner
   items, gate debt, doc drift, and the decisions — every deferred one with the
   tasks that will run it indicatively. This is what the human reads at gate 1:
   optimize it for a fast, high-confidence review.

Finish by telling the user what gate 1 consists of: answer any open decisions in
`.agent/DECISIONS.md` (or leave them to be deferred), read
`.agent/PLAN-SUMMARY.md`, then `agent approve` and `agent run`.

## Plan mode — from the team's specs, unattended

`agent plan` runs a planning team before you: an analyst (brief), a researcher,
a product manager (PRD with FR-n ids, epics E1… and milestones M1…), a UX
designer, and an architect (architecture + ADRs). Then it invokes this skill in
plan mode. The prompt says `PLAN STAGE: planner` and names the spec folder.
Everything in the three phases applies, except that **you can ask nothing —
the owner answers the ledger at gate 1, which comes right after you**:

- `input.md` is a manifest: `project: greenfield|brownfield`, the owner's
  sources (`- prototype: <path>`, `- document: <path>`) and their words. A
  **prototype** (interactive HTML, fake data) is the reference for screens:
  every ticket that builds or changes a screen gets `ref: <its page>` and a
  `verify:`; logic its scripts fake is a rule → a ledger entry, its data is never
  a requirement. A **document** (roadmap, spec) is adopted, not rewritten. In a
  **greenfield** project M1 opens with the walking skeleton (scaffold + the
  quality-gate commands + one path through every layer), and the gate of each
  scaffold ticket is something the ticket itself creates.
- Inputs, in order of authority: the owner's request (`input.md`), the PRD,
  the architecture and the ADRs, the UX spec, the research, the brief — and
  the repository, which beats any of them on what currently exists. Read
  `.agent/DECISIONS.md`: the team already logged its questions there.
- Phase 1 as usual, against the repo. The PRD's milestones are the waves —
  keep their order (M1 → wave 1, M2 → wave 2); M1 is the vertical slice. The
  `wave:` field and the wave column of WAVES.md are **bare integers**
  (`wave: 1`, `| 1 | … |`), never `M1`.
  Report any milestone that is not vertical, any FR without acceptance
  criteria, and any contradiction between PRD, ADRs and repo in
  PLAN-SUMMARY.md § Doc drift.
- Phase 2 without the human: resolve what the evidence resolves; a remaining
  genuine decision becomes a ledger entry with status **`open`** (gate 1 is
  next) and a recommended default — never a duplicate of a row the team
  already wrote.
- Phase 3, always as local files: wave 1 (M1) tickets with `epic:` and
  `covers:`; `.agent/EPICS.md` (the PRD's epics); `.agent/WAVES.md` (one row
  per milestone, the FR ids each consumes in the source column);
  `.agent/GATES.md` with the integration commands from the architecture's
  quality gates (verified, or created by an M1 ticket — the smoke path rule
  applies); and `.agent/PLAN-SUMMARY.md`, which opens with links to the spec
  folder and the ADRs and contains a **coverage table** (FR → tickets or
  milestone). Keep GATES.md's `plan`, `spec_dir`, `adr_dir`, `project`,
  `prototype`, `plan_team` and `decision_gate` keys unchanged.
- Tickets quote what the developer needs from the specs (the acceptance
  criteria of the FRs they cover, the contract from the architecture, the
  relevant ADR decision) — the developer reads the ticket first and the specs
  only when pointed there.
- Do not commit: the orchestrator commits each planning stage. The last line
  of your final response is `STAGE: DONE`, or `STAGE: BLOCKED <why>` if no
  defensible M1 can be cut from the specs.

## Chain mode — triaging the next wave, unattended

The runner invokes this skill in chain mode after a wave's integration gate is
green, in its own worktree, with no human attached. The prompt says
`CHAIN MODE`. Everything above applies except that **you can ask nothing**:

- Read `.agent/WAVES.md`; take the next `planned` wave. Read
  `.agent/PLAN-SUMMARY.md`, `.agent/DECISIONS.md`, `.agent/PROGRESS.md` and
  `CONTEXT.md` first — they are what the previous waves learned. When
  `.agent/GATES.md` names a `spec_dir`, the team's PRD, architecture and ADRs
  define the wave's scope: tickets carry `epic:` and `covers:`, and an epic
  the wave introduces is added to `.agent/EPICS.md`.
- Phase 1 against the repository **as it is now**: the previous wave changed
  it. Recon outputs (`docs/plans/…`) from the previous wave are inputs.
- Phase 2 without the human: resolve what the evidence resolves; every
  remaining decision becomes a ledger entry with status **`deferred`** and a
  recommended default (ids `D-w<N>-<k>`), and the tasks that depend on it
  list it in `decisions:`. Never leave a decision `open` — the runner rejects the
  queue if you do. Answered rows bind you.
- Phase 3 for that wave only: tasks with `wave: <N>` and ids unique across the
  whole queue, always as local files in `.agent/queue/` (the runner publishes
  them as issues itself in issue modes). Update `.agent/WAVES.md` (that wave →
  `queued`) and append a `## Wave <N>` section to `.agent/PLAN-SUMMARY.md`.
  Commit on the current branch; never push.
- The last line of your final response, with nothing after it, is exactly one
  of:
  - `CHAIN: QUEUED <n>` — n tasks emitted
  - `CHAIN: NONE` — no planned wave remains
  - `CHAIN: ESCALATE <one line why>` — the slice cannot be triaged without a
    human: its premise is contradicted by the repo, it consists only of
    `owner` work, or a structural decision (scope, what to keep vs delete)
    has no defensible default. This stops the loop for slice-review; use it
    only for those reasons, never for a rule-level decision (defer those).

The runner validates what you emit exactly like a gate-1 queue (graph, gates,
waves, no open decisions) before merging it.

## Rules that hold across all phases

**Ground every task in files you actually read.** A task naming an invented
path or a fabricated npm script fails at runtime and wastes a session window.
If the document references something that doesn't exist, record it in
.agent/PLAN-SUMMARY.md; never invent it.

**Never guess a business rule.** A rule the owner has not answered is a
ledger entry, and the task implements it parametrically (one named parameter
defaulting to the recommended default, every dependent site marked
`INDICATIVE(<id>)`). A plausible-looking invented rule is the worst artifact
this workflow can produce: it passes every gate and ships.

**No gate, no task.** Every runnable task has a gate: a real command that
already exists in the repo (or that an earlier task in the queue creates) and
that genuinely proves the work. Apply the bad-faith test: could an agent
satisfy this gate while doing the task badly? (Classic trap: a build that
ignores types passing a typing task.) If the metric starts dirty and can't
reach zero yet, prescribe a ratchet — the count may never rise. If only a
partial gate exists (judgment, visual outcomes), the task is `review` with the
strongest partial gate plus a `verify:` scenario, and .agent/PLAN-SUMMARY.md
says why. If not even that exists, it is `owner`.

**Behavior gets a `verify:` line.** When a task changes what a user or caller
observes, write the one-line scenario that demonstrates it (`POST /offers
without billing address → 201, and it is listed by GET /offers`). The loop
exercises it end to end after the gate; unit tests alone are not that.

**Size for one session.** One task ≈ one commit, a bounded number of turns, a
handful of files. When an item's true size is unknowable until work starts,
emit a single `recon` task whose deliverable is the split itself (a plan
written to a file), and plan the real work as the next wave: chain mode
consumes the recon output. Do not guess at fifty unknown files.

**Irreversible means owner. Always.** Git history rewrites, force-push, file
or secret deletion, production deploys, live-DB migrations, key rotation,
dependency removal, anything the source document itself marks as needing a
human / a live system / team coordination. No answer converts these to
`auto` — the human does them after gate 2, from the release PR's checklist, and
nothing runnable depends on them.

**Already-done work is not re-emitted.** Check git log and the repo state for
items the document lists but that have already landed.

**Write for the amnesiac.** Every emitted task will be read by an agent with
zero memory of this conversation, this document, or the batch. The task body
must be self-sufficient: goal, rules, steps, done-when, and a NEVER list. If
understanding a task requires reading the source document, the task is not
finished.

## Anti-patterns (each of these has burned someone)

- **Interrogating live.** Thirty questions one at a time, half of them
  answerable from the repo. The owner's attention is the scarcest resource in
  the workflow; spend it once, on the decisions only they can make.
- **Asking what the evidence answers** — and its mirror, **answering what only
  the owner can**: a confident default on a keep-vs-delete list or a refund
  window, emitted as if decided.
- Emitting the whole document in one pass. Emit wave 1; plan the rest in
  WAVES.md. Later waves depend on knowledge that only exists after earlier
  ones execute — chain mode triages them when that knowledge exists.
- A first wave that is horizontal (all the schema, then all the API…). Nothing
  is provable end to end until the last wave, and the integration gate has
  nothing to smoke. Slice vertically.
- Gates written as prose ("verify the view still works"). A gate is a shell
  command with an exit code, nothing else. A `verify:` line is not a gate.
- Classifying by effort instead of risk. A trivial `rm -rf uploads/`
  (untracked data) is `owner`; `git rm -r docs/old/` and a grueling 400-error
  type-triage are `auto`. Risk = reversibility ×
  blast radius, not difficulty.
- A runnable task that depends on an `owner` task. The loop never waits for a
  human mid-run; restructure so the owner step comes after gate 2.
- Softening a NEVER list to make a task self-contained. The NEVER list is
  load-bearing; copy it faithfully into every task it applies to.
