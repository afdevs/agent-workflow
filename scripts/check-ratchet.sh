#!/usr/bin/env bash
# check-ratchet.sh — enforce monotonic improvement on a metric that starts dirty.
#
# You cannot gate on "tsc is clean" when there are 541 pre-existing errors.
# You CAN gate on "the number never goes up". That is the ratchet: it lets an
# agent work inside a broken baseline without ever making it worse.
#
# Usage:  ./check-ratchet.sh            -> pass/fail vs baseline; never writes (ticket gate)
#         ./check-ratchet.sh --init     -> record the current count (you, once, in the main checkout)
#         ./check-ratchet.sh --tighten  -> same check, and lower the baseline on improvement
#                                          (integration_test: only integrated work may tighten,
#                                          or parallel tickets would fail on work not theirs yet)
#
# The baseline lives in the main checkout's .agent/run/, shared by every ticket
# worktree. Exit: 0 held or improved | 1 count went up | 2 could not measure.

set -uo pipefail
if [[ -z "${BASELINE_FILE:-}" ]]; then
  dir="${AGENT_RUN_DIR:-}"      # exported by the runner
  if [[ -z "$dir" ]]; then      # by hand: the main checkout, even from a worktree
    common="$(cd "$(git rev-parse --git-common-dir 2>/dev/null || echo .git)" 2>/dev/null && pwd)"
    dir="${common:+$(dirname "$common")/}.agent/run"
  fi
  BASELINE_FILE="$dir/tsc-baseline"
fi

out="$(npx --no-install tsc --noEmit 2>&1)"; rc=$?
current=$(grep -cE "error TS[0-9]+" <<<"$out")

# Fail closed: a compiler that did not check the code proves nothing.
unmeasured() { echo "RATCHET NOT MEASURED: $1" >&2; tail -n 15 <<<"$out" >&2; exit 2; }
(( rc != 0 && current == 0 )) && unmeasured "tsc failed without reporting a type error (exit $rc)"
grep -qE "error TS(5[0-9]{3}|6053|18003):" <<<"$out" && unmeasured "tsc configuration error — the code was not type-checked"

if [[ "${1:-}" == "--init" ]]; then
  # Under the runner an agent must not set its own bar.
  [[ -n "${AGENT_RUN_DIR:-}" ]] && { echo "--init is the owner's, outside a run" >&2; exit 2; }
  mkdir -p "$(dirname "$BASELINE_FILE")" && echo "$current" > "$BASELINE_FILE" || exit 2
  echo "baseline recorded: $current tsc errors ($BASELINE_FILE)"; exit 0
fi

[[ -f "$BASELINE_FILE" ]] || { echo "no baseline at $BASELINE_FILE — run --init in the main checkout first" >&2; exit 2; }
baseline=$(cat "$BASELINE_FILE")
[[ "$baseline" =~ ^[0-9]+$ ]] || { echo "unreadable baseline in $BASELINE_FILE" >&2; exit 2; }

if (( current > baseline )); then
  echo "RATCHET BROKEN: $baseline -> $current (+$((current - baseline))). Revert or fix." >&2
  exit 1
fi
# Syntax errors (TS1xxx) stop tsc before type checking: the drop would be fake.
syntax=$(grep -cE "error TS1[0-9]{3}:" <<<"$out")
if (( current > 0 && current < baseline && syntax == current )); then
  unmeasured "only syntax errors reported — they hide the type errors"
fi

if (( current < baseline )); then
  if [[ "${1:-}" == "--tighten" ]]; then
    echo "$current" > "$BASELINE_FILE" || exit 2
    echo "ratchet tightened: $baseline -> $current (-$((baseline - current)))"
  else
    echo "ratchet improved: $baseline -> $current (baseline tightens at integration)"
  fi
else
  echo "ratchet held at $current"
fi
exit 0
