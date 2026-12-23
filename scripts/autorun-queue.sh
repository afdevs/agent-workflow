#!/usr/bin/env bash
# autorun-queue.sh — l'orchestrateur d'une petite équipe d'agents, sans surveillance,
# à travers les fenêtres d'usage. Deux modes :
#
#   autorun-queue.sh plan <doc|idée>   l'équipe de planification (lib/plan.sh) :
#       analyste → chercheur → PM (PRD) → UX → architecte (archi + ADR)
#       → planificateur (jalons, épopées, tickets) — questions en UN lot
#   autorun-queue.sh                   la boucle de livraison :
#   porte 1 (avant)  décisions + plan approuvés      → `agent approve`, vérifié ici
#   entre les deux   tout avance au vert, sans humain :
#                      graphe topologique → N worktrees en parallèle → développeur
#                      → gate shell → PR du ticket (brouillon, lié à son issue)
#                      → relecteur(s) qui doivent échouer à réfuter, revue postée sur
#                      le PR → QA de bout en bout (verify:) → PR prêt → merge train
#                      (gate rejoué) → fusion dans la branche d'intégration, issue fermée
#                      → fin de vague : gate d'intégration (build + test + smoke)
#                      → PR de release du jalon vers le tronc, jalon fermé
#                      → enchaînement automatique de la vague suivante
#   porte 2          les PR de release : tu fusionnes quand tu veux, la boucle
#                    n'attend pas
#
# Seule escalade en cours de route : slice-review — une vague qui ne se vérifie pas.
# Le reste (échec, limite d'usage, crash) se gère seul : parking sur
# parked/<id>, sommeil jusqu'au reset, plafonds, reprise des worktrees.
#
# Requiert : bash 3.2+, git, claude ; jq ou python3 ; timeout et GNU date conseillés.

set -uo pipefail

# ─── portability: Linux / macOS / Windows Git Bash ──────────────────────────
# macOS: re-exec under caffeinate so the Mac never sleeps mid-run
if [[ "$(uname)" == "Darwin" && -z "${_CAFFEINATED:-}" ]] && command -v caffeinate >/dev/null; then
  export _CAFFEINATED=1
  exec caffeinate -i "$0" "$@"
fi
# GNU date needed for reset-time parsing; macOS: brew install coreutils → gdate
DATE_BIN="date"; command -v gdate >/dev/null 2>&1 && DATE_BIN="gdate"
GNU_DATE=1; "$DATE_BIN" -u -d "today 12:00" +%s >/dev/null 2>&1 || GNU_DATE=0
# timeout: coreutils (gtimeout on macOS via brew); degrade to no-timeout if absent
TIMEOUT_BIN=""; for _t in timeout gtimeout; do command -v "$_t" >/dev/null 2>&1 && { TIMEOUT_BIN="$_t"; break; }; done
run_to() { local d="$1"; shift; if [[ -n "$TIMEOUT_BIN" ]]; then "$TIMEOUT_BIN" "$d" "$@"; else "$@"; fi; }
# jq: required for github/gitlab modes; optional in local mode
HAS_JQ=1; command -v jq >/dev/null 2>&1 || HAS_JQ=0
# ────────────────────────────────────────────────────────────────────────────

_self="${BASH_SOURCE[0]}"
while [[ -L "$_self" ]]; do _l="$(readlink "$_self")"; [[ "$_l" == /* ]] && _self="$_l" || _self="$(dirname "$_self")/$_l"; done
HERE="$(cd "$(dirname "$_self")" && pwd)"

AGENT_ORIG_PWD="${AGENT_ORIG_PWD:-$PWD}"; export AGENT_ORIG_PWD   # pour les chemins relatifs d'agent plan
# Tout est relatif à la racine du worktree d'intégration, d'où que l'on lance.
_root="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "pas dans un dépôt git" >&2; exit 1; }
cd "$_root" || exit 1
MODE=run
[[ "${1:-}" == plan ]] && { MODE=plan; shift; }

QUEUE_MODE="${QUEUE_MODE:-local}"   # local | github | gitlab
export AGENT_RUN_DIR="$PWD/${STATE_DIR:-.agent/run}"   # état partagé, lisible depuis un worktree de ticket (ratchet)
export PYTHONDONTWRITEBYTECODE=1    # pas de __pycache__ semé par les agents et les gates
QUEUE_DIR="${QUEUE_DIR:-.agent/queue}"
STATE_DIR="${STATE_DIR:-.agent/run}"
INBOX="${INBOX:-.agent/HUMAN-INBOX.md}"
# shellcheck source=lib/common.sh
source "$HERE/lib/common.sh"
# shellcheck source=lib/guards.sh
source "$HERE/lib/guards.sh"

MODEL="${MODEL:-sonnet}"                   # tickets courants : rapide
BEST_MODEL="${BEST_MODEL:-opus}"           # là où la qualité paie : planification, tickets
                                           # review/sensibles, 2e tentative, ticket model: best
MAX_TURNS="${MAX_TURNS:-150}"
MAX_ATTEMPTS="${MAX_ATTEMPTS:-2}"          # per task, before parking it
CONSEC_FAIL_LIMIT="${CONSEC_FAIL_LIMIT:-3}" # consecutive parked tasks -> stop (systemic failure)
RUN_TIMEOUT="${RUN_TIMEOUT:-30m}"
DEFAULT_BACKOFF="${DEFAULT_BACKOFF:-300}"
MAX_BACKOFF="${MAX_BACKOFF:-21600}"
RESET_BUFFER="${RESET_BUFFER:-90}"
ALLOWED_TOOLS="${ALLOWED_TOOLS:-Read,Write,Edit,Glob,Grep,Bash}"
DISALLOWED_TOOLS="${DISALLOWED_TOOLS:-Bash(git push:*),Bash(git filter-repo:*),Bash(git reset:*),Bash(git rebase:*),Bash(rm:*),Bash(supabase:*),WebFetch}"

# ─── parallélisme & intégration ──────────────────────────────────────────────
PARALLEL="${PARALLEL:-4}"                  # tâches simultanées, chacune dans son worktree
[[ "$PARALLEL" =~ ^[1-9][0-9]*$ ]] || { echo "PARALLEL doit être un entier ≥ 1 (reçu : $PARALLEL)" >&2; exit 1; }
GATE_TIMEOUT="${GATE_TIMEOUT:-15m}"
SETUP_TIMEOUT="${SETUP_TIMEOUT:-20m}"      # installation des dépendances d'un worktree
INTEGRATION_TIMEOUT="${INTEGRATION_TIMEOUT:-30m}"
MAX_MERGE_FIXES="${MAX_MERGE_FIXES:-2}"     # gate rouge une fois intégrée → renvoyée au développeur avant parking
MAX_CONFLICT_RETRIES="${MAX_CONFLICT_RETRIES:-1}"  # conflit au merge → relancée sur la nouvelle base
TICK="${TICK:-5}"                          # secondes entre deux tours de l'ordonnanceur
# ─── auto-revue : des sceptiques qui doivent échouer à réfuter ───────────────
SKEPTIC_MODEL="${SKEPTIC_MODEL:-$MODEL}"
SKEPTIC_TURNS="${SKEPTIC_TURNS:-40}"
SKEPTIC_TIMEOUT="${SKEPTIC_TIMEOUT:-15m}"
MAX_REVIEW_ROUNDS="${MAX_REVIEW_ROUNDS:-2}" # tours de correction avant parking avec les constats
# ─── vérification de bout en bout (champ verify:) ────────────────────────────
VERIFY_MODEL="${VERIFY_MODEL:-$MODEL}"
VERIFY_TURNS="${VERIFY_TURNS:-60}"
VERIFY_TIMEOUT="${VERIFY_TIMEOUT:-20m}"
VERIFY_STRICT="${VERIFY_STRICT:-0}"        # 1 : « impossible à exercer ici » compte comme un échec
# ─── enchaînement des vagues ─────────────────────────────────────────────────
CHAIN_MODEL="${CHAIN_MODEL:-$BEST_MODEL}"
CHAIN_TURNS="${CHAIN_TURNS:-120}"
CHAIN_TIMEOUT="${CHAIN_TIMEOUT:-45m}"
REVIEW_TOOLS="Read,Glob,Grep,Bash"         # relecteurs : jamais Write/Edit
# ─── l'équipe de planification (agent plan) ──────────────────────────────────
PLAN_MODEL="${PLAN_MODEL:-$BEST_MODEL}"
PLAN_TURNS="${PLAN_TURNS:-120}"
PLAN_TIMEOUT="${PLAN_TIMEOUT:-45m}"
PLAN_TOOLS="${PLAN_TOOLS:-Read,Write,Edit,Glob,Grep,Bash,WebSearch,WebFetch}"
# Planifier, c'est lire et écrire des documents : ni commit (l'orchestrateur
# commite chaque étape), ni push, ni rien qui réécrive l'historique.
PLAN_DISALLOWED_TOOLS="${PLAN_DISALLOWED_TOOLS:-Bash(git push:*),Bash(git commit:*),Bash(git reset:*),Bash(git rebase:*),Bash(git checkout:*),Bash(git switch:*),Bash(git filter-repo:*),Bash(rm:*),Bash(git rm:*),Bash(supabase:*)}"
PLAN_PHASE=0

if ! resolve_claude_profile; then
  echo "AGENT_CLAUDE_CONFIG_DIR introuvable: $AGENT_CLAUDE_CONFIG_DIR" >&2; exit 1
fi

LOG="$STATE_DIR/queue.log"
OUT_JSON="$STATE_DIR/last.json"
OUT_ERR="$STATE_DIR/last.err"
RL_FILE="$STATE_DIR/rl_until"
WT_ROOT="$(wt_root)"
INT_WT="$WT_ROOT/_integration"
INTEGRATION_BRANCH="$(current_branch)"
RUN_DIR="$STATE_DIR/logs/_orchestrator"
LAST_JSON=""; LAST_ERR=""

mkdir -p "$STATE_DIR"/{state,workers,result,base,attempts,resume,crashes,conflicts,regate,regates,review,verify,indicative,pr,waves,locks,logs} "$RUN_DIR"
[[ -f "$INBOX" ]] || { mkdir -p "$(dirname "$INBOX")"; printf '# Human inbox\n\nTasks the agent could not or must not do.\n\n' > "$INBOX"; }

LOG_TAG=""
log() { printf '[%s] %s%s\n' "$(date -u '+%m-%d %H:%M:%SZ')" "${LOG_TAG:+[$LOG_TAG] }" "$*" | tee -a "$LOG"; }

for b in claude git; do command -v "$b" >/dev/null || { echo "missing: $b" >&2; exit 1; }; done
[[ -z "$TIMEOUT_BIN" ]] && log "⚠ no timeout binary (macOS: brew install coreutils) — stuck agents won't be killed"
(( GNU_DATE )) || log "⚠ no GNU date (macOS: brew install coreutils) — rate-limit sleeps use ${DEFAULT_BACKOFF}s backoff instead of exact reset time"
if (( ! HAS_JQ )); then
  [[ "$QUEUE_MODE" != "local" ]] && { echo "QUEUE_MODE=$QUEUE_MODE requires jq" >&2; exit 1; }
fi
fallback_local() { # fallback_local <reason>
  log "⚠ QUEUE_MODE=$QUEUE_MODE unavailable: $1"
  if [[ -d "$QUEUE_DIR" ]] && [[ -n "$(queue_files)" ]]; then
    log "⚠ FALLING BACK to QUEUE_MODE=local ($QUEUE_DIR/). Issue tracking will NOT be updated this run."
    QUEUE_MODE=local
  else
    echo "QUEUE_MODE=$QUEUE_MODE unavailable ($1) and no local $QUEUE_DIR/ to fall back to." >&2
    echo "Fix: authenticate ('gh auth login' / 'glab auth login'), or re-emit the queue in local mode." >&2
    exit 1
  fi
}

[[ "$MODE" == plan ]] && QUEUE_MODE=local   # le plan émet toujours des fichiers ; le miroir publie
case "$QUEUE_MODE" in
  local)  [[ -d "$QUEUE_DIR" || "$MODE" == plan ]] || { echo "no $QUEUE_DIR — agent plan, or doc-triage, first" >&2; exit 1; } ;;
  github) if ! command -v gh >/dev/null; then fallback_local "gh CLI not installed"
          elif ! gh auth status >/dev/null 2>&1; then fallback_local "gh not authenticated"; fi ;;
  gitlab) if ! command -v glab >/dev/null; then fallback_local "glab CLI not installed"
          elif ! glab auth status >/dev/null 2>&1; then fallback_local "glab not authenticated"; fi ;;
  *) echo "bad QUEUE_MODE: $QUEUE_MODE (local|github|gitlab)" >&2; exit 1 ;;
esac

# Un seul runner par dépôt : deux ordonnanceurs sur le même état se marchent dessus.
if _p="$(runner_pid)" && [[ -n "$_p" && "$_p" != "$$" ]]; then
  echo "un runner tourne déjà sur ce dépôt (pid $_p) — agent status" >&2; exit 1
fi
echo $$ > "$STATE_DIR/runner.pid"

# ---- task source abstraction: local files vs github vs gitlab issues ----
# fetch_tasks: materialize every candidate task as a file in $STATE_DIR/tasks/
# and echo its path + platform ref. Issue modes cache issue number/iid per id.
# Labels agent-auto ET agent-review : les tâches review s'exécutent désormais
# sans humain (sous sceptiques renforcés) ; seules les owner restent à la porte finale.
fetch_tasks() {
  mkdir -p "$STATE_DIR/tasks"
  local label
  case "$QUEUE_MODE" in
    local)
      queue_files ;;
    github)
      for label in agent-auto agent-review; do
        gh issue list --label "$label" --state open --limit 200 \
          --json number,body -q '.[] | @base64' | while read -r row; do
          local n b p
          n=$(echo "$row" | base64 -d | jq -r .number)
          b=$(echo "$row" | base64 -d | jq -r .body)
          p="$STATE_DIR/tasks/gh-$n.md"; printf '%s\n' "$b" > "$p"
          echo "$(fm "$p" id)" > "$STATE_DIR/tasks/ref-gh-$n" 2>/dev/null || true
          echo "$n" > "$STATE_DIR/tasks/num-$(fm "$p" id)" 2>/dev/null || true
          echo "$p"
        done
      done ;;
    gitlab)
      for label in agent-auto agent-review; do
        glab issue list --label "$label" --output json 2>/dev/null \
          | jq -r '.[] | @base64' | while read -r row; do
          local n b p
          n=$(echo "$row" | base64 -d | jq -r .iid)
          b=$(echo "$row" | base64 -d | jq -r .description)
          p="$STATE_DIR/tasks/gl-$n.md"; printf '%s\n' "$b" > "$p"
          echo "$n" > "$STATE_DIR/tasks/num-$(fm "$p" id)" 2>/dev/null || true
          echo "$p"
        done
      done ;;
  esac
}
# Les issues ne se relisent pas à chaque tour (5 s) : liste mise en cache,
# rechargée au démarrage et après l'enchaînement d'une vague.
load_tasks() {
  [[ "$QUEUE_MODE" == local ]] && { TASK_LIST_FILE=""; return 0; }
  fetch_tasks > "$STATE_DIR/tasks.lst.tmp" && mv -f "$STATE_DIR/tasks.lst.tmp" "$STATE_DIR/tasks.lst"
  TASK_LIST_FILE="$STATE_DIR/tasks.lst"
}

issue_num() { cat "$STATE_DIR/tasks/num-$1" 2>/dev/null || true; }

report_parked() { # report_parked <id> <reason> — inbox entry already written
  local n body; n="$(issue_num "$1")"
  [[ -n "$n" ]] || return 0
  # printf, jamais de backticks entre guillemets doubles : ils exécuteraient le log.
  body="$(printf '⏸ Parked: %s\n```\n%s\n```' "$2" "$(tail -n 15 "$OUT_ERR" 2>/dev/null)")"
  case "$QUEUE_MODE" in
    github) gh issue edit "$n" --add-label agent-parked >/dev/null 2>&1
            gh issue comment "$n" --body "$body" >/dev/null ;;
    gitlab) glab issue update "$n" --label agent-parked >/dev/null 2>&1
            glab issue note "$n" -m "$body" >/dev/null ;;
  esac
}

# ------------------------------------------------------------- rate limiting ---
# Le CLI émet un rate_limit_event informatif sur CHAQUE flux, y compris sain :
#   {"type":"rate_limit_event","rate_limit_info":{"status":"allowed",
#    "resetsAt":1788450000,"rateLimitType":"five_hour",...}}
# Chercher le simple mot "rate limit" là-dedans transformait toute sortie non
# nulle — run planté, --max-turns épuisé — en fausse limite d'usage : sommeil
# inutile puis re-course complète, facturée et non décomptée des tentatives.
# On détecte donc l'ÉTAT de la limite, jamais le mot — et le texte n'est cherché
# que dans ce que le CLI dit lui-même (cli_signal), jamais dans la transcription :
# un agent qui code un rate limiter y écrit « 429 Too Many Requests ».
# cli_signal <json> <err> <rc> — le message d'erreur du CLI, et les rate_limit_event.
cli_signal() {
  local last
  grep '"type":"rate_limit_event"' "$1" 2>/dev/null
  last="$(grep '"type":"result"' "$1" 2>/dev/null | tail -n1)"
  if (( HAS_JQ )); then
    printf '%s\n' "$last" | jq -r 'select(.is_error == true)
      | "api_error_status: \(.api_error_status // "-")", (.result // empty), ((.errors // [])[] | tostring)' 2>/dev/null
  elif command -v python3 >/dev/null 2>&1; then
    printf '%s\n' "$last" | python3 -c '
import json,sys
try: d=json.loads(sys.stdin.read())
except Exception: sys.exit()
if d.get("is_error") is True:
    print("api_error_status:", d.get("api_error_status") or "-")
    print(d.get("result") or "")
    for e in d.get("errors") or []: print(e)' 2>/dev/null
  fi
  if (( $3 != 0 )); then grep -v '^[[:space:]]*{' "$1" 2>/dev/null; cat "$2" 2>/dev/null; fi
  return 0
}
is_auth_failure() { # is_auth_failure <signal>
  # (pas de grep -q après un tube : sous pipefail, son arrêt anticipé vaudrait échec)
  grep -v '^{' <<<"$1" | grep -iE 'api_error_status: 401|Not logged in|Please run /login|OAuth token (has )?expired|authentication_error|Invalid API key' >/dev/null
}
RL_EVENT=""      # rate_limit_info fautif repéré par is_rate_limited, s'il y en a
is_rate_limited() {
  local blob="$1" ev st
  RL_EVENT=""
  # 1. signal structuré : un rate_limit_info dont le status n'est ni "allowed"
  #    ni "allowed_warning" (« bientôt la limite » : les appels passent encore)
  while IFS= read -r ev; do
    st=$(grep -oE '"status"[[:space:]]*:[[:space:]]*"[^"]*"' <<<"$ev" \
         | head -n1 | grep -oE '"[^"]*"$' | tr -d '"')
    if [[ -n "$st" && "$st" != allowed* ]]; then RL_EVENT="$ev"; return 0; fi
  done < <(grep -oE '"rate_limit_info"[[:space:]]*:[[:space:]]*\{[^}]*\}' <<<"$blob")
  # 2. message en clair du CLI / de l'API. Volontairement PAS "rate.?limit" :
  #    ce motif matche "rateLimitType", présent dans tout flux sain.
  grep -v '^{' <<<"$blob" | grep -iE "(usage|session|weekly) limit reached|hit your ([a-z0-9-]+ )?limit|\
limit will reset|too many requests|api_error_status: 429" >/dev/null
}
seconds_until_reset() {
  local blob="${RL_EVENT:-$1}" stamp target now epoch
  # 1. le flux porte le reset exact en epoch unix : "resetsAt":1788450000
  #    (pas besoin de GNU date pour ce chemin)
  epoch=$(grep -oE '"resets?_?[Aa]t"[[:space:]]*:[[:space:]]*"?[0-9]{10,13}"?' <<<"$blob" \
          | head -n1 | grep -oE '[0-9]{10,13}')
  if [[ -n "$epoch" ]]; then
    (( ${#epoch} >= 13 )) && epoch=$(( epoch / 1000 ))   # millisecondes → secondes
    now=$(date -u +%s)
    (( epoch > now )) && { echo $(( epoch - now + RESET_BUFFER )); return 0; }
  fi
  # 1b. forme texte du CLI : "Claude AI usage limit reached|1788450000"
  epoch=$(grep -oiE '(limit reached|will reset)[^0-9]{0,4}[0-9]{10,13}' <<<"$1" \
          | head -n1 | grep -oE '[0-9]{10,13}')
  if [[ -n "$epoch" ]]; then
    (( ${#epoch} >= 13 )) && epoch=$(( epoch / 1000 ))
    now=$(date -u +%s)
    (( epoch > now )) && { echo $(( epoch - now + RESET_BUFFER )); return 0; }
  fi
  # 2. repli sur la forme humaine : "resets 5pm" / "resets at 14:30"
  stamp=$(grep -oiE 'resets?[[:space:]]+(at[[:space:]]+)?[0-9]{1,2}(:[0-9]{2})?[[:space:]]*(am|pm)?' <<<"$1" \
          | head -n1 | grep -oiE '[0-9]{1,2}(:[0-9]{2})?[[:space:]]*(am|pm)?$' | tr -d ' ')
  [[ -z "$stamp" ]] && return 1
  # "10am" / "14" → add minutes so date can parse it
  [[ "$stamp" =~ : ]] || stamp="$(sed -E 's/^([0-9]{1,2})/\1:00/' <<<"$stamp")"
  (( GNU_DATE )) || return 1
  target=$("$DATE_BIN" -u -d "today $stamp" +%s 2>/dev/null) || return 1
  now=$("$DATE_BIN" -u +%s); (( target <= now )) && target=$("$DATE_BIN" -u -d "tomorrow $stamp" +%s)
  echo $(( target - now + RESET_BUFFER ))
}
# Pourquoi le CLI s'est arrêté, d'après l'event result : max_turns…
run_failure_reason() { # run_failure_reason [json] — défaut : la dernière course
  local r f="${1:-$OUT_JSON}"
  r=$(grep '"type":"result"' "$f" 2>/dev/null | tail -n1 \
      | grep -oE '"(terminal_reason|subtype)"[[:space:]]*:[[:space:]]*"[^"]+"' \
      | head -n1 | grep -oE '"[^"]+"$' | tr -d '"')
  echo "${r:-inconnu}"
}
sleep_until() {
  local s="$1" end
  (( s > MAX_BACKOFF )) && s=$MAX_BACKOFF
  end=$(( $(date +%s) + s ))
  if (( GNU_DATE )); then
    log "sleeping ${s}s → $("$DATE_BIN" -u -d "@$end" '+%H:%MZ') / $("$DATE_BIN" -d "@$end" '+%H:%M local')"
  else
    log "sleeping ${s}s"
  fi
  # Par pas de 30 s au plus, en relisant l'horloge : une mise en veille du
  # portable ne rallonge pas l'attente.
  local r
  while (( (r = end - $(date +%s)) > 0 )); do sleep $(( r < 30 ? r : 30 )); done
}
# Fenêtre partagée : quand un worker touche la limite, les autres ne relancent
# pas une course vouée au même mur, et l'ordonnanceur ne lance rien de neuf.
note_rate_limit() { # note_rate_limit <secondes>
  local s="$1" upto cur
  (( s > MAX_BACKOFF )) && s=$MAX_BACKOFF
  upto=$(( $(date +%s) + s ))
  lock rl
  cur="$(cat "$RL_FILE" 2>/dev/null || echo 0)"
  (( upto > cur )) && echo "$upto" > "$RL_FILE"
  unlock rl
}
rl_left() { local u; u="$(cat "$RL_FILE" 2>/dev/null || echo 0)"; echo $(( u - $(date +%s) )); }

# Verrous mkdir (portables, flock n'existe pas sur macOS) — tenus quelques ms.
lock() { local d="$STATE_DIR/locks/$1" i=0; while ! mkdir "$d" 2>/dev/null; do sleep 0.2; i=$(( i + 1 )); (( i > 150 )) && { rmdir "$d" 2>/dev/null; i=0; }; done; }
unlock() { rmdir "$STATE_DIR/locks/$1" 2>/dev/null; }

# Durée de chaque phase d'un ticket : journal, résumé, corps du PR.
TIMING_FILE=""
fmt_dur() { local t="$1"; if (( t >= 60 )); then printf '%dm%02d' $(( t / 60 )) $(( t % 60 )); else printf '%ds' "$t"; fi; }
phase_time() { # phase_time <phase> <secondes>
  [[ -n "$TIMING_FILE" ]] && printf '%s %s\n' "$1" "$2" >> "$TIMING_FILE"
  return 0
}
timing_summary() { # timing_summary <fichier> → « dev 4m12 · gate 3s · relecture 2m40 · total 7m »
  [[ -s "$1" ]] || return 0
  awk '{ if (!($1 in t)) o[++n] = $1; t[$1] += $2; s += $2 }
       function f(x) { return x >= 60 ? sprintf("%dm%02d", x / 60, x % 60) : sprintf("%ds", x) }
       END { for (i = 1; i <= n; i++) printf "%s %s · ", o[i], f(t[o[i]]); printf "total %s", f(s) }' "$1"
}

# Le dernier message de l'agent. On le lit plutôt que le flux brut : les verdicts
# d'exemple de la charte, lus par l'agent, transitent dans le flux et seraient
# pris pour le vrai.
result_text() { # result_text <json>
  if (( HAS_JQ )); then
    grep '"type":"result"' "$1" 2>/dev/null | tail -n1 | jq -r '.result // .text // empty' 2>/dev/null
  elif command -v python3 >/dev/null 2>&1; then
    python3 - "$1" <<'PY' 2>/dev/null
import json,sys
out=""
for line in open(sys.argv[1]):
    try: d=json.loads(line)
    except Exception: continue
    if d.get("type")=="result": out=d.get("result") or d.get("text") or ""
print(out)
PY
  fi
}
# Le mot en capitales après « CLÉ: » sur la DERNIÈRE ligne qui le porte.
verdict_of() { # verdict_of <texte> <CLÉ>
  printf '%s\n' "$1" | tr -d '*`' | grep -E "^[[:space:]>]*$2:" | tail -n1 \
    | sed -E "s/^[[:space:]>]*$2:[[:space:]]*([A-Z_]+).*/\1/"
}
verdict_rest() { # verdict_rest <texte> <CLÉ> — ce qui suit le mot du verdict
  printf '%s\n' "$1" | tr -d '*`' | grep -E "^[[:space:]>]*$2:" | tail -n1 \
    | sed -E "s/^[[:space:]>]*$2:[[:space:]]*[A-Z_]+[[:space:]—:-]*//"
}

# ------------------------------------------------------------ une course ---
# run_agent <nom> <cwd> <modèle> <tours> <timeout> <outils> <prompt> [rôle]
#   → code de sortie de claude.
# Le rôle (agents/<rôle>.md) s'ajoute au prompt système : c'est l'identité et la
# méthode de l'agent ; le prompt, lui, porte la tâche.
# Les limites d'usage s'attendent ICI : jamais décomptées des tentatives.
run_agent() {
  local name="$1" cwd="$2" model="$3" turns="$4" tmo="$5" tools="$6" prompt="$7" role="${8:-}"
  local json="$RUN_DIR/$name.json" err="$RUN_DIR/$name.err" rc w left streak=0 combined sys="" dis="$DISALLOWED_TOOLS"
  [[ -n "$role" ]] && sys="$(role_prompt "$role")"
  (( PLAN_PHASE )) && dis="$PLAN_DISALLOWED_TOOLS"
  mkdir -p "$RUN_DIR"
  while :; do
    [[ -f "$STATE_DIR/auth_failed" ]] && return 77
    left="$(rl_left)"; (( left > 0 )) && sleep_until "$left"
    ln -sfn "$PWD/$json" "$STATE_DIR/last.json" 2>/dev/null
    ( cd "$cwd" && block_agent_push && run_to "$tmo" claude -p "$prompt" \
        --model "$model" --output-format stream-json --verbose \
        ${sys:+--append-system-prompt} ${sys:+"$sys"} \
        --allowedTools "$tools" --disallowedTools "$dis" \
        --max-turns "$turns" ) </dev/null >"$json" 2>"$err"
    rc=$?
    LAST_JSON="$json"; LAST_ERR="$err"; OUT_JSON="$json"; OUT_ERR="$err"; LAST_TURNS="$turns"
    combined="$(cli_signal "$json" "$err" "$rc")"
    # Connexion perdue (session expirée la nuit…) : rien à corriger dans le
    # ticket — on arrête tout proprement, sans consommer de tentative.
    if is_auth_failure "$combined"; then
      touch "$STATE_DIR/auth_failed"
      log "✘ connexion Claude perdue ($name) — reconnecte le profil ${CLAUDE_CONFIG_DIR:-par défaut} (claude puis /login), puis agent run"
      return 77
    fi
    if (( rc != 0 )) && is_rate_limited "$combined"; then
      log "usage limit hit ($name)"
      if w=$(seconds_until_reset "$combined"); then
        streak=0
      else
        streak=$(( streak + 1 ))
        w=$(( DEFAULT_BACKOFF * (1 << (streak > 1 ? streak - 1 : 0)) ))
        (( w > MAX_BACKOFF )) && w=$MAX_BACKOFF
        log "reset time unparseable → backoff ${w}s (tentative $streak — s'allonge tant que la limite persiste)"
      fi
      note_rate_limit "$w"
      sleep_until "$w"
      continue                 # a rate limit is not a failed attempt
    fi
    return "$rc"
  done
}
explain_failure() { # explain_failure <rc> <timeout> — pose FAIL_REASON
  FAIL_REASON=""
  if (( $1 == 124 )); then FAIL_REASON="timeout après $2"; log "timeout after $2"; return; fi
  FAIL_REASON="$(run_failure_reason "$LAST_JSON")"
  log "agent exited $1 — $FAIL_REASON"
  case "$FAIL_REASON" in
    max_turns|error_max_turns)
      log "  ↳ limite de ${LAST_TURNS:-?} tours épuisée — ce n'est PAS une limite d'usage ; relever MAX_TURNS / SKEPTIC_TURNS / VERIFY_TURNS / CHAIN_TURNS / PLAN_TURNS selon le rôle" ;;
  esac
}

# --------------------------------------------------------------- worktrees ---
task_branch() { echo "$TASK_PREFIX/$1"; }

# Dépendances d'un worktree : rejouées seulement quand les lockfiles changent.
setup_wt() { # setup_wt <dir>
  local d="$1" cmd fp mk
  cmd="$(worktree_setup_cmd)"; [[ -z "$cmd" ]] && return 0
  mk="$d/$STATE_DIR/.setup"
  fp="$(git -C "$d" ls-files -s -- package.json package-lock.json pnpm-lock.yaml yarn.lock bun.lockb bun.lock 2>/dev/null | git hash-object --stdin)"
  [[ -f "$mk" && "$(cat "$mk")" == "$fp" ]] && return 0
  mkdir -p "$d/$STATE_DIR"
  log "installation ($(basename "$d")) : $cmd"
  if ( cd "$d" && run_to "$SETUP_TIMEOUT" bash -c "$cmd" ) >"$d/$STATE_DIR/setup.log" 2>&1; then
    echo "$fp" > "$mk"; return 0
  fi
  return 1
}
run_gate() { # run_gate <dir> <gate> <log>
  { echo "\$ $2"; ( cd "$1" && run_to "$GATE_TIMEOUT" bash -c "$2" ); } >"$3" 2>&1
}
# Après un gate, le worktree revient exactement à HEAD : le travail de l'agent
# est déjà commité, tout le reste (couverture, snapshots, formatage) est du
# produit de gate — ni à commiter, ni à reprocher au relecteur suivant.
settle_wt() { git -C "$1" reset -q --hard HEAD; git -C "$1" clean -qfd -e "$STATE_DIR" "${ENV_KEEP[@]}"; }
# Un relecteur observe, il ne corrige pas : tout ce qu'il a changé est annulé.
restore_wt() { # restore_wt <wt> <sha-avant> <qui>
  local wt="$1" pre="$2"
  if [[ "$(git -C "$wt" rev-parse HEAD)" == "$pre" ]] \
     && [[ -z "$(git -C "$wt" status --porcelain --untracked-files=normal -- . "${ENV_EXCLUDES[@]}")" ]]; then return 0; fi
  log "⚠ $3 a laissé des modifications dans le worktree — annulées (un relecteur ne corrige pas)"
  git -C "$wt" reset -q --hard "$pre" && git -C "$wt" clean -qfd -e "$STATE_DIR" "${ENV_KEEP[@]}"
}
# L'agent a oublié de commiter : ne rien perdre, et que le sceptique le voie.
# Ce qu'un agent laisse en vrac est commité — sauf les caches et produits de
# build qu'un test ou une commande ont créés (le dépôt n'a pas toujours le
# .gitignore qui les écarterait) : ils n'ont rien à faire sur la branche. Ni les
# .env locaux : ils restent dans le worktree, jamais commités ni poussés.
LEFTOVER_EXCLUDES=(
  ':(exclude,glob)**/__pycache__/**' ':(exclude,glob)**/*.pyc' ':(exclude,glob)**/.pytest_cache/**'
  ':(exclude,glob)**/.mypy_cache/**' ':(exclude,glob)**/.ruff_cache/**' ':(exclude,glob)**/node_modules/**'
  ':(exclude,glob)**/.nyc_output/**' ':(exclude,glob)**/coverage/**' ':(exclude,glob)**/.next/**'
  ':(exclude,glob)**/.turbo/**' ':(exclude,glob)**/.DS_Store' ':(exclude,glob).agent/run/**'
)
commit_leftovers() { # commit_leftovers <wt> <id> <log-erreur>
  [[ -n "$(git -C "$1" status --porcelain --untracked-files=normal)" ]] || return 0
  git -C "$1" add -A -- . "${LEFTOVER_EXCLUDES[@]}" "${ENV_EXCLUDES[@]}" >/dev/null 2>&1
  git -C "$1" diff --cached --quiet && return 0      # rien que des caches : rien à commiter
  if git -C "$1" commit -q -m "wip($2): changements laissés non commités par l'agent" >"$3" 2>&1; then
    log "changements non commités par l'agent → commit wip"; return 0
  fi
  return 1
}
# Le fichier de tâche tel que l'agent le lit, DANS son worktree (local : le
# fichier commité ; issues : une copie sous run/, ignoré par git).
stage_task() { # stage_task <task> <wt> → chemin relatif au worktree
  if [[ "$1" != /* && -f "$2/$1" ]] && cmp -s "$1" "$2/$1"; then echo "$1"; return; fi
  mkdir -p "$2/$STATE_DIR"; cp "$1" "$2/$STATE_DIR/task.md"; echo "$STATE_DIR/task.md"
}
review_package() { # review_package <wt> <base> — commits, fichiers, diff complet
  local ex1=":(exclude)$INBOX" ex2=":(exclude)$STATE_DIR"
  echo "# Review package — $(git -C "$1" rev-parse --abbrev-ref HEAD)"
  echo
  echo "Runner-owned paths are excluded below ($INBOX, $STATE_DIR/)."
  echo; echo "## Commits"; git -C "$1" log --oneline "$2"..HEAD
  echo; echo "## Files changed"; git -C "$1" diff --stat "$2"..HEAD -- . "$ex1" "$ex2"
  echo; echo "## Full diff"; git -C "$1" diff -U10 "$2"..HEAD -- . "$ex1" "$ex2"
}

# Le nombre de sceptiques : explicite (skeptics:), sinon d'après la sensibilité
# (argent, sécurité…) et le risque. Tous doivent échouer à réfuter.
# Le modèle d'un appel : le meilleur quand ça compte, le rapide sinon.
#   ticket model: <x> (best = BEST_MODEL)  >  risk: review ou sensitive:  >
#   2e tentative / 2e correction (le rapide a échoué une fois)  >  défaut du rôle.
task_model() { # task_model <task> <défaut> [n° de tentative ou de tour]
  local m risk sens
  m="$(fm "$1" model)"; risk="$(fm "$1" risk)"; sens="$(fm "$1" sensitive)"
  case "$m" in best) echo "$BEST_MODEL"; return ;; ""|-|auto) ;; *) echo "$m"; return ;; esac
  if [[ "$risk" == review || ( -n "$sens" && "$sens" != - ) ]]; then echo "$BEST_MODEL"; return; fi
  if (( ${3:-1} >= 2 )); then echo "$BEST_MODEL"; return; fi
  echo "$2"
}
skeptic_count() { # skeptic_count <task>
  local n risk sens
  n="$(fm "$1" skeptics)"; risk="$(fm "$1" risk)"; sens="$(fm "$1" sensitive)"
  if ! [[ "$n" =~ ^[0-9]+$ ]]; then
    if [[ -n "$sens" && "$sens" != "-" ]]; then n="$SKEPTICS_SENSITIVE"
    elif [[ "$risk" == review ]]; then n="$SKEPTICS_REVIEW"
    else n="$SKEPTICS_DEFAULT"; fi
  fi
  (( n < 1 )) && n=1; (( n > 5 )) && n=5
  echo "$n"
}
# Une lentille par sceptique : intégrité d'abord, puis chaque sensibilité
# déclarée, puis les cas limites — des angles différents, des angles morts moins corrélés.
skeptic_lenses() { # skeptic_lenses <task> <n>
  local all="integrity" s k=0 out=""
  for s in $(fm "$1" sensitive | tr ',;[:upper:]' '  [:lower:]'); do
    [[ "$s" == "-" ]] && continue
    case " $all " in *" $s "*) ;; *) all="$all $s" ;; esac
  done
  case " $all " in *" edge-cases "*) ;; *) all="$all edge-cases" ;; esac
  while (( k < $2 )); do
    for s in $all; do (( k < $2 )) || break; out="$out $s"; k=$(( k + 1 )); done
  done
  echo "${out# }"
}

# ----------------------------------------------------------------- prompts ---
strip_fm() { awk 'NR == 1 && /^---$/ { fm = 1; next } fm && /^---$/ { fm = 0; next } !fm' "$1"; }
role_prompt() { [[ -f "$AGENTS_DIR/$1.md" ]] && strip_fm "$AGENTS_DIR/$1.md"; }
rules_block() { # les règles communes à l'implémenteur et au correcteur
  local dec="$1"
  if [[ -n "$dec" ]]; then
    cat <<EOF

## Decisions this task depends on (.agent/DECISIONS.md)
$dec

An ANSWERED decision is binding: implement exactly that.
An UNANSWERED decision is neither a blocker nor yours to decide:
- implement the path PARAMETRICALLY: the rule lives in one named, documented
  parameter (config value, constant, strategy) defaulting to the recommended
  default, so the owner's final answer is a one-line change, not a rewrite;
- mark every site that depends on it with a comment
  \`INDICATIVE(<id>): <what is assumed>\`, and name the tests that pin the
  default "... (indicative, <id>)";
- never present the default as the decided rule (docs, UI text, commit message).
EOF
  fi
  cat <<EOF

## Business rules — never guess, never stall
Never invent a business rule (pricing, tax, rounding, eligibility, limits, quotas,
retention, permissions, legally meaningful wording). If you hit one that nothing
above answers: implement it parametrically with the most conservative
placeholder, mark it \`INDICATIVE(NEW): <the question>\`, add to your $PROGRESS
entry one line
  DECISION-NEEDED: <question> | <options> | <your recommended default>
and keep going. A missing rule never stops the task.

## Record
Append to $PROGRESS: what you did, files touched, decisions applied,
indicative points, and anything the next agent needs. Write for someone with
zero memory of this session.

## The only reason to stop early
The task requires something on its NEVER list. Then write the blocker to
$PROGRESS and stop immediately. Do not improvise around it.
EOF
}
# ref: — la page de maquette (ou la section de document) que le ticket réalise.
# Le développeur la reproduit, le relecteur et la QA comparent avec elle.
REF_NOTE=""; TASK_FILE=""
ref_note() { # ref_note <task> <dev|review|qa>
  local r; r="$(fm "$1" ref)"
  [[ -z "$r" || "$r" == - ]] && return 0
  case "$2" in
    dev) cat <<EOF

## Reference — match it
This ticket realises: $r — the owner's prototype (or source section). Open it:
read its HTML/JS, or serve it (python3 -m http.server) and look. Reproduce its
structure, fields, labels, order, actions and states with the project's own
components and conventions. Its data is fake: never copy it into the product.
Logic its scripts fake (totals, filters, statuses, permissions) is a business
rule: the ticket's decisions win where they differ.
EOF
;;
    review) cat <<EOF
- Reference the ticket realises: $r. A field, label, action or state that the
  reference shows, within this ticket's scope, and that is missing or different
  without a decision explaining it, is Blocking. So is fake prototype data
  copied into the product.
EOF
;;
    qa) cat <<EOF
- Reference: $r. Compare the running result with it, side by side: same
  fields, labels, actions, order and states (data will differ: the prototype's
  is fake). A difference the ticket and its decisions do not explain is a FAIL.
EOF
;;
  esac
}
impl_prompt() { # impl_prompt <branche> <task-rel> <gate> <décisions> <notes>
  cat <<EOF
You are running autonomously in a dedicated git worktree — your current
directory — on branch $1. No human will answer questions: never ask for
confirmation, never end by offering to do more. Decide and act.

Your task is defined in: $2
Read it. Do ONLY that task, completely. Verify with its gate: $3
Commit your work on this branch with a descriptive message. Never push and
never switch branches: the orchestrator reviews, integrates and pushes.
$5
EOF
  [[ -n "$REF_NOTE" ]] && printf '%s\n' "$REF_NOTE"
  rules_block "$4"
}
fix_prompt() { # fix_prompt <branche> <task-rel> <gate> <décisions> <constats-rel>
  cat <<EOF
You are running autonomously in a dedicated git worktree — your current
directory — on branch $1. No human will answer questions.

Your task is defined in: $2 (gate: $3)
Your work on it did not survive an independent challenge. The findings are in:
$5
Fix every finding marked Blocking — or, for a failed gate or end-to-end check,
the failure it describes. Change nothing else: Minor findings are recorded on
purpose and are not yours to fix. The task's NEVER list and its decisions bind
you exactly as before. Commit your fixes on this branch; never push.
EOF
  [[ -n "$REF_NOTE" ]] && printf '%s\n' "$REF_NOTE"
  rules_block "$4"
}
skeptic_prompt() { # skeptic_prompt <lens> <k> <n> <task-rel> <gate> <décisions>
  strip_fm "$SKEPTIC_CHARTER"
  cat <<EOF

---

## This challenge
- Skeptic $2 of $3. Your lens: **$1** (see "Lenses" above).
- Task definition: $4
- Review package (commits, changed files, full diff): $STATE_DIR/review/package.md
- Gate that already passed: \`$5\`
- Decisions the task depends on:
${6:-  (none)}
$(ref_note "$TASK_FILE" review)

Other reviewers examine this same worktree AT THE SAME TIME. Do not start
servers on fixed ports; if you run tests and a failure looks environmental
(port in use, lock file, cache clash), rerun that test once before counting it
— an environmental failure is not a finding.

You did not write this code and you owe it nothing. Your entire final response
is saved verbatim as the findings document: write the findings markdown, then
the VERDICT line last, with nothing after it.
EOF
}
verify_prompt() { # verify_prompt <scénario> <task-rel>
  strip_fm "$VERIFY_SKILL_FILE"
  cat <<EOF

---

## This verification — unattended, no human will answer
- Scenario to demonstrate: $1
- Task: $2
$(ref_note "$TASK_FILE" qa)
- You are in the task's git worktree; the code under test is the committed HEAD.
- Observe, never fix: do not modify tracked files and do not commit.

Your entire final response is saved as the verification report. End it with
exactly one VERIFY line, last, as the skill describes.
EOF
}
chain_prompt() { # chain_prompt <vague-précédente> <vague>
  local sd specs=""
  sd="$(policy spec_dir)"
  [[ -n "$sd" ]] && specs="
- The team's specifications are in $sd/ (prd.md, architecture.md, ux.md) and
  the ADRs in $(policy adr_dir docs/adr)/: the wave's scope, its epics ($EPICS)
  and the requirement ids (FR-n) come from there. Tasks carry epic: and covers:."
  [[ -n "$(policy prototype)" ]] && specs="$specs
- The owner's prototype is in $(policy prototype): screens come from it, its data
  is fake. A ticket that builds or changes a screen carries ref: <its page> and
  a verify: scenario."
  cat <<EOF
You are running the doc-triage skill in CHAIN MODE — unattended: no human will
answer. The skill is copied at $STATE_DIR/doc-triage/ (SKILL.md, references/,
assets/). Read SKILL.md, then its "Chain mode" section, and follow it exactly.

- Wave $1 is integrated and verified: integration gate green (build + test + smoke).
- Triage wave $2 as planned in $WAVES, grounded in the repository as it is NOW.$specs
- $DECISIONS: answered decisions bind. You may not ask anything: every new genuine
  decision becomes a new section at the end of it, in the same format as the
  others, with \`Status: deferred\`, an empty \`Answer:\` and a recommended option,
  and the tasks that depend on it list it in \`decisions:\`.
- Emit tasks into $QUEUE_DIR/ with \`wave: $2\`, ids unique across the whole queue.
- Update $WAVES (wave $2 → queued) and append a "Wave $2" section to $PLAN_SUMMARY.
- Commit everything on this branch. Never push.

Finish with exactly one line, last, nothing after it:
CHAIN: QUEUED <n>       n tasks emitted for wave $2
CHAIN: NONE             no planned wave remains
CHAIN: ESCALATE <why>   this slice cannot be triaged without a human (one line why)
EOF
}

# ----------------------------------------------------------------- worker ---
# Un worker = une tâche, dans son worktree, en sous-shell d'arrière-plan. Il ne
# parle à l'orchestrateur que par fichiers : run/result/<id> = « issue␟raison␟constats ».
result() { # result <id> ready|park|requeue <raison> [constats]
  printf '%s%s%s%s%s\n' "$2" "$US" "$3" "$US" "${4:-}" > "$STATE_DIR/result/$1.tmp.$$"
  mv -f "$STATE_DIR/result/$1.tmp.$$" "$STATE_DIR/result/$1"
}

# Les relecteurs en parallèle (voir challenge). → 0 | 1 (CHALLENGE_FINDINGS)
# Un relecteur, en sous-shell : son rapport dans skeptic<k>-r<tour>.md.
skeptic_run() { # skeptic_run <k> <n> <lentille> <tour> <wt> <task-rel> <gate> <décisions>
  local k="$1" n="$2" lens="$3" round="$4" wt="$5" trel="$6" gate="$7" dec="$8" tries=0 rc text
  local out="$RUN_DIR/skeptic$k-r$round.md"
  while :; do
    tries=$(( tries + 1 ))
    run_agent "skeptic$k-r$round" "$wt" "$(task_model "$TASK_FILE" "$SKEPTIC_MODEL")" "$SKEPTIC_TURNS" "$SKEPTIC_TIMEOUT" \
      "$REVIEW_TOOLS" "$(skeptic_prompt "$lens" "$k" "$n" "$trel" "$gate" "$dec")" reviewer
    rc=$?
    text="$(result_text "$LAST_JSON")"
    if (( rc != 0 )) && (( tries < 2 )); then
      explain_failure "$rc" "$SKEPTIC_TIMEOUT"; log "relecteur $k sans verdict — relance"; continue
    fi
    break
  done
  # (pas d'apostrophe dans un ${…:-…} : bash 3.2 y ouvre une quote)
  if [[ -n "$text" ]]; then printf '%s\n' "$text" > "$out"
  else echo "(aucun texte : le relecteur n a pas abouti, rc=$rc)" > "$out"; fi
}
# Les relecteurs travaillent EN PARALLÈLE (lecture seule, même HEAD) : la
# relecture dure autant que le plus lent, pas que leur somme. Tous les constats
# des relecteurs qui réfutent partent ensemble au tour de correction.
challenge() { # challenge <id> <task> <task-rel> <wt> <base> <gate> <décisions> <tour>
  local id="$1" task="$2" trel="$3" wt="$4" base="$5" gate="$6" dec="$7" round="$8"
  local n lenses lens k=0 out text v pre pids="" p bad=0 all="$RUN_DIR/findings-r$8.md"
  n="$(skeptic_count "$task")"; lenses="$(skeptic_lenses "$task" "$n")"
  mkdir -p "$wt/$STATE_DIR/review"
  review_package "$wt" "$base" > "$wt/$STATE_DIR/review/package.md"
  pre="$(git -C "$wt" rev-parse HEAD)"
  log "relecture : $n relecteur(s) en parallèle, modèle $(task_model "$task" "$SKEPTIC_MODEL") — $(echo "$lenses" | tr ' ' ',')"
  for lens in $lenses; do
    k=$(( k + 1 ))
    skeptic_run "$k" "$n" "$lens" "$round" "$wt" "$trel" "$gate" "$dec" &
    pids="$pids $!"
  done
  for p in $pids; do wait "$p"; done
  restore_wt "$wt" "$pre" "les relecteurs"
  : > "$all"; k=0
  for lens in $lenses; do
    k=$(( k + 1 )); out="$RUN_DIR/skeptic$k-r$round.md"
    [[ -s "$out" ]] || echo "(aucun rapport)" > "$out"
    text="$(cat "$out")"
    v="$(verdict_of "$text" VERDICT)"
    ticket_pr_note "$id" "$out" "🔎 Relecteur $k/$n — lentille **$lens** — tour $round : ${v:-aucun verdict lisible (compté comme réfuté)}" review
    if [[ "$v" == NOT_REFUTED ]]; then
      log "✔ relecteur $k/$n ($lens) : non réfutée"
    else
      log "✘ relecteur $k/$n ($lens) : ${v:-aucun verdict lisible → réfutée (fail closed)}"
      bad=$(( bad + 1 ))
      { echo "# Relecteur $k/$n — lentille $lens"; echo; cat "$out"; echo; } >> "$all"
    fi
  done
  if (( bad > 0 )); then CHALLENGE_FINDINGS="$all"; return 1; fi
  echo "$n/$n non réfutée ($(echo "$lenses" | tr ' ' ',')), $round correction(s)" > "$STATE_DIR/review/$id"
  return 0
}

# La vérification de bout en bout du champ verify:. → 0 | 1 (VERIFY_FINDINGS)
verify_e2e() { # verify_e2e <id> <task-rel> <wt> <scénario> <tour>
  local id="$1" trel="$2" wt="$3" scen="$4" round="$5" pre rc text v why out="$RUN_DIR/verify-r$5.md"
  pre="$(git -C "$wt" rev-parse HEAD)"
  log "vérification de bout en bout : $scen"
  run_agent "verify-r$round" "$wt" "$(task_model "$TASK_FILE" "$VERIFY_MODEL")" "$VERIFY_TURNS" "$VERIFY_TIMEOUT" \
    "$REVIEW_TOOLS" "$(verify_prompt "$scen" "$trel")" qa
  rc=$?
  restore_wt "$wt" "$pre" "le vérificateur"
  text="$(result_text "$LAST_JSON")"
  printf '%s\n' "${text:-(aucun rapport, rc=$rc)}" > "$out"
  v="$(verdict_of "$text" VERIFY)"; why="$(verdict_rest "$text" VERIFY)"
  if (( rc != 0 )) && [[ -z "$v" ]]; then
    explain_failure "$rc" "$VERIFY_TIMEOUT"; v=BLOCKED; why="le vérificateur n'a pas abouti ($FAIL_REASON)"
  fi
  ticket_pr_note "$id" "$out" "🧪 QA de bout en bout — tour $round : ${v:-aucun verdict} — scénario : $scen"
  case "$v" in
    PASS) echo "PASS" > "$STATE_DIR/verify/$id"; log "✔ vérifiée de bout en bout"; return 0 ;;
    BLOCKED)
      if ! is_on "$VERIFY_STRICT"; then
        echo "BLOCKED: ${why:-sans raison}" > "$STATE_DIR/verify/$id"
        log "⚠ vérification impossible ici (${why:-?}) — dette signalée à la porte finale"; return 0
      fi ;;
  esac
  log "✘ vérification : ${v:-aucun verdict lisible} ${why:+— $why}"
  VERIFY_FINDINGS="$out"; return 1
}

worker() { # worker <id> <task> <wt>
  local id="$1" task="$2" wt="$3"
  local br gate scen base trel dec notes phase attempt rounds=0 rc findings="" kind="" glog cerr committed
  local t0 m leak=0
  LOG_TAG="$id"; RUN_DIR="$STATE_DIR/logs/$id"; mkdir -p "$RUN_DIR" "$wt/$STATE_DIR" "$STATE_DIR/timing"
  TIMING_FILE="$STATE_DIR/timing/$id"
  br="$(task_branch "$id")"; gate="$(fm "$task" gate)"; scen="$(fm "$task" verify)"
  [[ "$scen" == "-" ]] && scen=""
  base="$(cat "$STATE_DIR/base/$id" 2>/dev/null || git -C "$wt" merge-base HEAD "$INTEGRATION_BRANCH")"
  attempt="$(cat "$STATE_DIR/attempts/$id" 2>/dev/null || echo 0)"
  trel="$(stage_task "$task" "$wt")"
  decisions_block "$task" > "$RUN_DIR/decisions.txt"; dec="$(cat "$RUN_DIR/decisions.txt")"
  TASK_FILE="$task"; REF_NOTE="$(ref_note "$task" dev)"
  if [[ -n "${INDICATIVE_IDS// /}" ]]; then echo "${INDICATIVE_IDS# }" > "$STATE_DIR/indicative/$id"
  else rm -f "$STATE_DIR/indicative/$id"; fi

  t0=$(date +%s)
  if ! setup_wt "$wt"; then
    result "$id" park "installation du worktree en échec ($(worktree_setup_cmd)) — voir $wt/$STATE_DIR/setup.log"; return
  fi
  [[ -n "$(worktree_setup_cmd)" ]] && phase_time install $(( $(date +%s) - t0 ))
  notes=""
  [[ -f "$STATE_DIR/resume/$id" ]] && notes="$notes
This worktree may hold partial work from an interrupted attempt: start with
git status and git log, and build on what is sound."
  git show-ref --verify --quiet "refs/heads/parked/$id" && notes="$notes
A previous attempt was parked on branch parked/$id (see .agent/HUMAN-INBOX.md
for why). Inspect it (git log/diff parked/$id) and reuse what is good."
  git show-ref --verify --quiet "refs/heads/prior/$id" && notes="$notes
A previous attempt conflicted with work integrated meanwhile and was set aside
as prior/$id. Redo it on top of the current code, reusing what still applies."

  # Gate « témoin » sur le code intact, une fois par ticket : rouge AVANT tout
  # travail = des échecs préexistants (tests périmés…) que le ticket n'a pas
  # causés. Le développeur le sait d'emblée, et un parking le dit en clair.
  mkdir -p "$STATE_DIR/baseline"
  if (( attempt == 0 )) && [[ ! -f "$STATE_DIR/baseline/$id" ]] \
     && [[ "$(git -C "$wt" rev-parse HEAD)" == "$base" ]] && [[ -z "$(git -C "$wt" status --porcelain --untracked-files=no)" ]]; then
    t0=$(date +%s)
    if run_gate "$wt" "$gate" "$RUN_DIR/gate-baseline.log"; then
      echo green > "$STATE_DIR/baseline/$id"
      log "gate témoin : déjà vert avant tout travail (il devra le rester)"
    else
      echo red > "$STATE_DIR/baseline/$id"
      log "gate témoin : rouge avant le travail (attendu si le ticket crée ce que le gate vérifie ; sinon, échecs préexistants) — signalé au développeur"
    fi
    settle_wt "$wt"
    phase_time témoin $(( $(date +%s) - t0 ))
  fi
  if [[ "$(cat "$STATE_DIR/baseline/$id" 2>/dev/null)" == red ]]; then
    cp "$RUN_DIR/gate-baseline.log" "$wt/$STATE_DIR/gate-baseline.log" 2>/dev/null
    notes="$notes
Before you changed anything, the gate already FAILED (output:
$STATE_DIR/gate-baseline.log). Part of that may be expected — what this task
creates does not exist yet. Failures unrelated to this task are pre-existing.
Fix them only when they are clearly stale or trivially wrong (say why in the
commit message, never by weakening a test); if fixing one needs a business
decision, write a DECISION-NEEDED line in $PROGRESS and finish your own task."
  fi

  phase=impl
  # Déjà relue, mais rouge une fois fusionnée (voir send_back) : on corrige, on
  # ne réimplémente pas.
  if [[ -s "$STATE_DIR/regate/$id" ]]; then
    findings="$STATE_DIR/regate/$id"; kind="gate rouge une fois intégrée"; phase=fix
  fi
  while :; do
    case "$phase" in
      impl)
        # attempts/<id> compte les tentatives RATÉES : une interruption ou un
        # crash ne consomme rien.
        attempt=$(( attempt + 1 ))
        if (( attempt > MAX_ATTEMPTS )); then
          if (( leak )); then
            result "$id" park "secret dans le diff après $MAX_ATTEMPTS tentatives — cette tentative n'a pas été poussée ; fichiers en cause : $RUN_DIR/gate-*.log (faux positif : secret_allow: dans $GATES)"; return
          fi
          if [[ "$(cat "$STATE_DIR/baseline/$id" 2>/dev/null)" == red ]]; then
            result "$id" park "gate rouge après $MAX_ATTEMPTS tentatives — il l'était déjà avant le ticket : compare $RUN_DIR/gate-baseline.log avec le dernier gate ; ce qui y échouait déjà sans rapport avec le ticket est préexistant (tests périmés…)"; return
          fi
          result "$id" park "failed gate or agent after $MAX_ATTEMPTS attempts"; return
        fi
        m="$(task_model "$task" "$MODEL" "$attempt")"
        log "implémentation (tentative $attempt/$MAX_ATTEMPTS, modèle $m)"
        t0=$(date +%s)
        run_agent "impl-a$attempt" "$wt" "$m" "$MAX_TURNS" "$RUN_TIMEOUT" "$ALLOWED_TOOLS" \
          "$(impl_prompt "$br" "$trel" "$gate" "$dec" "$notes")" developer
        rc=$?; phase_time dev $(( $(date +%s) - t0 ))
        (( rc == 77 )) && { result "$id" requeue "connexion Claude perdue"; return; }
        if (( rc != 0 )); then
          echo "$attempt" > "$STATE_DIR/attempts/$id"
          explain_failure "$rc" "$RUN_TIMEOUT"
          notes="$notes
Your previous attempt on this task ended before finishing ($FAIL_REASON)."
          continue
        fi
        phase=check ;;
      fix)
        rounds=$(( rounds + 1 ))
        if (( rounds > MAX_REVIEW_ROUNDS )); then
          result "$id" park "toujours en échec après $MAX_REVIEW_ROUNDS tour(s) de correction — dernier constat : $kind" "$findings"; return
        fi
        cp "$findings" "$wt/$STATE_DIR/findings.md"
        m="$(task_model "$task" "$MODEL" "$rounds")"
        log "correction (tour $rounds/$MAX_REVIEW_ROUNDS, modèle $m)"
        t0=$(date +%s)
        run_agent "fix-r$rounds" "$wt" "$m" "$MAX_TURNS" "$RUN_TIMEOUT" "$ALLOWED_TOOLS" \
          "$(fix_prompt "$br" "$trel" "$gate" "$dec" "$STATE_DIR/findings.md")" developer
        rc=$?; phase_time correction $(( $(date +%s) - t0 ))
        (( rc == 77 )) && { rounds=$(( rounds - 1 )); result "$id" requeue "connexion Claude perdue"; return; }
        if (( rc != 0 )); then
          explain_failure "$rc" "$RUN_TIMEOUT"
          result "$id" park "le correcteur n'a pas abouti au tour $rounds ($FAIL_REASON)" "$findings"; return
        fi
        phase=check ;;
      check)
        # Worktree « imposé » : l'agent ne quitte pas sa branche.
        if [[ "$(git -C "$wt" symbolic-ref --short -q HEAD)" != "$br" ]]; then
          log "✘ l'agent a quitté sa branche $br — retour forcé"
          git -C "$wt" checkout -q "$br" 2>/dev/null \
            || { result "$id" park "worktree sorti de sa branche $br, retour impossible"; return; }
        fi
        glog="$RUN_DIR/gate-a$attempt-r$rounds.log"
        cerr="$RUN_DIR/leftovers.err"; committed=1; leak=0; t0=$(date +%s)
        if ! commit_leftovers "$wt" "$id" "$cerr"; then
          committed=0
          { echo "Your changes were left uncommitted, and the project's git hooks"
            echo "refused to commit them:"; cat "$cerr"; } > "$glog"
        elif restore_policy "$wt" "$base" "$id"; ! no_secrets "$wt" "$base" "$id" "$glog"; then
          leak=1; log "✘ secret dans le diff — rien n'est poussé (voir $glog)"
        elif t0=$(date +%s); run_gate "$wt" "$gate" "$glog"; then
          phase_time gate $(( $(date +%s) - t0 ))
          settle_wt "$wt"
          log "✔ gate"
          ticket_pr_sync "$id"      # le PR du ticket (brouillon) : la revue s'y affiche
          t0=$(date +%s)
          challenge "$id" "$task" "$trel" "$wt" "$base" "$gate" "$dec" "$rounds"; rc=$?
          phase_time relecture $(( $(date +%s) - t0 ))
          [[ -f "$STATE_DIR/auth_failed" ]] && { result "$id" requeue "connexion Claude perdue"; return; }
          if (( rc == 1 )); then findings="$CHALLENGE_FINDINGS"; kind="sceptique"; phase=fix; continue; fi
          if [[ -n "$scen" ]]; then
            t0=$(date +%s)
            verify_e2e "$id" "$trel" "$wt" "$scen" "$rounds"; rc=$?
            phase_time QA $(( $(date +%s) - t0 ))
            [[ -f "$STATE_DIR/auth_failed" ]] && { result "$id" requeue "connexion Claude perdue"; return; }
            if (( rc == 1 )); then findings="$VERIFY_FINDINGS"; kind="vérification e2e"; phase=fix; continue; fi
          else
            echo "—" > "$STATE_DIR/verify/$id"
          fi
          log "⏱ $(timing_summary "$TIMING_FILE")"
          ticket_pr_ready "$id"
          result "$id" ready "gate, $(cat "$STATE_DIR/review/$id")${scen:+, vérif. e2e $(cat "$STATE_DIR/verify/$id")}"
          return
        fi
        # Gate rouge : à l'implémentation, c'est une tentative ratée ; après une
        # correction, c'est un constat de plus pour le tour suivant. (Si les hooks
        # ont refusé le commit, le travail reste en place pour la tentative suivante.)
        (( committed )) && phase_time gate $(( $(date +%s) - t0 ))
        (( committed )) && settle_wt "$wt"
        mkdir -p "$wt/$STATE_DIR"; cp "$glog" "$wt/$STATE_DIR/gate.log"
        if (( rounds == 0 )); then
          echo "$attempt" > "$STATE_DIR/attempts/$id"
          log "✘ gate failed (attempt $attempt/$MAX_ATTEMPTS)"
          notes="$notes
Your previous attempt failed its gate. Its output is in $STATE_DIR/gate.log."
          phase=impl
        else
          log "✘ gate rouge après la correction $rounds"
          findings="$RUN_DIR/gate-findings-r$rounds.md"; kind="gate"
          { echo "# Gate failed after fix round $rounds — Blocking"; echo
            echo "The gate \`$gate\` must pass. Its output:"; echo; echo '```'; tail -n 80 "$glog"; echo '```'; } > "$findings"
          phase=fix
        fi ;;
    esac
  done
}

# ------------------------------------------------------- orchestrateur : git ---
# .agent/run/ n'est jamais suivi (info/exclude : rien à commiter chez l'utilisateur),
# et PROGRESS.md fusionne en union : N agents y ajoutent en parallèle.
prepare_repo() {
  local gd; gd="$(git rev-parse --git-common-dir)"
  mkdir -p "$gd/info"
  grep -qxF "/$STATE_DIR/" "$gd/info/exclude" 2>/dev/null || echo "/$STATE_DIR/" >> "$gd/info/exclude"
  grep -qxF "$PROGRESS merge=union" "$gd/info/attributes" 2>/dev/null || echo "$PROGRESS merge=union" >> "$gd/info/attributes"
  case "$WT_ROOT/" in "$PWD"/*)   # WT_ROOT forcé dans le dépôt : invisible pour git
    grep -qxF "/${WT_ROOT#"$PWD"/}/" "$gd/info/exclude" || echo "/${WT_ROOT#"$PWD"/}/" >> "$gd/info/exclude" ;;
  esac
  if git ls-files --error-unmatch "$STATE_DIR" >/dev/null 2>&1; then
    log "⚠ $STATE_DIR était suivi par git — retiré de l'index (fichiers conservés)"
    git rm -r -q --cached "$STATE_DIR" >/dev/null 2>&1 || true
  fi
}
# L'orchestrateur commite lui-même ce qu'il écrit dans .agent/ : le checkout
# d'intégration reste propre, et les worktrees voient l'état à jour.
sync_runner_files() { # sync_runner_files <message>
  local p=("$AGENT_DIR")
  [[ -e CONTEXT.md ]] && p+=(CONTEXT.md)
  [[ -n "$(git status --porcelain --untracked-files=all -- "${p[@]}" ":(exclude)$STATE_DIR" 2>/dev/null)" ]] || return 0
  git add -A -- "${p[@]}" ":(exclude)$STATE_DIR" >/dev/null 2>&1
  if git commit -q -m "chore(agent): $1" -- "${p[@]}" ":(exclude)$STATE_DIR" >>"$LOG" 2>&1; then
    log "commit de suivi : $1"
  else
    log "⚠ commit de suivi refusé (hooks ?) — .agent/ reste modifié"
  fi
}
# Toute modification d'un fichier suivi hors .agent/ dans le checkout
# d'intégration vient d'ailleurs que de l'orchestrateur : un agent sorti de son
# worktree, ou un humain. (Les non-suivis — .DS_Store, fichiers d'IDE — ne
# corrompent pas une avance rapide ; une collision de chemin la ferait échouer
# proprement.)
foreign_writes() {
  git status --porcelain --untracked-files=no 2>/dev/null \
    | awk -v ad="$AGENT_DIR/" '{ p = substr($0, 4); gsub(/^"|"$/, "", p) }
                               index(p, ad) != 1 && p != "CONTEXT.md" { print p }' | head -n 10 | tr '\n' ' '
}
# Le worktree d'intégration : détaché, réutilisé (dépendances incluses), jamais
# le checkout de l'utilisateur — un merge raté s'y jette sans reset chez lui.
int_checkout() { # int_checkout <sha>
  if ! git -C "$INT_WT" rev-parse --git-dir >/dev/null 2>&1; then
    git worktree prune
    [[ -e "$INT_WT" ]] && { log "✘ $INT_WT existe mais n'est pas un worktree — déplace-le"; return 1; }
    mkdir -p "$WT_ROOT"
    git worktree add -q --detach "$INT_WT" "$1" >>"$LOG" 2>&1 || return 1
  fi
  git -C "$INT_WT" merge --abort >/dev/null 2>&1
  git -C "$INT_WT" reset -q --hard >/dev/null 2>&1
  git -C "$INT_WT" clean -qfd -e "$STATE_DIR" >/dev/null 2>&1
  git -C "$INT_WT" checkout -q --detach "$1" || return 1
  setup_wt "$INT_WT"
}
# Le merge train, une branche à la fois : fusion dans le worktree d'intégration,
# gate rejoué si d'autres travaux ont atterri entre-temps, puis avance rapide
# du checkout d'intégration. → 0 | 2 conflit | 3 gate intégré rouge | 4 panne
merge_branch() { # merge_branch <branche> <message> <gate|""> <base> <log> [hook-avant-ff]
  local br="$1" msg="$2" gate="$3" base="$4" mlog="$5" hook="${6:-}" head sha try
  for try in 1 2; do
    if [[ "$(current_branch)" != "$INTEGRATION_BRANCH" ]]; then
      log "✘ le checkout du run n'est plus sur $INTEGRATION_BRANCH ($(current_branch || echo détaché)) — rien n'est avancé"
      return 4
    fi
    sync_runner_files "état du run avant intégration de $br"
    head="$(git rev-parse HEAD)"
    int_checkout "$head" || { log "✘ worktree d'intégration inutilisable"; return 4; }
    if ! git -C "$INT_WT" merge -q --no-ff --no-edit -m "$msg" "$br" >"$mlog" 2>&1; then
      git -C "$INT_WT" merge --abort >/dev/null 2>&1
      return 2
    fi
    if [[ -n "$gate" && "$base" != "$head" ]]; then
      log "gate rejoué sur le résultat intégré (du travail a atterri depuis le départ)"
      # La fusion a pu changer les lockfiles (un ticket qui ajoute un paquet) :
      # les dépendances installées avant elle ne suffisent plus.
      if ! setup_wt "$INT_WT"; then
        cp "$INT_WT/$STATE_DIR/setup.log" "$mlog.gate" 2>/dev/null
        log "✘ installation en échec sur le résultat intégré"; return 3
      fi
      # Un rouge ne compte que s'il se répète : base ou ports partagés avec un
      # autre worktree, test instable… Le premier échec reste dans .gate.1.
      if ! run_gate "$INT_WT" "$gate" "$mlog.gate"; then
        cp "$mlog.gate" "$mlog.gate.1"; settle_wt "$INT_WT"
        log "✘ gate rouge sur le résultat intégré — rejoué une fois"
        run_gate "$INT_WT" "$gate" "$mlog.gate" || return 3
        log "⚠ gate instable : rouge puis vert sur le même code (premier échec : $mlog.gate.1)"
      fi
    fi
    sha="$(git -C "$INT_WT" rev-parse HEAD)"
    [[ -n "$hook" ]] && "$hook"
    if git merge -q --ff-only "$sha" >>"$mlog" 2>&1; then return 0; fi
    log "⚠ avance rapide refusée (le checkout d'intégration a bougé ou est sale) — nouvel essai"
  done
  return 4
}

# ----------------------------------------- push contrôlé, PR de ticket ---
# Un ticket = une branche task/<id> = un PR vers la branche d'intégration, ouvert
# en brouillon dès que le gate passe. Le relecteur et la QA y postent leurs
# rapports ; le PR passe « prêt » quand tout est vert, puis le merge train
# l'intègre et le pousse : GitHub le marque fusionné (sa tête est dans la base).
PR_ON=0
start_prs() { # pousse la branche d'intégration : les PR de ticket s'y adossent
  PR_ON=0
  [[ "$PR_MODE_EFF" == off ]] && { log "PR désactivés (pr_mode=off)"; return; }
  pr_platform_init
  if [[ "$_PR_PLATFORM" == none ]]; then
    log "⚠ pr_mode=$PR_MODE_EFF mais pas de gh/glab authentifié pour '$PUSH_REMOTE' — aucun PR, aucun push"; return
  fi
  if push_branch "$INTEGRATION_BRANCH" >>"$LOG" 2>&1; then PR_ON=1; log "branche d'intégration poussée : $PUSH_REMOTE/$INTEGRATION_BRANCH"
  else log "⚠ push de $INTEGRATION_BRANCH impossible — PR désactivés pour ce run"; fi
}
tickets_on() { (( PR_ON )) && [[ "$PR_MODE_EFF" == ticket ]]; }
# La branche d'intégration distante suit la locale : un PR de ticket ne montre
# que son ticket, jamais les commits de suivi de l'orchestrateur.
push_integration() {
  (( PR_ON )) || return 0
  [[ "$(git rev-parse -q --verify "refs/remotes/$PUSH_REMOTE/$INTEGRATION_BRANCH" 2>/dev/null)" == "$(git rev-parse HEAD)" ]] && return 0
  push_branch "$INTEGRATION_BRANCH" >>"$LOG" 2>&1 || log "⚠ push de $INTEGRATION_BRANCH refusé"
}
ticket_pr_body() { # ticket_pr_body <id>
  local id="$1" f n w ep epn ms v d st
  f="$(task_file "$id")"; n="$(issue_num "$id")"; w="$(fm "$f" wave)"; w="${w:-1}"; ep="$(fm "$f" epic)"
  [[ -n "$n" ]] && { echo "Closes #$n"; echo; }
  echo "**$(fm "$f" title)** — \`$f\`"
  echo
  echo "| | |"; echo "|---|---|"
  ms="$(sed -n 2p "$TK_DIR/milestone-$w" 2>/dev/null)"
  echo "| Jalon | ${ms:-M$w — $(wave_slice "$w")} |"
  if [[ -n "$ep" && "$ep" != - ]]; then
    epn="$(cat "$TK_DIR/epic-$ep" 2>/dev/null)"
    echo "| Épopée | ${epn:+#$epn }($ep) |"
  fi
  echo "| Risque | \`$(fm "$f" risk)\`$(v="$(fm "$f" sensitive)"; [[ -n "$v" && "$v" != - ]] && printf ' · sensible : %s' "$v") |"
  echo "| Gate | \`$(fm "$f" gate | sed 's/|/\\|/g')\` |"
  v="$(fm "$f" verify)"; [[ -n "$v" && "$v" != - ]] && echo "| QA e2e (scénario) | $(printf '%s' "$v" | sed 's/|/\\|/g') |"
  v="$(fm "$f" covers)"; [[ -n "$v" && "$v" != - ]] && echo "| Couvre | $v |"
  v="$(fm "$f" ref)"; [[ -n "$v" && "$v" != - ]] && echo "| Maquette | \`$v\` |"
  v="$(timing_summary "$STATE_DIR/timing/$1")"; [[ -n "$v" ]] && echo "| Durées | $v |"
  v=""
  for d in $(fm "$f" decisions | tr ',;' '  '); do
    [[ "$d" == - ]] && continue
    st="$(dec_row "$d" | cut -f2)"
    [[ "$st" == answered ]] && v="$v $d ✔" || v="$v $d ⚠ indicative"
  done
  [[ -n "$v" ]] && echo "| Décisions |$v |"
  [[ -s "$STATE_DIR/review/$id" ]] && echo "| Relecture | $(cat "$STATE_DIR/review/$id") |"
  v="$(cat "$STATE_DIR/verify/$id" 2>/dev/null)"; [[ -n "$v" && "$v" != "—" ]] && echo "| QA e2e | $v |"
  echo
  echo "Pipeline : développeur → gate → relecteur(s) (revues ci-dessous) → QA → merge train vers \`$INTEGRATION_BRANCH\`."
  echo
  echo "_Ouvert et intégré par l'orchestrateur agent-workflow : ce PR se marque fusionné"
  echo "quand le merge train l'intègre. Ta revue se fait sur le PR de release du jalon._"
}
ticket_pr_sync() { # ticket_pr_sync <id> [ready] — pousse task/<id>, ouvre ou met à jour son PR
  tickets_on || return 0
  local id="$1" br body url draft=draft
  [[ "${2:-}" == ready ]] && draft=""
  br="$(task_branch "$id")"
  if ! push_owned_branch "$br" >>"$LOG" 2>&1; then log "⚠ push de $br impossible — PR du ticket non mis à jour"; return 1; fi
  mkdir -p "$STATE_DIR/logs/$id"; body="$STATE_DIR/logs/$id/pr.md"
  ticket_pr_body "$id" > "$body"
  url="$(pr_open "$INTEGRATION_BRANCH" "$br" "[$id] $(fm "$(task_file "$id")" title)" "$body" "$draft")"
  if [[ -z "$url" ]]; then log "⚠ PR non ouvert pour $id"; return 1; fi
  [[ "$(cat "$STATE_DIR/pr/$id" 2>/dev/null)" == "$url" ]] || log "PR du ticket : $url"
  echo "$url" > "$STATE_DIR/pr/$id"
}
ticket_pr_note() { # ticket_pr_note <id> <fichier> <titre> [review]
  tickets_on || return 0
  local url; url="$(cat "$STATE_DIR/pr/$1" 2>/dev/null)"; [[ -n "$url" ]] || return 0
  { echo "### $3"; echo; cat "$2"; } > "$2.pr"
  pr_note "$url" "$2.pr" "${4:-}" || log "⚠ rapport non posté sur $url"
}
ticket_pr_ready() { # tout est vert : PR prêt, statut de commit vert
  tickets_on || return 0
  ticket_pr_sync "$1" ready || return 0
  pr_ready "$(cat "$STATE_DIR/pr/$1")"
  commit_status "$(git rev-parse "$(task_branch "$1")")" success "relecture $(cat "$STATE_DIR/review/$1" 2>/dev/null)"
}
CUR_ID=""
# Juste avant l'avance rapide : le PR doit porter exactement ce qui va atterrir.
report_done() { # report_done <id>
  tickets_on || return 0
  local br; br="$(task_branch "$1")"
  [[ -s "$STATE_DIR/pr/$1" && "$(git rev-parse -q --verify "refs/remotes/$PUSH_REMOTE/$br")" == "$(git rev-parse "$br")" ]] && return 0
  ticket_pr_sync "$1" ready
  return 0
}
_report_hook() { report_done "$CUR_ID"; }
# Juste après : la base distante avance (le PR se marque fusionné), l'issue se ferme.
ticket_landed() { # ticket_landed <id> <résumé>
  local id="$1" n url sha
  url="$(cat "$STATE_DIR/pr/$id" 2>/dev/null)"; sha="$(git rev-parse --short HEAD)"
  push_integration
  n="$(issue_num "$id")"
  case "$QUEUE_MODE" in
    github) [[ -n "$n" ]] && { gh issue comment "$n" --body "✅ Fusionné dans $INTEGRATION_BRANCH @ $sha. $2${url:+ PR: $url}" >/dev/null 2>&1; gh issue close "$n" >/dev/null 2>&1; } ;;
    gitlab) [[ -n "$n" ]] && { glab issue note "$n" -m "✅ Fusionné dans $INTEGRATION_BRANCH @ $sha. $2${url:+ MR: $url}" >/dev/null 2>&1; glab issue close "$n" >/dev/null 2>&1; } ;;
    *) tk_event "$id" done "Fusionné dans \`$INTEGRATION_BRANCH\` @ $sha — $2${url:+ — PR : $url}" ;;
  esac
}
ticket_parked() { # ticket_parked <id> <raison>
  local url br note
  url="$(cat "$STATE_DIR/pr/$1" 2>/dev/null)"; br="$(task_branch "$1")"
  if tickets_on && [[ -n "$url" ]]; then
    mkdir -p "$STATE_DIR/logs/$1"; note="$STATE_DIR/logs/$1/park.md"
    printf '⏸ **Parqué** — %s\n\nLe travail est conservé sur `parked/%s` et sur ce PR. La boucle continue sans lui ; `agent retry %s` le relance après correction.\n' "$2" "$1" "$1" > "$note"
    pr_note "$url" "$note"
    git rev-parse -q --verify "refs/remotes/$PUSH_REMOTE/$br" >/dev/null \
      && commit_status "$(git rev-parse "refs/remotes/$PUSH_REMOTE/$br")" failure "parqué : $2"
  fi
  tk_event "$1" park "$2"
}
# Fin de jalon vérifiée : un instantané <intégration>-m<N> et son PR de release
# vers le tronc. Ce que tu relis est exactement ce qui a été vérifié, même si la
# boucle a continué depuis.
release_open() { # release_open <vague>
  [[ "$PR_MODE_EFF" != off ]] && (( PR_ON )) || return 0
  local w="$1" br="$INTEGRATION_BRANCH-m$1" body url title sl
  push_integration
  git branch -f "$br" HEAD >/dev/null 2>&1 || { log "⚠ instantané $br impossible"; return 1; }
  if ! push_owned_branch "$br" >>"$LOG" 2>&1; then log "⚠ push de $br impossible — pas de PR de release pour M$w"; return 1; fi
  body="$STATE_DIR/logs/release-m$w.md"
  final_pr_body "$(cat "$STATE_DIR/integration.last" 2>/dev/null || echo 'non exécuté')" "$w" > "$body"
  sl="$(wave_slice "$w")"; title="Release M$w${sl:+ — $sl} · $(plan_name)"
  url="$(pr_open "$(trunk_branch)" "$br" "$title" "$body")"
  if [[ -z "$url" ]]; then log "⚠ PR de release M$w non ouvert — corps prêt dans $body"; return 1; fi
  echo "$url" > "$STATE_DIR/pr/_release-$w"
  log "◉ release M$w : $url — à fusionner quand tu veux, la boucle n'attend pas"
  if is_on "$AUTO_MERGE_EFF"; then
    pr_automerge "$url" && log "auto-merge armé sur la release M$w" || log "⚠ auto-merge non armé (protection de branche / plateforme)"
  fi
  return 0
}

# Les DECISION-NEEDED que l'agent a consignés rejoignent le registre, en
# « deferred » : personne ne peut répondre en cours de run, la porte 2 les montrera.
harvest_decisions() { # harvest_decisions <id> <base> <sha>
  local id="$1" k=0 line q o d rid
  while IFS= read -r line; do
    line="${line#*DECISION-NEEDED:}"
    IFS='|' read -r q o d <<<"$line"
    q="$(echo "$q" | sed 's/^ *//; s/ *$//')"; o="$(echo "$o" | sed 's/^ *//; s/ *$//')"; d="$(echo "$d" | sed 's/^ *//; s/ *$//')"
    [[ -z "$q" ]] && continue
    k=$(( k + 1 )); rid="D-$id-$k"
    [[ -n "$(dec_row "$rid")" ]] && continue
    dec_append "$rid" "$q" "${o:-?}" "${d:-?}" "soulevée par $id en cours de run" deferred
    printf '%s\n' "$(cat "$STATE_DIR/indicative/$id" 2>/dev/null) $rid" | sed 's/^ //' > "$STATE_DIR/indicative/$id.tmp" \
      && mv -f "$STATE_DIR/indicative/$id.tmp" "$STATE_DIR/indicative/$id"
    log "décision soulevée → $rid (deferred) : $q"
  done < <(git diff "$2" "$3" -- "$PROGRESS" 2>/dev/null | grep '^+' | grep 'DECISION-NEEDED:')
}
# ---------------------------------------------------- orchestrateur : tâches ---
consec_fails=0
park_task() { # park_task <id> <raison> [constats]
  local id="$1" reason="$2" findings="${3:-}" wt br f title last_err
  wt="$WT_ROOT/$id"; br="$(task_branch "$id")"; f="$(task_file "$id")"; title="$(fm "$f" title)"
  # Rien ne se perd : même le travail non commité part sur parked/<id>. (Le
  # --no-verify ne vaut que pour ce commit de sauvegarde, jamais fusionné.)
  if git -C "$wt" rev-parse --git-dir >/dev/null 2>&1; then
    if [[ -n "$(git -C "$wt" status --porcelain --untracked-files=normal)" ]]; then
      git -C "$wt" add -A >/dev/null 2>&1
      git -C "$wt" commit -q --no-verify -m "wip($id): parqué — travail non commité préservé" >/dev/null 2>&1
    fi
    git worktree remove --force "$wt" >/dev/null 2>&1
  fi
  git show-ref --verify --quiet "refs/heads/$br" && git branch -M "$br" "parked/$id" >/dev/null 2>&1
  rm -f "$STATE_DIR/regate/$id" "$STATE_DIR/regates/$id"
  set_status "$id" blocked
  last_err="$(ls -t "$STATE_DIR/logs/$id"/*.err 2>/dev/null | head -n1)"; OUT_ERR="${last_err:-$OUT_ERR}"
  { echo "## $id — $title"
    echo "- **Reason:** $reason"
    echo "- **Task:** \`$f\`"
    git show-ref --verify --quiet "refs/heads/parked/$id" && echo "- **Work preserved on:** \`parked/$id\` (la branche d'intégration n'a rien reçu)"
    if [[ -n "$findings" && -s "$findings" ]]; then
      echo "- **Constats :** \`$findings\`"
      echo
      sed -n '/^## Findings/,$p' "$findings" | head -n 60
      [[ -n "$(sed -n '/^## Findings/,$p' "$findings")" ]] || head -n 40 "$findings"
    else
      echo "- **Log tail:**"
      echo '```'; tail -n 15 "$OUT_ERR" 2>/dev/null; echo '```'
    fi
    echo
  } >> "$INBOX"
  sync_runner_files "inbox : $id parquée"
  report_parked "$id" "$reason"
  ticket_parked "$id" "$reason"
  log "PARKED $id — $reason"
  consec_fails=$(( consec_fails + 1 ))
}

running_workers() { local f n=0; for f in "$STATE_DIR"/workers/*; do [[ -e "$f" ]] && runner_alive "$(cat "$f")" && n=$(( n + 1 )); done; echo "$n"; }

launch() { # launch <id> <task>
  local id="$1" task="$2" wt br
  wt="$WT_ROOT/$id"; br="$(task_branch "$id")"
  if git -C "$wt" rev-parse --git-dir >/dev/null 2>&1 && [[ "$(git -C "$wt" symbolic-ref --short -q HEAD)" == "$br" ]]; then
    touch "$STATE_DIR/resume/$id"
    log "▶ $id — reprise dans son worktree (travail précédent conservé)"
  else
    [[ -e "$wt" ]] && git worktree remove --force "$wt" >/dev/null 2>&1
    git worktree prune
    git show-ref --verify --quiet "refs/heads/$br" && git branch -M "$br" "prior/$id" >/dev/null 2>&1
    tickets_on && push_integration   # la base du futur PR existe telle quelle côté remote
    mkdir -p "$WT_ROOT"
    if ! git worktree add -q -b "$br" "$wt" HEAD >>"$LOG" 2>&1; then
      park_task "$id" "création du worktree $wt impossible"; return
    fi
    git rev-parse HEAD > "$STATE_DIR/base/$id"
    rm -f "$STATE_DIR/resume/$id"
    log "▶ $id — $(fm "$task" title)   [$wt]"
  fi
  set_status "$id" running
  tk_event "$id" start
  rm -f "$STATE_DIR/result/$id"
  # </dev/null : sinon le worker hérite du flux ready_tasks de la boucle, et
  # le premier `claude -p` lirait les tickets suivants comme suite du prompt.
  ( trap - INT TERM EXIT; worker "$id" "$task" "$wt" ) </dev/null &
  echo $! > "$STATE_DIR/workers/$id"
}

handle_result() { # handle_result <id> [startup]
  local id="$1" res="$STATE_DIR/result/$1" outcome reason findings n
  if [[ ! -f "$res" ]]; then
    if [[ -n "${2:-}" ]]; then        # orchestrateur mort avec lui : pas la faute de la tâche
      set_status "$id" pending; log "↺ $id — reprise après interruption (worktree conservé)"; return
    fi
    n=$(( $(cat "$STATE_DIR/crashes/$id" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$STATE_DIR/crashes/$id"
    if (( n >= 2 )); then park_task "$id" "le worker est mort deux fois sans rendre de résultat"
    else set_status "$id" pending; log "⚠ $id — worker mort sans résultat, reprise"; fi
    return
  fi
  IFS="$US" read -r outcome reason findings < "$res"
  rm -f "$res"
  case "$outcome" in
    ready)   rm -f "$STATE_DIR/regate/$id"; set_status "$id" ready; log "◆ $id prête à intégrer — $reason" ;;
    park)    park_task "$id" "$reason" "$findings" ;;
    requeue) set_status "$id" pending; log "↺ $id remise en attente — $reason" ;;
    *)       set_status "$id" pending; log "⚠ $id — résultat illisible '$outcome', reprise" ;;
  esac
}
reap() {
  local f id pid
  for f in "$STATE_DIR"/workers/*; do
    [[ -e "$f" ]] || continue
    id="${f##*/}"; pid="$(cat "$f")"
    runner_alive "$pid" && continue
    wait "$pid" 2>/dev/null
    rm -f "$f"
    handle_result "$id"
  done
}
# Reprise après crash : les workers encore vivants sont adoptés ; les autres
# rendent leur résultat s'ils l'ont écrit, sinon la tâche reprend dans son worktree.
recover() {
  local sf id pid
  for sf in "$STATE_DIR"/state/*; do
    [[ -f "$sf" && "$(cat "$sf")" == running ]] || continue
    id="${sf##*/}"; pid="$(cat "$STATE_DIR/workers/$id" 2>/dev/null)"
    if [[ -n "$pid" ]] && runner_alive "$pid"; then log "↺ $id — worker toujours vivant (pid $pid), adopté"; continue; fi
    rm -f "$STATE_DIR/workers/$id"
    handle_result "$id" startup
  done
}

# Gate rouge une fois intégrée : le ticket passe seul, pas avec ses voisins. Le
# travail intégré est fusionné dans son worktree et le développeur corrige sur
# place ; gate, relecture et QA suivent comme d'habitude. → 1 : à parquer
send_back() { # send_back <id> <gate> <log-du-gate>
  local id="$1" wt="$WT_ROOT/$1" br head n
  br="$(task_branch "$id")"; head="$(git rev-parse HEAD)"
  n=$(( $(cat "$STATE_DIR/regates/$id" 2>/dev/null || echo 0) + 1 ))
  (( n <= MAX_MERGE_FIXES )) || return 1
  [[ "$(git -C "$wt" symbolic-ref --short -q HEAD 2>/dev/null)" == "$br" ]] || return 1
  if ! git -C "$wt" merge -q --no-edit -m "merge: $INTEGRATION_BRANCH dans $br" "$head" >>"$LOG" 2>&1; then
    git -C "$wt" merge --abort >/dev/null 2>&1; return 1
  fi
  echo "$n" > "$STATE_DIR/regates/$id"
  echo "$head" > "$STATE_DIR/base/$id"     # la relecture ne montre que le diff du ticket
  { echo "# Gate red once merged with the neighbouring tickets — Blocking"; echo
    echo "This ticket passed its gate and its review alone, but the gate fails on top"
    echo "of the work integrated meanwhile. That work is now merged into this branch."
    echo "Find the interaction and fix it, without undoing the other tickets' work or"
    echo "weakening a test. If the gate passes here, look for a flaky test or for state"
    echo "shared with other worktrees (database, ports) and make this ticket robust to it."
    echo; echo "Gate: \`$2\`"; echo; echo '```'; tail -n 80 "$3" 2>/dev/null; echo '```'; } > "$STATE_DIR/regate/$id"
  set_status "$id" pending
  log "↺ gate rouge une fois intégrée — renvoyée au développeur sur la base à jour ($n/$MAX_MERGE_FIXES)"
}

integrate() { # integrate <id> → 0 | 1 (parquée/relancée) | 4 panne systémique
  local id="$1" task br gate base title rc mlog n
  task="$(task_file "$id")"; br="$(task_branch "$id")"; gate="$(fm "$task" gate)"; title="$(fm "$task" title)"
  base="$(cat "$STATE_DIR/base/$id" 2>/dev/null)"; mlog="$STATE_DIR/logs/$id/merge.log"
  mkdir -p "$STATE_DIR/logs/$id"
  CUR_ID="$id"; CUR_SUMMARY="$(cat "$STATE_DIR/review/$id" 2>/dev/null)"
  local LOG_TAG="$id"
  merge_branch "$br" "merge($id): $title" "$gate" "$base" "$mlog" _report_hook; rc=$?
  case "$rc" in
    0)
      set_status "$id" done
      consec_fails=0
      harvest_decisions "$id" "$base" "$br"   # le diff de LA tâche, pas de tout ce qui a atterri
      git worktree remove --force "$WT_ROOT/$id" >/dev/null 2>&1
      git branch -q -d "$br" >/dev/null 2>&1
      rm -f "$STATE_DIR/base/$id" "$STATE_DIR/attempts/$id" "$STATE_DIR/baseline/$id" "$STATE_DIR/resume/$id" "$STATE_DIR/crashes/$id" "$STATE_DIR/conflicts/$id" "$STATE_DIR/regates/$id"
      sync_runner_files "décisions soulevées par $id"
      ticket_landed "$id" "$CUR_SUMMARY"
      log "✔ $id intégrée → $INTEGRATION_BRANCH @ $(git rev-parse --short HEAD)"
      return 0 ;;
    2)
      n=$(( $(cat "$STATE_DIR/conflicts/$id" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$STATE_DIR/conflicts/$id"
      if (( n > MAX_CONFLICT_RETRIES )); then
        park_task "$id" "conflit de fusion persistant avec le travail intégré ($mlog)"
      else
        # Un conflit n'est pas une faute de la tâche : relancée sur la base à jour,
        # l'ancienne tentative gardée en prior/<id>, sans entamer ses tentatives.
        git worktree remove --force "$WT_ROOT/$id" >/dev/null 2>&1
        git branch -M "$br" "prior/$id" >/dev/null 2>&1
        rm -f "$STATE_DIR/base/$id" "$STATE_DIR/attempts/$id" "$STATE_DIR/baseline/$id" "$STATE_DIR/resume/$id"
        set_status "$id" pending
        log "↺ conflit de fusion — relancée sur la base à jour (travail précédent : prior/$id)"
      fi
      return 1 ;;
    3)
      send_back "$id" "$gate" "$mlog.gate" && return 1
      park_task "$id" "gate rouge une fois intégrée — interaction avec une tâche voisine ($mlog.gate)"
      return 1 ;;
    *)
      return 4 ;;
  esac
}
integrate_ready() { # → 1 sur panne systémique
  local id
  for id in $(state_table | awk -F'\t' '$3 == "ready" { print $2 }'); do
    integrate "$id"; [[ $? -eq 4 ]] && return 1
  done
  return 0
}

# ------------------------------------------------- vagues & portes ---
escalate() { # escalate <sujet> <message> — la seule escalade en cours de route
  { echo "## slice-review — $1"
    echo "- **Quand :** $(date '+%F %H:%M')"
    echo "- **Pourquoi :** $2"
    echo "- **Que faire :** corrige (agent status, agent retry <id>, ou un commit sur \`$INTEGRATION_BRANCH\`), puis \`agent run\` — la boucle reprend où elle s'est arrêtée."
    echo
  } >> "$INBOX"
  printf '%s — %s\n' "$1" "$2" > "$STATE_DIR/escalation"
  sync_runner_files "escalade slice-review : $1"
  log "⛔ ESCALADE slice-review — $1 : $2"
}
INTEGRATION_STEPS=0
integration_declared() { local s; for s in build test smoke; do [[ -n "$(policy "integration_$s")" ]] && return 0; done; return 1; }
integration_gate() { # integration_gate <libellé> — build + test + smoke sur la tête d'intégration
  local step cmd fails=0 out="$STATE_DIR/logs/integration-$1.log" done_steps=""
  INTEGRATION_STEPS=0
  int_checkout "$(git rev-parse HEAD)" || { log "✘ worktree d'intégration inutilisable"; return 1; }
  : > "$out"
  for step in build test smoke; do
    cmd="$(policy "integration_$step")"; [[ -z "$cmd" ]] && continue
    INTEGRATION_STEPS=$(( INTEGRATION_STEPS + 1 ))
    echo "### $step: $cmd" >> "$out"
    if ( cd "$INT_WT" && run_to "$INTEGRATION_TIMEOUT" bash -c "$cmd" ) >>"$out" 2>&1; then
      log "  ✔ intégration/$step"; done_steps="$done_steps+$step"
    else
      log "  ✘ intégration/$step : $cmd   (voir $out)"; fails=1
    fi
  done
  if (( INTEGRATION_STEPS == 0 )); then
    echo "non déclaré dans $GATES @ $(git rev-parse --short HEAD)" > "$STATE_DIR/integration.last"
    log "  ⚠ aucun gate d'intégration déclaré dans $GATES — vague non vérifiée de bout en bout"
  elif (( fails )); then
    echo "ROUGE @ $(git rev-parse --short HEAD) — $out" > "$STATE_DIR/integration.last"
  else
    echo "vert (${done_steps#+}) @ $(git rev-parse --short HEAD)" > "$STATE_DIR/integration.last"
  fi
  return "$fails"
}
set_wave_status() { # set_wave_status <vague> <statut> — colonne status de WAVES.md
  [[ -f "$WAVES" ]] || return 0
  awk -F'|' -v w="$1" -v st="$2" 'BEGIN { OFS = "|" }
    /^[ \t]*\|/ {
      if (!hdr) { for (i = 2; i <= NF; i++) { h = tolower($i); gsub(/[ \t]/, "", h); if (h == "wave" || h == "vague" || h == "jalon" || h == "milestone") wc = i; if (h == "status" || h == "statut") sc = i } if (wc && sc) hdr = 1; print; next }
      c = $wc; gsub(/[ \t]/, "", c); sub(/^[Mm]/, "", c); if (c == w) $sc = " " st " "
    }
    { print }' "$WAVES" > "$WAVES.tmp" && mv -f "$WAVES.tmp" "$WAVES"
}
planned_waves() { [[ -f "$WAVES" ]] || { echo 0; return; }; grep -cE '\|[[:space:]]*planned[[:space:]]*\|' "$WAVES" || true; }

# Triage de la vague suivante, sans humain, dans son propre worktree, intégré
# comme n'importe quelle branche. → 0 tâches ajoutées | 1 escalade | 2 rien à trier
CHAIN_REASON=""
chain_next_wave() { # chain_next_wave <vague-vérifiée> <vague>
  local prev="$1" n="$2" br="chain/wave-$2" wt="$WT_ROOT/_chain-$2" base rc text v added bad=""
  local LOG_TAG="chain-$n" RUN_DIR="$STATE_DIR/logs/chain-$n"; mkdir -p "$RUN_DIR"
  [[ -e "$wt" ]] && git worktree remove --force "$wt" >/dev/null 2>&1
  git worktree prune
  git show-ref --verify --quiet "refs/heads/$br" && git branch -M "$br" "prior/$br" >/dev/null 2>&1
  sync_runner_files "avant enchaînement de la vague $n"
  base="$(git rev-parse HEAD)"
  git worktree add -q -b "$br" "$wt" HEAD >>"$LOG" 2>&1 || { CHAIN_REASON="worktree $wt impossible"; return 1; }
  mkdir -p "$wt/$STATE_DIR"; cp -R "$SKILL_DIR" "$wt/$STATE_DIR/doc-triage"
  log "enchaînement : triage non interactif de la vague $n (modèle $CHAIN_MODEL)"
  run_agent "chain" "$wt" "$CHAIN_MODEL" "$CHAIN_TURNS" "$CHAIN_TIMEOUT" "$ALLOWED_TOOLS" "$(chain_prompt "$prev" "$n")" planner
  rc=$?
  text="$(result_text "$LAST_JSON")"; printf '%s\n' "$text" > "$RUN_DIR/chain.md"
  (( rc != 0 )) && explain_failure "$rc" "$CHAIN_TIMEOUT"
  commit_leftovers "$wt" "chain-$n" "$RUN_DIR/leftovers.err" || true
  v="$(verdict_of "$text" CHAIN)"
  case "$v" in
    NONE)
      git worktree remove --force "$wt" >/dev/null 2>&1; git branch -q -D "$br" >/dev/null 2>&1
      log "enchaînement : plus aucune vague à trier"; return 2 ;;
    ESCALATE)
      CHAIN_REASON="le triage de la vague $n demande un humain : $(verdict_rest "$text" CHAIN) (branche $br, rapport $RUN_DIR/chain.md)"
      return 1 ;;
    QUEUED) ;;
    *) CHAIN_REASON="triage de la vague $n sans ligne CHAIN: lisible (rc=$rc, voir $RUN_DIR/chain.md)"; return 1 ;;
  esac
  # Le triage écrit la queue et le registre, jamais la politique des portes.
  restore_policy "$wt" "$base" "chain-$n" "$GATES"
  no_secrets "$wt" "$base" "chain-$n" "$RUN_DIR/secrets.log" || bad="$bad secret dans le diff ($RUN_DIR/secrets.log) ;"
  # La queue émise sans humain passe les mêmes contrôles que celle de la porte 1.
  added="$(git -C "$wt" diff --name-only --diff-filter=A "$base"..HEAD -- "$QUEUE_DIR" | grep -c '\.md$' || true)"
  (( added > 0 )) || bad="$bad aucune tâche ajoutée dans $QUEUE_DIR ;"
  bad="$bad$( cd "$wt" && STATE_DIR="$STATE_DIR/none" TASK_LIST_FILE="" graph validate | awk -F'\t' '$1 == "ERR" { printf " %s ;", $2 }' )"
  bad="$bad$( cd "$wt" && n_open="$(dec_count open)"; (( n_open > 0 )) && printf ' %s décision(s) laissée(s) open (doivent être deferred) ;' "$n_open" )"
  bad="$bad$( cd "$wt" && git diff --name-only --diff-filter=A "$base"..HEAD -- "$QUEUE_DIR" | while read -r f; do
      [[ "$f" == *.md ]] || continue
      r="$(fm "$f" risk)"; [[ "$r" == owner ]] && continue
      [[ -n "$(fm "$f" gate)" ]] || printf ' %s sans gate ;' "$f"
      [[ "$(fm "$f" wave)" == "$n" ]] || printf ' %s hors vague %s ;' "$f" "$n"
    done )"
  if [[ -n "${bad// /}" ]]; then
    CHAIN_REASON="queue de la vague $n refusée :$bad (branche $br)"; return 1
  fi
  merge_branch "$br" "chore(agent): vague $n triée (enchaînement automatique)" "" "$base" "$RUN_DIR/chain-$n-merge.log"; rc=$?
  if (( rc != 0 )); then CHAIN_REASON="intégration du triage de la vague $n impossible (code $rc)"; return 1; fi
  git worktree remove --force "$wt" >/dev/null 2>&1; git branch -q -d "$br" >/dev/null 2>&1
  set_wave_status "$n" queued; sync_runner_files "vague $n en file"
  publish_issues "$base"
  tracker_on && log "tickets de la vague $n publiés sur GitHub : $(tk_sync)"
  load_tasks
  log "enchaînement : vague $n en file ($added tâche(s))"
  return 0
}

# Modes issues : la vague enchaînée a été validée en fichiers ; elle est publiée
# comme le triage l'aurait fait (front-matter en tête du corps, label agent-<risk>).
publish_issues() { # publish_issues <base>
  [[ "$QUEUE_MODE" == local ]] && return 0
  local f id risk title
  git diff --name-only --diff-filter=A "$1"..HEAD -- "$QUEUE_DIR" | while read -r f; do
    [[ "$f" == *.md ]] || continue
    id="$(fm "$f" id)"; risk="$(fm "$f" risk)"; title="$(fm "$f" title)"
    [[ -n "$(issue_num "$id")" ]] && continue
    case "$QUEUE_MODE" in
      github) gh issue create --title "[$id] $title" --label "agent-$risk" --body-file "$f" >>"$LOG" 2>&1 ;;
      gitlab) glab issue create --title "[$id] $title" --label "agent-$risk" --description "$(cat "$f")" >>"$LOG" 2>&1 ;;
    esac || log "⚠ issue non créée pour $id ($f) — la tâche ne sera pas vue en mode $QUEUE_MODE"
  done
}

# Fin de vague : gate d'intégration, puis enchaînement.
# → 0 continuer | 1 escalade (arrêt) | 2 plus rien : porte finale
wave_end() { # wave_end <vague>
  local w="$1" rc
  LOG_TAG=""
  log "▣ vague $w : tout est intégré — gate d'intégration (build + test + smoke)"
  if ! integration_gate "wave-$w"; then
    escalate "vague $w" "gate d'intégration rouge — $(cat "$STATE_DIR/integration.last")"; return 1
  fi
  touch "$STATE_DIR/waves/$w.verified"
  set_wave_status "$w" verified
  sync_runner_files "vague $w vérifiée"
  log "✔ vague $w vérifiée"
  release_open "$w"
  tk_wave_done "$w"
  slice_pause "$w" || return 1               # même si la vague suivante est déjà en file
  [[ -n "$(graph wave)" ]] && return 0      # une vague suivante est déjà en file
  wave_next "$w"
}
# Après une vague vérifiée (à l'instant, ou lors d'un run précédent) : la pause
# unique de slice-review si demandée, sinon l'enchaînement. Mêmes codes que wave_end.
# La seule pause de milieu de run, une fois, après la tranche verticale vérifiée.
slice_pause() { # slice_pause <vague> → 1 = pause posée
  case "$SLICE_REVIEW_EFF" in after-slice|always)
    if ! ls "$STATE_DIR"/waves/*.slice-reviewed >/dev/null 2>&1; then
      touch "$STATE_DIR/waves/$1.slice-reviewed"   # relancer le run vaut accord
      escalate "vague $1" "slice_review=$SLICE_REVIEW_EFF : relis la tranche verticale (agent status, git log), puis agent run pour enchaîner"; return 1
    fi ;;
  esac
  return 0
}
wave_next() { # wave_next <vague-vérifiée>
  local w="$1" rc
  slice_pause "$w" || return 1
  if ! is_on "$AUTO_CHAIN_EFF" || (( $(planned_waves) == 0 )); then return 2; fi
  if ! integration_declared; then
    log "⚠ enchaînement suspendu : sans gate d'intégration, la vague $w n'est pas vérifiée de bout en bout"; return 2
  fi
  chain_next_wave "$w" $(( w + 1 )); rc=$?
  [[ -f "$STATE_DIR/auth_failed" ]] && return 3   # pas une escalade : l'arrêt « connexion » suit
  case "$rc" in
    0) return 0 ;;
    2) return 2 ;;
    *) escalate "vague $(( w + 1 ))" "$CHAIN_REASON"; return 1 ;;
  esac
}
# Porte 2 : les PR de release. En fin de run, le dernier jalon vérifié est
# rafraîchi (commits de suivi compris) et toutes les releases sont rappelées.
final_gate() {
  local lw u body="$STATE_DIR/logs/final-pr.md"
  LOG_TAG=""
  sync_runner_files "fin de run — releases"
  lw="$(ls "$STATE_DIR"/waves/*.verified 2>/dev/null | sed 's|.*/||; s|\.verified$||' | sort -n | tail -n1)"
  if [[ "$PR_MODE_EFF" != off && -n "$lw" ]] && (( PR_ON )); then
    release_open "$lw"
  else
    final_pr_body "$(cat "$STATE_DIR/integration.last" 2>/dev/null || echo 'non exécuté')" > "$body"
    log "◉ PORTE 2 — corps de release prêt dans $body ; agent finish pour ouvrir le PR"
  fi
  for u in "$STATE_DIR"/pr/_release-*; do [[ -f "$u" ]] && log "◉ PORTE 2 — release M${u##*_release-} : $(cat "$u")"; done
  return 0
}

# ---------------------------------------------------------------- main loop ----
on_interrupt() {
  trap - INT TERM
  LOG_TAG=""; log "interrupted"
  local f pid
  for f in "$STATE_DIR"/workers/*; do
    [[ -e "$f" ]] || continue
    pid="$(cat "$f")"; kill_tree "$pid"
    # un worker qui avait déjà rendu son résultat (prête, parquée) le garde
    [[ -f "$STATE_DIR/result/${f##*/}" ]] || result "${f##*/}" requeue "run interrompu"
  done
  rm -f "$STATE_DIR/runner.pid"
  exit 130
}
# Tout l'arbre d'un coup, figé d'abord : un worker tué en dernier aurait le
# temps de relancer un agent orphelin.
tree_pids() { local c; echo "$1"; for c in $(pgrep -P "$1" 2>/dev/null); do tree_pids "$c"; done; }
kill_tree() { local all; all="$(tree_pids "$1")"; kill -STOP $all 2>/dev/null; kill -TERM $all 2>/dev/null; kill -CONT $all 2>/dev/null; }
trap on_interrupt INT TERM
trap 'rm -f "$STATE_DIR/runner.pid"' EXIT

if [[ "$MODE" == plan ]]; then
  # shellcheck source=lib/plan.sh
  source "$HERE/lib/plan.sh"
  plan_main "$@"; exit $?
fi

PR_MODE_EFF="$(pr_mode)"
AUTO_MERGE_EFF="$(setting AUTO_MERGE auto_merge off)"
AUTO_CHAIN_EFF="$(setting AUTO_CHAIN auto_chain on)"
SLICE_REVIEW_EFF="$(setting SLICE_REVIEW slice_review on-failure)"
SKEPTICS_DEFAULT="$(setting SKEPTICS_DEFAULT skeptics_default 1)"
SKEPTICS_REVIEW="$(setting SKEPTICS_REVIEW skeptics_review 2)"
SKEPTICS_SENSITIVE="$(setting SKEPTICS_SENSITIVE skeptics_sensitive 3)"

log "=== queue start | mode=$QUEUE_MODE | model=$MODEL | parallel=$PARALLEL | profile=${CLAUDE_CONFIG_DIR:-default} | claude=$(claude_account) | forge=$(f="$(forge_login 2>/dev/null)"; echo "${f:--}") ==="
[[ -n "$PROFILE_NOTE" ]] && log "$PROFILE_NOTE"
log "intégration : $INTEGRATION_BRANCH → tronc $(trunk_branch) | worktrees : $WT_ROOT | pr=$PR_MODE_EFF auto-merge=$AUTO_MERGE_EFF auto-chain=$AUTO_CHAIN_EFF"

load_tasks
# Préflight : outils, auth, gates, dépendances, décisions — et la porte 1.
if ! preflight >"$RUN_DIR/preflight.txt" 2>&1; then
  cat "$RUN_DIR/preflight.txt"
  log "preflight en échec — rien n'est lancé (détail : agent preflight)"; exit 1
fi
grep -E '⚠' "$RUN_DIR/preflight.txt" | sed 's/^ *//' | while IFS= read -r l; do log "preflight $l"; done
prepare_repo
rm -f "$STATE_DIR/auth_failed"
# Relancer le run vaut réponse à l'escalade : elle se réécrira si la cause demeure.
rm -f "$STATE_DIR/escalation"
inbox_drop slice-review && log "escalade slice-review précédente levée par la relance"
sync_runner_files "synchronise .agent/ au démarrage du run"

# owner → porte finale, une fois. review → exécutable désormais : les anciennes
# mises de côté reviennent dans la boucle (sous sceptiques renforcés).
while IFS="$US" read -r t id risk _ _ f; do
  [[ "$t" == T ]] || continue
  st="$(status_of "$id")"
  case "$risk" in
    owner)
      [[ "$st" == pending ]] || continue
      set_status "$id" needs-human
      printf '## %s — %s\n- **Risk:** owner — porte finale : à faire par toi après le merge, jamais par la boucle\n- **Task:** `%s`\n\n' \
        "$id" "$(fm "$f" title)" "$f" >> "$INBOX" ;;
    review)
      if [[ "$st" == needs-human ]]; then
        set_status "$id" pending; inbox_drop "$id"
        log "↻ $id (review) : plus mise de côté — exécutée sous sceptiques renforcés, jugée à la porte finale"
      fi ;;
  esac
done < <(task_table | as_us)
sync_runner_files "tâches owner reportées à la porte finale"

# Un état non reconnu (écrit à la main, typo…) rend la tâche invisible pour
# l'ordonnanceur tout en comptant comme « prête » dans `agent status` : le signaler.
for sf in "$STATE_DIR"/state/*; do
  [[ -e "$sf" ]] || continue
  is_known_state "$(cat "$sf")" || log "⚠ état inconnu '$(cat "$sf")' pour $(basename "$sf") — tâche ignorée ; corrige $sf"
done

recover
start_prs
if tracker_on; then
  log "tickets publiés sur GitHub (jalons, épopées, sous-issues) : $(tk_sync) nouveau(x)"
fi

STOP_REASON=""; NO_INTEGRATE=0; FINISHED=0
while :; do
  reap
  if (( ! NO_INTEGRATE )); then
    integrate_ready || { NO_INTEGRATE=1; STOP_REASON="${STOP_REASON:-intégration impossible — voir $LOG}"; }
  fi
  if [[ -z "$STOP_REASON" ]]; then
    (( consec_fails >= CONSEC_FAIL_LIMIT )) && STOP_REASON="STOP: $consec_fails consecutive failures — likely systemic; fix and rerun"
    [[ -f "$STATE_DIR/auth_failed" ]] && STOP_REASON="STOP: connexion Claude perdue — reconnecte le profil (claude puis /login), puis agent run"
    fw="$(foreign_writes)"
    if [[ -n "$fw" ]]; then
      NO_INTEGRATE=1
      STOP_REASON="checkout d'intégration modifié hors orchestrateur : $fw"
      escalate "isolation" "${STOP_REASON}— un agent est sorti de son worktree, ou quelqu'un travaille dans le checkout du run"
    fi
  fi
  nw="$(running_workers)"
  if [[ -n "$STOP_REASON" ]]; then
    (( nw == 0 )) && { log "$STOP_REASON"; break; }
    sleep "$TICK"; continue
  fi

  IFS="$TAB" read -r cw wtot wdone wact wready wblk wunk <<<"$(graph wave)"
  if [[ -z "${cw:-}" ]]; then
    (( nw > 0 )) && { sleep "$TICK"; continue; }
    # Toutes les vagues en file sont vérifiées (parfois par un run précédent,
    # arrêté avant d'enchaîner) : enchaîner la suivante s'il en reste une prévue.
    lw="$(ls "$STATE_DIR"/waves/*.verified 2>/dev/null | sed 's|.*/||; s|\.verified$||' | sort -n | tail -n1)"
    if [[ -n "$lw" ]]; then
      LOG_TAG=""; wave_next "$lw"; rc=$?
      case "$rc" in
        0|3) continue ;;
        1) STOP_REASON="escalade slice-review — voir $INBOX"; continue ;;
      esac
    fi
    log "no eligible tasks left"
    final_gate; FINISHED=1; break
  fi
  if (( wdone == wtot )); then
    wave_end "$cw"; rc=$?
    case "$rc" in
      0|3) continue ;;
      2) final_gate; FINISHED=1; break ;;
      *) STOP_REASON="escalade slice-review — voir $INBOX"; continue ;;
    esac
  fi
  if (( wact == 0 && wready == 0 && nw == 0 )); then
    stuck="$(graph blocked | awk -F'\t' '{ printf "%s (derrière %s) ", $1, $2 }')"
    unk=""; (( wunk > 0 )) && unk="— $wunk état(s) inconnu(s) dans $STATE_DIR/state "
    escalate "vague $cw" "la vague ne peut pas se terminer : $wblk tâche(s) parquée(s) ou bloquée(s) ${stuck:+— $stuck}${unk}— la tranche n'est pas vérifiable"
    STOP_REASON="escalade slice-review — voir $INBOX"; continue
  fi
  if (( nw < PARALLEL )) && (( $(rl_left) <= 0 )); then
    while IFS="$TAB" read -r id f; do
      [[ -z "$id" ]] && continue
      (( nw < PARALLEL )) || break
      launch "$id" "$f"
      nw=$(( nw + 1 ))
    done < <(ready_tasks)
  fi
  sleep "$TICK"
done

LOG_TAG=""
log "=== finished ==="
n_state() { grep "$@" "$STATE_DIR"/state/* 2>/dev/null | wc -l | tr -d ' '; }
printf 'done: %s | blocked: %s | needs-human: %s | autres: %s\n' \
  "$(n_state -lx done)" "$(n_state -lx blocked)" "$(n_state -lx needs-human)" \
  "$(n_state -LxE 'pending|running|ready|done|blocked|needs-human')" | tee -a "$LOG"
(( FINISHED )) && exit 0 || exit 3
