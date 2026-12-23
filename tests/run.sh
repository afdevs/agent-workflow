#!/bin/bash
# tests/run.sh — the runner against stub `claude` and `gh`: no network, no model,
# throwaway repos in a temp folder. Usage: tests/run.sh   (about ten seconds)
# WF_DIR=<checkout> tests another copy of the scripts. KEEP=1 keeps the temp folder.
#
# Stubs cannot show what only the real CLI does: after changing the runner, also
# do a short real run on a throwaway repo.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; WF_DIR="${WF_DIR:-$(dirname "$HERE")}"; R="$WF_DIR/scripts"
T="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/agent-workflow-tests.XXXXXX")" && pwd -P)"
[[ -n "${KEEP:-}" ]] && echo "kept: $T" || trap 'rm -rf "$T"' EXIT
command -v jq >/dev/null || { echo "jq required" >&2; exit 2; }
export PATH="$HERE/bin:$PATH" STUB_LOG="$T/stub.log"
[[ "$(command -v claude)" == "$HERE/bin/claude" ]] || { echo "stub claude not first on PATH" >&2; exit 2; }
unset CLAUDE_CONFIG_DIR AGENT_CLAUDE_CONFIG_DIR AGENT_RUN_DIR BASELINE_FILE QUEUE_MODE STATE_DIR WT_ROOT GH_REPO
export GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.email t@example.com; git config --global user.name tester; git config --global init.defaultBranch main
FAILS=0; N=0
ok() { N=$(( N + 1 )); if eval "$2"; then echo "  ok   $1"; else echo "  FAIL $1"; FAILS=$(( FAILS + 1 )); fi; }
# has <pattern> <command…>: no pipe — under pipefail, `cmd | grep -q` fails on a match (SIGPIPE).
has() { local pat="$1" out; shift; out="$("$@")"; grep -q -- "$pat" <<<"$out"; }
fn() { awk -v f="$1" 'index($0, f "()") == 1 {p=1} p {print} p && (/^}/ || /^[a-z_]*\(\).*}$/) {exit}' "$R/autorun-queue.sh"; }

echo "syntax"
for f in "$R"/*.sh "$R/agent" "$R"/lib/*.sh "$HERE"/run.sh "$HERE"/bin/*; do ok "bash -n ${f##*/}" '/bin/bash -n "$f"'; done

echo "usage limit and login detection"
HAS_JQ=1; RL_EVENT=""
eval "$(fn cli_signal)"; eval "$(fn is_auth_failure)"; eval "$(fn is_rate_limited)"
sig() { printf '%s\n' "$1" > "$T/j"; printf '%s' "${3:-}" > "$T/e"; cli_signal "$T/j" "$T/e" "$2"; }
talk='{"type":"assistant","message":{"content":[{"type":"text","text":"429 Too Many Requests, Not logged in, Invalid API key"}]}}'
turns='{"type":"result","subtype":"error_max_turns","is_error":true,"permission_denials":[{"tool_input":{"command":"echo too many requests"}}]}'
ev() { echo '{"type":"rate_limit_event","rate_limit_info":{"status":"'"$1"'","resetsAt":1788450000}}'; }
s="$(sig "$talk
$(ev allowed_warning)
$turns" 1)"
ok "words in the transcript are not a usage limit" '! is_rate_limited "$s"'
ok "words in the transcript are not a lost login" '! is_auth_failure "$s"'
s="$(sig "$(ev rejected)
$turns" 1)"; ok "a rejected limit event is a usage limit" 'is_rate_limited "$s"'
for m in "Claude AI usage limit reached|1788450000" "You've hit your limit · resets 5pm" "You've hit your session limit · resets 5pm"; do
  s="$(sig "$(jq -cn --arg r "$m" '{type:"result",subtype:"success",is_error:true,result:$r}')" 1)"
  ok "usage limit: $m" 'is_rate_limited "$s"'; done
s="$(sig '{"type":"result","is_error":true,"api_error_status":429,"result":"API Error"}' 1)"; ok "HTTP 429 from the API" 'is_rate_limited "$s"'
s="$(sig '{"type":"result","subtype":"success","is_error":true,"result":"Not logged in · Please run /login"}' 1)"
ok "a real lost login is seen" 'is_auth_failure "$s"'
s="$(sig "" 1 "Invalid API key")"; ok "a lost login on stderr is seen" 'is_auth_failure "$s"'

echo "parked ticket in issue mode"
( cd "$T" && STATE_DIR="$T/st" && mkdir -p "$STATE_DIR/tasks" && echo 7 > "$STATE_DIR/tasks/num-t1" && QUEUE_MODE=github
  eval "$(fn issue_num)"; eval "$(fn report_parked)"
  OUT_ERR="$T/err.txt"; echo "touch $T/EXECUTED" > "$OUT_ERR"; : > "$STUB_LOG.gh"; report_parked t1 "demo" ) 2>/dev/null
ok "the error log is not executed" '[[ ! -e "$T/EXECUTED" ]]'
ok "the error log is in the comment" 'grep -q "touch $T/EXECUTED" "$STUB_LOG.gh"'

echo "ratchet"
mkdir -p "$T/rb" "$T/r"; cat > "$T/rb/npx" <<'X'
#!/bin/bash
cat "$TSC_OUT"; exit "$TSC_RC"
X
chmod +x "$T/rb/npx"; export TSC_OUT="$T/tsc.out" TSC_RC=2
errs() { : > "$TSC_OUT"; local i=0; while (( i < $1 )); do echo "a.ts($i,1): error ${2:-TS2322}: x" >> "$TSC_OUT"; i=$(( i + 1 )); done; }
( cd "$T/r" && git init -q . && echo x > x && git add x && git commit -qm i && git worktree add -q "$T/rw" -b task/t )
ratchet() { ( cd "$1" && shift && PATH="$T/rb:$PATH" /bin/bash "$R/check-ratchet.sh" "$@" ) >/dev/null 2>&1; }
base() { cat "$T/r/.agent/run/tsc-baseline"; }
errs 5; ratchet "$T/r" --init
ratchet "$T/rw"; ok "holds in a ticket worktree" "(( $? == 0 ))"
errs 6; ratchet "$T/rw"; ok "fails when the count rises" "(( $? == 1 ))"
errs 3; ratchet "$T/rw"; ok "a ticket does not move the baseline" "(( $? == 0 )) && [[ \$(base) == 5 ]]"
TSC_RC=1; errs 0; echo "npm ERR! no tsc" > "$TSC_OUT"; ratchet "$T/r" --tighten
ok "tsc that cannot run is a failure" "(( $? == 2 )) && [[ \$(base) == 5 ]]"
echo "error TS5083: Cannot read file tsconfig.json" > "$TSC_OUT"; ratchet "$T/r"; ok "a config error is a failure" "(( $? == 2 ))"
echo 4000 > "$T/r/.agent/run/tsc-baseline"; TSC_RC=2; errs 3000; ratchet "$T/r"; ok "large counts are read correctly" "(( $? == 0 ))"
echo 5 > "$T/r/.agent/run/tsc-baseline"
errs 1 TS1005; ratchet "$T/r"; ok "syntax errors do not pass as progress" "(( $? == 2 ))"
TSC_RC=2; errs 3; ratchet "$T/r" --tighten; ok "integration tightens" "(( $? == 0 )) && [[ \$(base) == 3 ]]"
AGENT_RUN_DIR="$T/r/.agent/run" ratchet "$T/rw" --init; ok "an agent cannot reset the baseline" "(( $? == 2 ))"

echo "secret patterns"
if [[ -f "$R/lib/guards.sh" ]]; then
  ( source "$R/lib/common.sh"; source "$R/lib/guards.sh"; log() { :; }
    cd "$T" && git init -q sec && cd sec && echo x > x && git add x && git commit -qm i
    mkdir -p .agent fx; printf -- '---\nsecret_allow: fx/*\n---\n' > .agent/GATES.md
    x() { printf "$1%.0s" $(seq "$2"); }
    b64() { printf '%s' "$1" | base64 | tr -d '\n=' | tr '/+' '_-'; }
    jwt() { echo "eyJhbGciOiJIUzI1NiJ9.$(b64 "$1").sig"; }
    echo "AKIA$(x A 16)" > aws; echo "ghp_$(x a 36)" > gh; printf -- '-----BEGIN RSA %s-----\n' "PRIVATE KEY" > pem
    jwt '{"iss":"supabase","ref":"a","role":"service_role"}' > jwt1; jwt '{"iss":"supabase","ref":"ab","role":"service_role"}' > jwt2; jwt '{"iss":"supabase","ref":"abc","role":"service_role"}' > jwt3
    jwt '{"iss":"supabase-demo","role":"service_role"}' > demo; jwt '{"iss":"supabase","ref":"abc","role":"anon"}' > anon
    echo "AKIAIOSFODNN7EXAMPLE" > doc; cp aws fx/aws; echo a > .env; echo a > .env.example; echo "++ b/spoof ghp_$(x a 36)" > "sp ace"
    git add -f aws gh pem jwt1 jwt2 jwt3 demo anon doc fx .env .env.example "sp ace"; git commit -qm s
    secret_hits . HEAD~1..HEAD net | sed 's/ — .*//' | sort | tr '\n' ',' > "$T/hits" )
fi
ok "each kind is found, public examples and allowed paths are not" '[[ "$(cat "$T/hits" 2>/dev/null)" == ".env,aws,gh,jwt1,jwt2,jwt3,pem,sp ace," ]]'

echo "touches: scheduling"
gr() { # gr <mode> <C and S rows, "|" separated> — four ready tasks, a..d, queue order
  { for i in a b c d; do printf 'T\t%s\tauto\t1\t\t%s.md\n' $i $i; done; tr '|' '\n' <<<"$2" | tr '>' '\t'; } \
    | awk -v mode="$1" -f "$R/lib/graph.awk" | sort -t "$(printf '\t')" -k1,1nr -k2,2n | if [[ "$1" == ready ]]; then cut -f3; else cat; fi | tr '\n\t' ' :'; }
ok "without touches, everything runs" '[[ "$(gr ready "")" == "a b c d " ]]'
ok "the same folder never runs twice at once" '[[ "$(gr ready "C>a>src/api/**|C>b>src/api/users.ts|C>c>src/web")" == "a c d " ]]'
ok "a similar name is not the same folder" '[[ "$(gr ready "C>a>src/api|C>b>src/api2/x.ts")" == "a b c d " ]]'
ok "brackets are literal, ./ and lists are read" '[[ "$(gr ready "C>a>app/[id]/page.tsx, ./m/fr.json|C>b>app/[slug]/page.tsx|C>c>m/fr.json")" == "a b d " ]]'
ok "** alone overlaps every declared task" '[[ "$(gr ready "C>a>**|C>b>x|C>c>y")" == "a d " ]]'
ok "a running task or one waiting to merge holds the next" '[[ "$(gr ready "C>a>x|C>b>x|S>a>ready")" == "c d " && "$(gr held "C>a>x|C>b>x|S>a>running")" == "b:a:x " ]]'
ok "a finished or parked task holds nothing" '[[ "$(gr ready "C>a>x|C>b>x|S>a>done")" == "b c d " && "$(gr ready "C>a>x|C>b>x|S>a>blocked")" == "b c d " ]]'

echo "agent findings"
( mkdir -p "$T/fi/.agent/run/logs/t1" "$T/fi/.agent/run/state"; cd "$T/fi" && git init -q . && cd .agent/run && echo blocked > state/t1
  printf 'OLD ROUND\nVERDICT: REFUTED\n' > logs/t1/skeptic1-r0.md; printf 'NEW ROUND\nVERDICT: NOT_REFUTED\n' > logs/t1/skeptic1-r1.md; printf 'QA\nVERIFY: FAIL\n' > logs/t1/verify-r1.md
  touch -t 202601010000 logs/t1/skeptic1-r0.md; touch -t 202601010001 logs/t1/skeptic1-r1.md; touch -t 202601010002 logs/t1/verify-r1.md )
fi_() { ( cd "$T/fi" && "$R/agent" findings "$@" 2>&1 ); }
ok "lists tickets with their last verdict" 'has "t1 .*blocked .*QA, tour 1 : FAIL" fi_'
ok "shows the last round only" 'has "NEW ROUND" fi_ t1 && has "tour 0 : REFUTED" fi_ t1 && ! has "OLD ROUND" fi_ t1'
ok "--all shows every round" 'has "OLD ROUND" fi_ t1 --all'
ok "an unknown ticket is an error" '! fi_ nope >/dev/null'

# ---------------------------------------------------------------- whole runs ---
TO=""; for t in timeout gtimeout; do command -v $t >/dev/null && TO="$t -k 5 90"; done
mk() { # mk <name> <integration_test> <ids…> → repo on agent/develop, gate 1 passed, local bare remote
  local W="$T/$1" it="$2" id; shift 2; mkdir -p "$W/github.com/acme"; git init -q --bare "$W/github.com/acme/app.git"
  git init -q "$W/app"; cd "$W/app" || exit 1; echo app > README.md; git add -A; git commit -qm init
  git remote add origin "$W/github.com/acme/app.git"; git push -q origin main; git switch -qc agent/develop
  mkdir -p .agent/queue
  printf -- '---\ndecision_gate: approved 2026-01-01 by tester\nintegration_build: true\nintegration_test: %s\nintegration_smoke: true\nworktree_setup: none\npr_mode: ticket\ntracker: off\n---\n' "$it" > .agent/GATES.md
  printf '# D\n\n| id | question | options | default | impact | status | answer |\n|---|---|---|---|---|---|---|\n' > .agent/DECISIONS.md
  printf '# W\n\n| wave | slice | source | status |\n|---|---|---|---|\n| 1 | slice | d | queued |\n' > .agent/WAVES.md
  for id in "$@"; do printf -- '---\nid: %s\ntitle: %s\nrisk: auto\nwave: 1\ndeps:\ngate: test -f src/%s.txt\n---\nx\n' "$id" "$id" "$id" > ".agent/queue/01-$id.md"; done   # the runner only reads [0-9]*.md
  git add -A; git commit -qm queue; : > "$W/stub.log"; : > "$W/stub.log.gh"
}
go() { ( cd "$T/$1/app" && STUB_LOG="$T/$1/stub.log" TICK=1 _CAFFEINATED=1 $TO /bin/bash "$R/autorun-queue.sh" ) > "$T/$1/out.log" 2>&1; echo $? > "$T/$1/rc"; }
( mk a true env key pusher login; go a ) &
( mk b false gates; go b ) &
( mk c true limiter good leaky; go c ) &
( mk s true one two three; cd "$T/s/app" && for i in one two; do sed -i.bak 's/^gate:/touches: src\/shared.txt\'$'\n''gate:/' .agent/queue/01-$i.md; done
  sed -i.bak 's/^gate:/touches: other.txt\'$'\n''gate:/' .agent/queue/01-three.md; rm -f .agent/queue/*.bak; git add -A; git commit -qm touches; go s ) &
regate() { # regate <name> <id> <gate> — <id> lands after "peer", so its gate runs again on the merged result
  mk "$1" true peer "$2"; cd "$T/$1/app" || exit 1
  echo node_modules/ > .gitignore; echo '{"v":1}' > package.json
  sed -i.bak "s#^worktree_setup:.*#worktree_setup: mkdir -p node_modules \&\& cp package.json node_modules/#" .agent/GATES.md
  G="$3" awk '/^gate:/ { print "gate: " ENVIRON["G"]; next } { print }' ".agent/queue/01-$2.md" > x && mv x ".agent/queue/01-$2.md"
  rm -f .agent/*.bak; git add -A; git commit -qm regate; go "$1"; }
( regate p pkg 'cmp package.json node_modules/package.json' ) &
( regate f flaky "case \$PWD in */_integration) test -f $T/f/seen || { touch $T/f/seen; false; } ;; esac" ) &
( regate m clash 'test ! -f src/peer.txt || test -f src/fixed.txt' ) &
( regate z stubborn 'test ! -f src/peer.txt' ) &
( mk d true x; STUB_LOGGED_IN=false go d ) &
wait
rc() { cat "$T/$1/rc"; }; rem() { git -C "$T/$1/github.com/acme/app.git" "${@:2}"; }

echo "run a: four tickets, then the release"
ok "the run finishes" '[[ $(rc a) == 0 ]]'
ok "the release PR opens" 'grep -q "pr create --base main" "$T/a/stub.log.gh"'
ok "it asks for a merge commit" 'grep -q "Create a merge commit" "$T/a/app/.agent/run/logs/release-m1.md"'
ok "a leftover .env.local never reaches the remote" 'has "src/env.txt" rem a log --all --name-only --format= && ! has "\.env" rem a log --all --name-only --format='
ok "a removed key is not in the pushed history" '[[ -n "$(rem a log --all --format=%h -- src/conf.txt)" ]] && ! has sk_live_ rem a log --all -p'
ok "git -C . push by an agent fails" 'grep -q "push rc=[1-9]" "$T/a/stub.log.push" && ! has rogue rem a show-ref'
ok "login words in a transcript do not stop the run" 'grep -q "login intégrée" "$T/a/out.log"'
echo "run b: a ticket rewrites a red gate to true"
ok "GATES.md is unchanged" 'grep -q "^integration_test: false" "$T/b/app/.agent/GATES.md"'
ok "the milestone stays red, no release" '[[ $(rc b) == 3 ]] && ! grep -q "pr create --base main" "$T/b/stub.log.gh"'
echo "run c: an agent that runs out of turns while writing about HTTP 429"
ok "it is parked after two attempts" '[[ $(grep -c "DEV limiter" "$T/c/stub.log") == 2 ]] && grep -q "PARKED limiter" "$T/c/out.log"'
ok "the other ticket lands" 'grep -q "good intégrée" "$T/c/out.log"'
ok "a ticket that keeps its key is parked for that reason, unpushed" 'grep -q "PARKED leaky — secret" "$T/c/out.log" && ! has task/leaky rem c show-ref'
echo "run d: Claude profile not logged in"
ok "preflight refuses, no agent starts" '[[ $(rc d) == 1 ]] && ! grep -q DEV "$T/d/stub.log"'

echo "run s: two tickets that touch the same file, one that does not"
seq_s() { grep -nE '▶ (one|two|three) |✔ (one|two|three) intégrée' "$T/s/out.log" | sed -E 's/.*(▶|✔) ([a-z]+).*/\1\2/' | tr '\n' ' '; }
ok "all three land" '[[ $(rc s) == 0 ]] && [[ $(grep -cE "(one|two|three) intégrée" "$T/s/out.log") -ge 3 ]]'
ok "the second starts only after the first has merged" 'seq_s | grep "▶one.*✔one.*▶two" >/dev/null'
ok "the unrelated one starts in parallel" 'seq_s | grep "▶three.*✔one" >/dev/null'

echo "red only once merged"
ok "a ticket that adds a package: dependencies follow the merge" '[[ $(rc p) == 0 ]] && grep -q "pkg intégrée" "$T/p/out.log" && [[ $(grep -c "DEV pkg" "$T/p/stub.log") == 1 ]]'
ok "a gate red once then green lands, and says so" '[[ $(rc f) == 0 ]] && grep -q "flaky intégrée" "$T/f/out.log" && grep -q "gate instable" "$T/f/out.log" && [[ $(grep -c "DEV flaky" "$T/f/stub.log") == 1 ]]'
ok "a real interaction goes back to the developer, then lands" '[[ $(rc m) == 0 ]] && grep -q "renvoyée au développeur" "$T/m/out.log" && grep -q "clash intégrée" "$T/m/out.log" && ! grep -q PARKED "$T/m/out.log"'
ok "one that cannot be fixed is still parked" '[[ $(rc z) == 3 ]] && grep -q "PARKED stubborn" "$T/z/out.log" && ! grep -q "stubborn intégrée" "$T/z/out.log"'

echo; if (( FAILS )); then echo "$FAILS of $N FAILED"; exit 1; fi; echo "all $N passed"
