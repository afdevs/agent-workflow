---
# Central gate policy — read by autorun-queue.sh and `agent`.
# Two human gates, and only two. Everything else proceeds on green.
#
# Gate 1 — decisions + plan. `agent approve` stamps this line; the loop
# refuses to start until it reads "approved".
decision_gate: pending
# Gate 2 — the release PRs: one per milestone, opened when it verifies. The
# loop never waits for them; merge them whenever you like.
final_gate: release-prs
#
# Written by `agent plan`: the plan's name (in milestone titles), its spec
# folder (PRD, architecture, UX…) and its ADR folder.
plan:
spec_dir:
adr_dir:
# greenfield (no app yet: the architect picks the stack, M1 = walking skeleton)
# or brownfield (the code exists). Detected by `agent plan`; edit to force.
project:
# The owner's HTML prototype(s): the reference for screens (tickets' ref:).
prototype:
#
# Integration gate: run at the end of each wave (milestone), before its
# release PR. Shell, exit 0 = green. smoke exercises the vertical slice end to
# end (boot + one real request).
integration_build:
integration_test:
integration_smoke:
#
# Dependency install for a fresh worktree. Empty = inferred from the
# lockfile (npm ci, pnpm install…); "none" = nothing to install.
worktree_setup:
#
# PRs: ticket (one PR per ticket into the integration branch, reviewed by the
# agents and merged by the loop, + one release PR per milestone into the
# trunk) | release (release PRs only) | off
pr_mode: ticket
# GitHub mirror of the local queue: milestones, epic issues, ticket
# sub-issues. auto = when the remote is GitHub and gh is authenticated.
tracker: auto
# on = `gh pr merge --auto` on each release PR: it still waits for the review
# and checks your branch protection requires.
auto_merge: off
# Triage the next planned wave of WAVES.md on its own once a wave verifies.
auto_chain: on
# The only mid-run escalation. on-failure: only when a wave cannot verify.
# after-slice: also pause once, after the vertical slice verifies, for a look.
slice_review: on-failure
# Reviewer agents per ticket (all must fail to refute): default, risk: review,
# and tickets tagged sensitive: (money, security…).
skeptics_default: 1
skeptics_review: 2
skeptics_sensitive: 3
# Paths (globs, comma-separated) the pre-push secret check must ignore, e.g.
# tests/fixtures/*. Owner-only: a ticket cannot edit this file.
secret_allow:
# Release PR base. Empty = origin/HEAD, else main/master.
trunk:
---

# Gates

This file is the single place that says where a human is required. There are
exactly two such places.

| Gate | When | Who | Artifact | How it is passed |
|---|---|---|---|---|
| **1 — Decisions & plan** | before the loop starts | owner | `.agent/DECISIONS.md`, `.agent/PLAN-SUMMARY.md`, the spec folder | answer the batch once, then `agent approve` |
| **2 — Releases** | each time a milestone verifies | owner / reviewers | the milestone's release PR (opened automatically) | review and merge it — the loop does not wait |

Everything between the two proceeds on green, with no human, ticket by ticket:

- developer agent in its own worktree → shell gate → the ticket's PR opens
  (draft, linked to its issue and milestone) → reviewer agent(s) that must
  fail to refute, their reviews posted on the PR → QA agent end to end when
  the ticket declares `verify:` → PR ready → merge train with the gate
  replayed on the integrated result → merged into the integration branch,
  issue closed
- end of wave → integration gate (build + test + smoke) → release PR into the
  trunk, milestone closed → next wave triaged automatically (`auto_chain`)

Unanswered decisions never stop the loop: they are implemented parametrically
with their recommended default, marked `INDICATIVE(<id>)`, and listed in the
release PRs. `risk: review` tickets run under reinforced reviewers and are
flagged in the release PR; `risk: owner` tickets never run — they are the
release PR's checklist and an issue assigned to you.

**The only mid-run escalation is slice-review:** a wave that cannot verify
(parked tickets, red integration gate, a next slice that cannot be triaged
without a human) stops the loop with an entry in `.agent/HUMAN-INBOX.md`.
Usage limits and crashes are handled without a human.
