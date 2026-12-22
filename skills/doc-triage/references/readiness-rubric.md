# Readiness Rubric

Score each item of the document individually on five axes. The document's
"readiness" is the distribution of its items, never a single verdict.

## The five axes

### 1. Atomicity — can a fresh agent finish it in one session?
- **A**: One commit, a bounded number of turns, named files. ("Add ownership
  guard to `save_offer` RPC")
- **B**: Splittable mechanically — the item enumerates or implies its own
  parts. ("Decompose these 5 functions" → 5 tasks)
- **C**: Size unknowable until work starts. ("Triage the type errors" — how
  many? what kinds?) → emit a `recon` task first; plan the real work as the
  next wave.
- **D**: A program, not a task. ("Migrate views in domain batches") → resolve
  the batch boundaries from the repo's structure (a decision row only if the
  repo cannot draw them), then split into many tasks across waves.

### 2. Verifiability — does an honest gate exist?
- **A**: A repo command proves the work. (`npm test`, `check:routes`)
- **B**: A gate exists but is dishonest for this task — passing it does not
  prove the work. Classic: build uses esbuild (ignores types), task is about
  typing. → prescribe a stricter command or a ratchet.
- **C**: The metric starts dirty (pre-existing failures) → ratchet: the count
  may never rise; tightens as it falls.
- **D**: No command fully proves it (visual or judgment outcomes). → `review`
  with the strongest partial gate (build, typecheck, lint) and a `verify:`
  scenario; flag it in .agent/PLAN-SUMMARY.md § Gate debt. No partial gate at
  all → `owner`.

Independently of the grade: if the task changes behavior a user or caller
observes, it gets a `verify:` line.

### 3. Reversibility — what does a bad run cost?
- **A**: Fully contained in a branch; `git branch -D` undoes everything —
  including deleting tracked files with `git rm` (dead code, old docs).
- **B**: Contained but expensive to review if wrong (huge diffs).
- **C**: Touches shared state that's awkward to roll back (lockfiles,
  generated code committed elsewhere, CI config).
- **D**: Irreversible or external: history rewrite, deleting what git cannot
  restore (untracked or ignored data, other repos, DB rows), prod, secrets,
  live DB, team coordination. → `owner`, no exceptions.

### 4. Groundedness — does the doc match the repo?
- **A**: Spot-checks pass (paths exist, scripts exist, counts roughly hold).
- **B**: Minor drift (counts off, files moved) → correct in the task body,
  note in .agent/PLAN-SUMMARY.md.
- **C**: The item references things that don't exist → resolve (the repo
  usually shows what replaced it) or drop; never emit a task against phantom
  state. If neither is possible, it is a structural decision row.

### 5. Decision-completeness — are the judgment calls made?
- **A**: No open decisions; the item says exactly what and how.
- **B**: Open questions the evidence answers (repo, exemplars, history, the
  doc elsewhere, CONTEXT.md, technical convention) → resolve them yourself and
  list them in § Auto-resolved with the evidence. Do not ask.
- **C**: Open decisions only the owner can make (keep vs delete, which of two
  patterns wins, API shape, any business rule) → ledger entries in
  `.agent/DECISIONS.md`, asked once in the batch. A **rule-level** C does not
  block emission: the task lists the row in `decisions:` and runs
  parametrically, indicative, if it stays unanswered. A **structural** C
  (which tasks exist, their scope) is answered before emission, or emitted
  with its default and flagged in the plan summary.

## Mapping scores to action

| Profile | Action |
|---|---|
| A across the board | Compile directly (Phase 3) |
| Atomicity B/D, rest fine | Split during Phase 3 along the boundaries the repo draws |
| Atomicity C | Emit one `recon` task; plan the real work as the next wave (chain mode) |
| Verifiability B/C | Prescribe stricter gate / ratchet; record why in Auto-resolved |
| Verifiability D | `review` + partial gate + `verify:`; § Gate debt |
| Reversibility D | `owner`. No answer changes this. |
| Groundedness B/C | Verify against repo; correct or drop |
| Decision B | Resolve; § Auto-resolved |
| Decision C | Ledger row; `decisions:` on the task |
| Money / security / data / privacy / legal | `sensitive:` tags → reinforced skeptics |

## Risk class decision table

Start from `auto` and demote on the first match:

1. Reversibility D → **owner**
2. The source document marks it manual / live-DB / team-coordination → **owner**
3. Decides what to keep vs discard (files, deps, data) → **owner**
4. Security-sensitive logic, auth contracts, tenancy/RLS changes → **review**
5. Public API / schema shape decisions → **review**
6. No full gate (Verifiability D) → **review**
7. Blast radius > ~20 files in one task → **review** (or split until under)
8. Otherwise, with an honest gate → **auto**

Rules 1–3 are absolute. Rules 4–7 may be relaxed ONLY by the owner
explicitly, in the decision batch, per task — record the relaxation in
.agent/PLAN-SUMMARY.md.

### What each class means in the two-gate loop

| Class | Who executes | When a human looks |
|---|---|---|
| `auto` | the loop | gate 2 (the milestone's release PR), like everything else |
| `review` | the loop, under `skeptics_review` skeptics (default 2; `sensitive:` raises it to `skeptics_sensitive`) | gate 2 — flagged in its own section of the release PR |
| `owner` | the human, never the loop | gate 2 — a checklist in the release PR and an issue assigned to the owner, done after merge |

`review` no longer parks work for a human mid-run; the extra scrutiny is
mechanical (more skeptics, different lenses) and the human judgment is
concentrated at the release PRs. `owner` tasks are **leaves**: no runnable task
may depend on one — if work truly needs an owner step first (a secret
provisioned, a live migration applied), that work belongs to a later triage,
after gate 2.

## Sensitivity — the `sensitive:` tag

Orthogonal to risk: an `auto` task can compute an invoice total. Tag any task
that:

- computes, stores or moves **money** (amounts, rounding, currency, tax, refunds)
- touches **security** (authn, authz, sessions, tenancy, input reaching a
  query or a shell, secrets handling)
- migrates, backfills or deletes **data**
- handles **privacy**-relevant personal data
- produces **legal**ly meaningful text or records

Each tag becomes a skeptic lens (see `references/skeptic-charter.md`), and the
task gets `skeptics_sensitive` independent skeptics, all of which must fail to
refute the work before it can be integrated.
