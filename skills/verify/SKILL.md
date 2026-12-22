---
name: verify
description: Verify a behavioral change end to end by exercising the running system the way a user or caller would — start the app, hit the endpoint, run the CLI, drive the page — and report PASS, FAIL or BLOCKED with the exact commands and outputs as evidence. Use when a task or PR claims a behavior works and tests alone do not prove it, when asked to "verify this works", "check it end to end", "smoke test the change", or when the autonomous loop runs a task's `verify:` scenario. Observes only; never fixes.
---

# Verify — end to end, as a user would see it

Prove that a behavioral change works by **exercising the running system**,
never by reading code alone. Tests passing is the gate's job; this answers the
question the gate cannot: *does it actually do the thing?*

## Input

A **scenario**: one line, an action and its observable outcome.

> `POST /api/offers` without a billing address → 201, and the offer appears in `GET /api/offers`

If you were given no scenario, derive one from the task's Goal and Done-when,
and say that you derived it.

## Procedure

1. **Restate the scenario** as actor → action → expected observable outcome
   (status code, output line, row, UI text). Precise enough that PASS or FAIL
   is not a judgement call.
2. **Find how this project runs.** In order: `CLAUDE.md`, `README`,
   `package.json` scripts (`dev`, `start`, `preview`), `Makefile`,
   `docker-compose.yml`, `Procfile`, `scripts/`. Use the project's documented
   way. Never install global tools; never touch the network beyond localhost
   unless the scenario itself is about an external endpoint.
3. **Start only what the scenario needs, isolated.**
   - Pick a free port — never assume the default is free (other verifications
     may run in parallel):
     `python3 -c 'import socket; s=socket.socket(); s.bind(("",0)); print(s.getsockname()[1])'`
   - Start in the background with output to a log under `.agent/run/verify/`,
     and record the PID.
   - Wait for readiness by polling (an HTTP 200, a log line), at most 120 s.
4. **Exercise the scenario like the user.** `curl` for HTTP, the CLI with real
   arguments, a headless browser only if one is already a project dependency.
   Capture every command verbatim and its output.
5. **Check the outcome exactly.** Then one adjacent negative case when it is
   cheap (invalid input rejected, unauthorized caller refused).
6. **Clean up.** Kill what you started, by PID. Put any scratch file under
   `.agent/run/tmp/` (ignored by git, and `rm` is not available to you);
   the orchestrator discards everything else you leave in the worktree.

## Rules

- **Observe, never fix.** Do not modify tracked files and do not commit. A
  failure is reported, not repaired — the implementer gets your report.
- Never touch production, a live database, a deploy, or secrets. Do not print
  secret values from `.env*` files.
- Fakes and stubs the project already ships (test servers, in-memory DBs,
  seed scripts) are fair game; inventing new ones to make the scenario pass
  is not.

## Report

```markdown
# Verification — <task id or subject>

- **Scenario:** <as given or derived>
- **How it ran:** <commands that started the system, port, readiness signal>
- **Exercised:**
  $ <command>
  <output, trimmed to what matters>
- **Expected:** <…>
- **Observed:** <…>
- **Adjacent negative case:** <command → result, or "not applicable">
```

The **last line**, with nothing after it, is exactly one of:

```
VERIFY: PASS
VERIFY: FAIL — <one line: what was observed instead>
VERIFY: BLOCKED — <one line: exactly what is missing>
```

- **PASS** — observed matches expected.
- **FAIL** — it ran, and the behavior is wrong.
- **BLOCKED** — it cannot be exercised here: a secret, an external service, a
  device, a paid API, a database that is not available. Say precisely what is
  missing. BLOCKED is not a pass: in the autonomous loop it is carried to the
  final human gate as verification debt. Never use it to skip work you could
  do.

A response without a parseable VERIFY line is read as FAIL.
