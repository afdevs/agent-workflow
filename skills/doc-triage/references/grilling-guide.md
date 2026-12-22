# Resolve, then batch — the decision guide

(Kept under its historical name. The grilling still happens — mostly against
the repository, not the owner.)

The goal is unchanged: extract the decisions that are in the owner's head and
NOT in the document. What changed is how. A live interrogation spends the
owner's attention on questions the repo could have answered, and trickles the
real decisions out one message at a time. Instead: **you** resolve everything
the evidence resolves, and the owner answers what is left **once, in a batch**.
Whatever they leave open runs parametrically and comes back in the release PRs.

## Step 1 — Resolve from evidence

For every gap Phase 1 found, look for the answer in this order, and stop at
the first source that settles it:

1. **The repository** — code, config, schema, `package.json` scripts, CI
   files, tests (tests encode decisions someone already made).
2. **Exemplar files** — the pattern the codebase already follows for the same
   kind of thing. "How should errors surface?" is answered by the three most
   recent features, not by the owner.
3. **git history** — the commit that introduced a pattern usually says why;
   a reverted attempt says what not to do.
4. **The document itself** — including the parts the gap isn't in. Documents
   often answer in section 7 what section 2 leaves open.
5. **CONTEXT.md** — vocabulary and decisions from earlier triage sessions.
6. **Engineering convention** — for *technical* choices with no business
   meaning (naming a helper, which test file, an index on a foreign key), the
   conventional answer is the answer.

Each resolution is one line in `.agent/PLAN-SUMMARY.md` § Auto-resolved:

```
- Error surfacing for mutations: notificationContext toasts — as in
  src/features/offers/useSaveOffer.ts:41, src/features/brand/useBrand.ts:88
- Gate for the typing task: tsc ratchet (build uses esbuild, ignores types —
  vite.config.ts:12)
```

The evidence is the point: it lets the owner audit thirty calls in a minute
instead of answering thirty questions in an hour. A resolution you cannot
point at is not a resolution — it is a decision.

## Step 2 — Is it really a decision?

A gap goes to the ledger only if **all three** hold:

- **Unanswerable from evidence**: Step 1 found nothing, or found sources that
  contradict each other with no way to tell which wins.
- **Decision-changing**: a different answer changes a task (exists or not,
  its scope, its order), a gate, a risk class, or behavior a user, customer or
  caller can observe.
- **Costly to get wrong**: fixing a wrong answer later costs more than
  changing one parameter.

**Business rules are decisions by default**, even when a default looks
obvious: pricing, tax, rounding, currency, eligibility, limits and quotas,
retention and deletion periods, permissions and roles, notification rules,
legally meaningful wording. "What's usual" is not evidence about *this*
business. These rows are what keeps the loop from inventing a rule.

Everything else is resolved (Step 1) or a preference the linters already
answer.

## Step 3 — Write the rows

`.agent/DECISIONS.md`, one section per decision, appended at the end of the
file (format: `references/task-format.md`):

```
## D-01 — VAT rounding: per line or per invoice total?

- a) per line
- b) per invoice total

Recommended: b — totals must match the PDF the accountant already uses
Impact: p3-12, p3-14: invoice totals, PDF

Answer:
Status: open

## D-02 — Keep or drop the legacy CSV export?

- a) keep
- b) drop after the migration
- c) drop now

Recommended: a — two customers still download it weekly
Impact: p3-20 exists or not

Answer:
Status: open
```

- **question** — in the heading, answerable with no context outside the section.
- **options** — exhaustive and mutually exclusive, one lettered bullet each,
  so the owner can answer with one letter.
- **Recommended** — your recommendation, and you must be willing to defend it.
  If there is no defensible default, say so in the PLAN-SUMMARY and put the
  decision first.
- **Impact** — which tasks change and how: the owner prioritizes by this.
- **Answer** — left empty: only the owner writes there (a letter, details,
  `ok`, `later`).
- **Status** — `open`; in chain mode `deferred`. A written answer counts as
  answered.

Tag rows mentally as **structural** (changes which tasks exist, their scope,
order or risk — answer before emission, or emit with the default and say so)
or **rule-level** (changes what the code computes — the loop reads the answer
at run time, so it can stay open through emission). Put structural decisions
first.

## Step 4 — Ask once

**Unattended (plan mode, chain mode): skip this step entirely.** Nobody will
answer: write the sections to `.agent/DECISIONS.md` (`open` in plan mode,
`deferred` in chain mode), go on with the recommended defaults, and end with
your STAGE/CHAIN line. Never end a turn with a question.

Interactive triage only — one message, three parts:

1. **Setup** — queue mode (local / github / gitlab, with your recommendation
   and why), integration branch, anything about the run itself.
2. **Decisions** — the sections, ordered by impact, each with its default.
3. **How to answer** — "reply inline (`D-01: per-line`), say *defaults are
   fine*, or edit `.agent/DECISIONS.md` directly. Anything you leave open
   becomes *deferred* at `agent approve`: implemented with the recommended
   default, marked indicative, and listed in the release PRs."

Then wait. One reply is the norm. If the reply opens a genuinely new decision,
add it and ask once more, in one follow-up batch — never a third time.

## Step 5 — Apply

- Update each row (`answered` + `answer`), restate it in one line in the chat,
  and never re-ask it — re-asking a settled question destroys trust.
- Structural answers reshape the emission; rule-level answers bind the tasks
  that list the decision in `decisions:`.
- Vocabulary answers go to `CONTEXT.md`.

## The scan — what to look for in Phase 1

Use this taxonomy as a checklist when reading the document. Each hit is either
resolved (Step 1) or becomes a row (Steps 2–3). Early categories invalidate
later ones.

1. **Contradictions** — doc vs repo, doc vs doc. ("The doc says raw inline
   queries are house style, and also that react-query becomes the standard.")
   The repo often says which one is winning; when it doesn't, it's a row.
2. **Irreversibles hiding inside items** — scan for verbs that destroy:
   delete, remove, purge, rewrite, rotate, squash, force. These are `owner`
   regardless; the row, if any, is about the auto-able alternative ("move to
   `_trash/` for review instead?").
3. **Boundaries** — keep/discard, this-or-that, naming. "The handful of
   living docs" is not something an agent can evaluate at 3am: resolve it into
   a list or a rule a script can apply, or make it a row.
4. **Gates** — for every would-be task: what command proves it, and the
   bad-faith test. Almost always resolvable from the repo.
5. **Sizing and batch boundaries** — the repo's structure usually draws them
   (one module, one route group). Resolvable.
6. **Sequencing constraints** not in the doc — dependencies, migrations
   before code, lint rule before or after the migration it enforces.
7. **Business rules** — every computed number, every limit, every "who may".
   Rows by default.
8. **Vocabulary** — project terms an agent could misread → `CONTEXT.md`.
9. **Blast tolerance** — acceptable worst case overnight; sets
   which tasks get `sensitive:` and how many skeptics. Ask only if the
   document's stakes are unclear.

## What NOT to ask

- Anything answered in the document or the repo. Quote it in Auto-resolved.
- Preferences that don't change any task ("2-space indent?") — the codebase
  and its linters answer these.
- Permission for things the rubric already forbids. Reversibility-D is
  `owner`; do not ask "are you SURE you don't want the agent to run
  filter-repo?" The question itself invites a bad answer.
- Anything one at a time.

## CONTEXT.md maintenance

Create at repo root if absent. Format: one `## Term` heading + one-paragraph
definition, alphabetical. Append terms as they surface; never delete existing
entries (other sessions may rely on them). This file is read by every future
triage session — chain mode included — AND may be referenced by emitted tasks:
it is the shared vocabulary that keeps triage sessions consistent.
