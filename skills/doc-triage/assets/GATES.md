---
# Central gate policy — read by autorun-queue.sh and `agent`.
# Two human gates, and only two. Everything else proceeds on green.
#
# Gate 1 — decisions + plan. `agent approve` stamps this line; the loop
# refuses to start until it reads "approved".
decision_gate: pending
# Gate 2 — the final PR, opened automatically when the run ends clean.
final_gate: pr-review
#
# Integration gate: between waves and before merge. Shell, exit 0 = green.
# smoke exercises the vertical slice end to end (boot + one real request).
integration_build:
integration_test:
integration_smoke:
#
# Dependency install for a fresh worktree. Empty = inferred from the
# lockfile (npm ci, pnpm install…); "none" = nothing to install.
worktree_setup:
#
# PRs: off | final (gate 2 only) | stacked (one PR per task + the final one)
pr_mode: stacked
# on = `gh pr merge --auto` on the final PR: it still waits for the review and
# checks your branch protection requires — gate 2 stays human.
auto_merge: off
# Triage the next planned wave of WAVES.md on its own once a wave verifies.
auto_chain: on
# The only mid-run escalation. on-failure: only when a wave cannot verify.
# after-slice: also pause once, after the vertical slice verifies, for a look.
slice_review: on-failure
# Skeptics per task (all must fail to refute): default, risk: review, and
# tasks tagged sensitive: (money, security…).
skeptics_default: 1
skeptics_review: 2
skeptics_sensitive: 3
# Final PR base. Empty = origin/HEAD, else main/master.
trunk:
---

# Gates

This file is the single place that says where a human is required. There are
exactly two such places.

| Gate | When | Who | Artifact | How it is passed |
|---|---|---|---|---|
| **1 — Decisions & plan** | before the loop starts | owner | `.agent/DECISIONS.md`, `.agent/PLAN-SUMMARY.md` | answer the batch once, then `agent approve` |
| **2 — Final review** | when the run ends clean | owner / reviewers | the final PR (opened automatically) | review and merge the PR |

Everything between the two proceeds on green, with no human:

- task shell gate → skeptic(s) that must fail to refute → end-to-end
  verification when the task declares `verify:` → merge train with the gate
  replayed on the integrated result → controlled push + stacked PR
- end of wave → integration gate (build + test + smoke) → next wave triaged
  automatically (`auto_chain`)

Unanswered decisions never stop the loop: they are implemented parametrically
with their recommended default, marked `INDICATIVE(<id>)`, and listed in the
final PR. `risk: review` tasks run under reinforced skeptics and are flagged in
the final PR; `risk: owner` tasks never run — they are the final PR's checklist.

**The only mid-run escalation is slice-review:** a wave that cannot verify
(parked tasks, red integration gate, a next slice that cannot be triaged
without a human) stops the loop with an entry in `.agent/HUMAN-INBOX.md`.
Budget caps, usage limits and crashes are handled without a human.
