# lib/common.sh — partagé par `agent` et `autorun-queue.sh`. Sourcé, jamais exécuté.
#
# Compatible bash 3.2 (le /bin/bash de macOS) : pas de tableaux associatifs, pas
# de `wait -n`, pas de mapfile, jamais "${tableau[@]}" vide sous `set -u`.

[[ -n "${_AGENT_COMMON_LOADED:-}" ]] && return 0
_AGENT_COMMON_LOADED=1

LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WF_HOME="$(cd "$LIB_DIR/../.." && pwd)"   # racine du dépôt agent-workflow
SKILL_DIR="${SKILL_DIR:-$WF_HOME/skills/doc-triage}"
TEMPLATES_DIR="$SKILL_DIR/assets"
SKEPTIC_CHARTER="${SKEPTIC_CHARTER:-$SKILL_DIR/references/skeptic-charter.md}"
VERIFY_SKILL_FILE="${VERIFY_SKILL_FILE:-$WF_HOME/skills/verify/SKILL.md}"

AGENT_DIR="${AGENT_DIR:-.agent}"
QUEUE_DIR="${QUEUE_DIR:-$AGENT_DIR/queue}"
STATE_DIR="${STATE_DIR:-$AGENT_DIR/run}"
INBOX="${INBOX:-$AGENT_DIR/HUMAN-INBOX.md}"
PROGRESS="${PROGRESS:-$AGENT_DIR/PROGRESS.md}"
DECISIONS="${DECISIONS:-$AGENT_DIR/DECISIONS.md}"
GATES="${GATES:-$AGENT_DIR/GATES.md}"
WAVES="${WAVES:-$AGENT_DIR/WAVES.md}"
PLAN_SUMMARY="${PLAN_SUMMARY:-$AGENT_DIR/PLAN-SUMMARY.md}"
QUEUE_MODE="${QUEUE_MODE:-local}"
PUSH_REMOTE="${PUSH_REMOTE:-origin}"
TASK_PREFIX="${TASK_PREFIX:-task}"
# Jamais poussées, jamais cibles d'un run — en plus du tronc détecté.
PROTECTED_BRANCHES="${PROTECTED_BRANCHES:-main master trunk develop dev staging stage production prod release/* hotfix/*}"
# Tout ce que la boucle accepte comme état ; le reste est signalé, jamais deviné.
KNOWN_STATES="pending running ready done blocked needs-human"
TAB="$(printf '\t')"
# `read` fusionne les tabulations consécutives (IFS « blanc ») : un champ vide
# décalerait tous les suivants. Côté bash, on lit donc les tables en US (\037).
US=$'\037'
as_us() { tr '\t' '\037'; }

if [[ -t 1 ]]; then
  c_ok=$'\033[32m'; c_warn=$'\033[33m'; c_err=$'\033[31m'; c_dim=$'\033[2m'; c_b=$'\033[1m'; c_0=$'\033[0m'
else
  c_ok=""; c_warn=""; c_err=""; c_dim=""; c_b=""; c_0=""
fi

# ------------------------------------------------------------- front-matter ---
fm() { # fm <file> <key> — la valeur peut contenir des ':'
  sed -n '2,/^---$/p' "$1" 2>/dev/null | tr -d '\r' | grep -m1 "^$2:" | sed "s/^$2: *//; s/ *\$//"
}

# Politique centrale : front-matter de .agent/GATES.md. Les commentaires de fin
# de ligne (« valeur  # note ») sont tolérés.
policy() { # policy <key> [défaut]
  local v=""
  [[ -f "$GATES" ]] && v="$(fm "$GATES" "$1" | sed -E 's/[[:space:]]+#[[:space:]].*$//')"
  echo "${v:-${2:-}}"
}
# Réglage effectif : variable d'environnement > GATES.md > défaut.
setting() { # setting <VAR_ENV> <clé GATES.md> <défaut>
  local v="${!1:-}"
  [[ -n "$v" ]] || v="$(policy "$2")"
  echo "${v:-$3}"
}
is_on() { case "$(echo "${1:-}" | tr '[:upper:]' '[:lower:]')" in on|1|true|yes|oui) return 0 ;; esac; return 1; }

# ------------------------------------------------------------------ états ---
status_of() { local s="$STATE_DIR/state/$1"; [[ -f "$s" ]] && cat "$s" || echo pending; }
set_status() { # écriture atomique : des lecteurs tournent en parallèle
  mkdir -p "$STATE_DIR/state"
  printf '%s\n' "$2" > "$STATE_DIR/state/$1.tmp.$$" && mv -f "$STATE_DIR/state/$1.tmp.$$" "$STATE_DIR/state/$1"
}
is_known_state() { case " $KNOWN_STATES " in *" $1 "*) return 0 ;; esac; return 1; }

# --- fichiers dérivés : tout changement d'état doit les emmener avec lui ------
inbox_has() { [[ -f "$INBOX" ]] && grep -q "^## $1 " "$INBOX"; }
inbox_drop() { # inbox_drop <id> — retire le bloc de la tâche. 0 si retiré.
  inbox_has "$1" || return 1
  awk -v id="$1" '
    /^```/           { fence = !fence }          # ne pas confondre un ## du log
    !fence && /^## / { drop = (index($0, "## " id " ") == 1) }
    !drop
  ' "$INBOX" > "$INBOX.tmp" && mv "$INBOX.tmp" "$INBOX"
}

# ------------------------------------------------------------------ queue ---
queue_files() { # tous les .md de tâches, à plat ou en sous-dossiers de vagues
  local f
  for f in "$QUEUE_DIR"/[0-9]*.md "$QUEUE_DIR"/*/[0-9]*.md; do [[ -e "$f" ]] && echo "$f"; done
}
# Le runner fixe TASK_LIST_FILE (modes issues : tâches matérialisées dans run/).
# `agent`, lui, retrouve la dernière liste du runner quand la queue est en issues.
task_files() {
  if [[ -n "${TASK_LIST_FILE:-}" && -f "$TASK_LIST_FILE" ]]; then cat "$TASK_LIST_FILE"
  elif [[ -z "${TASK_LIST_FILE+x}" && -s "$STATE_DIR/tasks.lst" && -z "$(queue_files)" ]]; then cat "$STATE_DIR/tasks.lst"
  else queue_files; fi
}
task_file() { # task_file <id> → chemin, vide si inconnu
  task_table | awk -F'\t' -v id="$1" '$2 == id { print $6; exit }'
}

# Une ligne TSV par tâche : T id risk wave deps file. Un seul awk pour toute la
# queue — appelé à chaque tour de boucle, il doit rester bon marché.
task_table() {
  task_files | tr '\n' '\0' | xargs -0 awk '
    function val(line, key) { sub("^" key ":[ ]*", "", line); sub(/[ ]+$/, "", line); return line }
    function out() { if (f != "") printf "T\t%s\t%s\t%s\t%s\t%s\n", id, risk, wave, deps, f }
    FNR == 1 { out(); f = FILENAME; id = risk = wave = deps = ""; stop = 0; next }
    { sub(/\r$/, "") }
    stop { next }
    /^---$/ { stop = 1; next }
    /^id:/   && id == ""   { id = val($0, "id") }
    /^risk:/ && risk == "" { risk = val($0, "risk") }
    /^wave:/ && wave == "" { wave = val($0, "wave") }
    /^deps:/ && deps == "" { deps = val($0, "deps") }
    END { out() }' 2>/dev/null
}
state_table() {
  set -- "$STATE_DIR"/state/*
  [[ -e "$1" ]] || return 0
  awk 'FNR == 1 { n = FILENAME; sub(/.*\//, "", n); if (n !~ /\.tmp\./) printf "S\t%s\t%s\n", n, $0 }' "$@" 2>/dev/null
}
verified_table() {
  local f
  for f in "$STATE_DIR"/waves/*.verified; do [[ -e "$f" ]] && printf 'V\t%s\n' "$(basename "$f" .verified)"; done
}
graph() { # graph validate|ready|wave|blocked|waves — voir lib/graph.awk
  { task_table; state_table; verified_table; } | awk -v mode="$1" -f "$LIB_DIR/graph.awk"
}
ready_tasks() { # "id<TAB>file", chemin critique d'abord
  graph ready | sort -t "$TAB" -k1,1nr -k2,2n | cut -f3,4
}

# ------------------------------------------------- registre des décisions ---
# .agent/DECISIONS.md : tableau(x) markdown. L'en-tête (une colonne « id ») nomme
# les colonnes, dans n'importe quel ordre. Sortie TSV :
#   id status default answer question options impact
dec_table() {
  [[ -f "$DECISIONS" ]] || return 0
  awk -F'|' '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    function get(k) { return (k in col) ? cell[col[k]] : "" }
    { sub(/\r$/, "") }
    !/^[ \t]*\|/ { hdr = 0; next }
    {
      nc = 0
      for (i = 2; i <= NF; i++) cell[++nc] = trim($i)
      if (nc > 0 && cell[nc] == "") nc--
      if (!hdr) {
        delete col
        for (i = 1; i <= nc; i++) {
          h = tolower(cell[i])
          if (h == "id") col["id"] = i
          else if (h ~ /status|statut/) col["status"] = i
          else if (h ~ /default|défaut|defaut/) col["default"] = i
          else if (h ~ /answer|réponse|reponse/) col["answer"] = i
          else if (h ~ /question/) col["question"] = i
          else if (h ~ /option/) col["options"] = i
          else if (h ~ /impact/) col["impact"] = i
        }
        if ("id" in col) hdr = 1
        next
      }
      if (cell[1] ~ /^:?-+:?$/) next
      id = get("id"); if (id == "") next
      printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\n", id, tolower(get("status")), get("default"), get("answer"), get("question"), get("options"), get("impact")
    }' "$DECISIONS"
}
dec_row() { dec_table | awk -F'\t' -v id="$1" '$1 == id { print; exit }'; }
dec_count() { dec_table | awk -F'\t' -v s="$1" '$2 == s { n++ } END { print n + 0 }'; }

# Le bloc « décisions » d'une tâche, tel que l'agent le lit dans son prompt.
# Une décision répondue lie ; une non répondue s'implémente PARAMÉTRIQUEMENT.
decisions_block() { # decisions_block <task-file> → texte ; INDICATIVE_IDS = ids non répondus
  local ids d row st def ans q opts
  INDICATIVE_IDS=""
  ids="$(fm "$1" decisions | tr ',;' '  ')"
  for d in $ids; do
    [[ "$d" == "-" ]] && continue
    row="$(dec_row "$d")"
    if [[ -z "$row" ]]; then
      echo "- $d: ABSENTE du registre .agent/DECISIONS.md — traite-la comme non répondue, sans défaut."
      INDICATIVE_IDS="$INDICATIVE_IDS $d"; continue
    fi
    IFS="$US" read -r _ st def ans q opts _ <<<"$(printf '%s' "$row" | as_us)"
    if [[ "$st" == "answered" ]]; then
      echo "- $d ANSWERED — ${q}"
      echo "    Binding answer: ${ans:-$def (recommended default, accepted)}"
    else
      echo "- $d UNANSWERED (${st:-open}) — ${q}"
      echo "    Options: ${opts:-?} | Recommended default: ${def:-none given}"
      INDICATIVE_IDS="$INDICATIVE_IDS $d"
    fi
  done
}

# --------------------------------------------------------- profil Claude ---
# Par défaut : le profil par défaut de Claude Code, quel que soit le
# CLAUDE_CONFIG_DIR exporté par le shell appelant — une boucle non surveillée
# doit dépendre de sa config, pas du terminal qui la lance. AGENT_CLAUDE_CONFIG_DIR
# permet d'en choisir explicitement un autre (ex. ~/.claude-work) : c'est le seul
# moyen d'épingler le compte dont le quota sera dépensé, et donc la dashboard à
# surveiller.
resolve_claude_profile() { # → 1 si AGENT_CLAUDE_CONFIG_DIR est invalide ; pose PROFILE_NOTE
  PROFILE_NOTE=""
  if [[ -n "${AGENT_CLAUDE_CONFIG_DIR:-}" ]]; then
    [[ -d "$AGENT_CLAUDE_CONFIG_DIR" ]] || return 1
    export CLAUDE_CONFIG_DIR="$AGENT_CLAUDE_CONFIG_DIR"
  else
    # Ne pas hériter en silence : le shell qui lance la boucle est souvent une
    # session Claude Code, qui exporte son propre CLAUDE_CONFIG_DIR.
    [[ -n "${CLAUDE_CONFIG_DIR:-}" ]] && PROFILE_NOTE="⚠ CLAUDE_CONFIG_DIR=$CLAUDE_CONFIG_DIR hérité du shell — ignoré, profil par défaut utilisé (AGENT_CLAUDE_CONFIG_DIR pour l'épingler)"
    unset CLAUDE_CONFIG_DIR
  fi
  return 0
}
claude_account() { # -> "email (org)" | "unknown"
  local j mail org
  j="${CLAUDE_CONFIG_DIR:+$CLAUDE_CONFIG_DIR/}"; j="${j:-$HOME/}.claude.json"
  [[ -r "$j" ]] || { echo unknown; return; }
  # .claude.json est pretty-printed : tolérer les espaces autour du ':'
  mail=$(grep -oE '"emailAddress"[[:space:]]*:[[:space:]]*"[^"]*"'     "$j" | head -n1 | cut -d'"' -f4)
  org=$( grep -oE '"organizationName"[[:space:]]*:[[:space:]]*"[^"]*"' "$j" | head -n1 | cut -d'"' -f4)
  echo "${mail:-unknown}${org:+ ($org)}"
}

# -------------------------------------------------------------------- git ---
repo_root() { git rev-parse --show-toplevel 2>/dev/null; }
current_branch() { git symbolic-ref --quiet --short HEAD 2>/dev/null; }
trunk_branch() {
  local t; t="$(policy trunk)"
  [[ -n "$t" ]] && { echo "$t"; return; }
  t="$(git symbolic-ref --quiet --short "refs/remotes/$PUSH_REMOTE/HEAD" 2>/dev/null)"
  [[ -n "$t" ]] && { echo "${t#"$PUSH_REMOTE"/}"; return; }
  for t in main master; do git show-ref --verify --quiet "refs/heads/$t" && { echo "$t"; return; }; done
  echo main
}
is_protected_branch() { # motifs glob, jamais développés sur le système de fichiers
  local b="$1" p
  [[ "$b" == "$(trunk_branch)" ]] && return 0
  while IFS= read -r p; do
    [[ -n "$p" ]] || continue
    # shellcheck disable=SC2053  # motif voulu : release/* etc.
    [[ "$b" == $p ]] && return 0
  done < <(printf '%s' "$PROTECTED_BRANCHES" | tr ' ' '\n')
  return 1
}
# Le SEUL chemin de push du workflow — l'orchestrateur, jamais un agent (git push
# reste dans DISALLOWED_TOOLS). Jamais de force, jamais une branche protégée.
push_branch() { # push_branch <branche>  → 0 | 2 protégée | 3 pas de remote | autre : échec git
  local b="$1"
  is_protected_branch "$b" && { echo "push refusé : '$b' est protégée (tronc / PROTECTED_BRANCHES)" >&2; return 2; }
  git remote get-url "$PUSH_REMOTE" >/dev/null 2>&1 || return 3
  git push --quiet "$PUSH_REMOTE" "refs/heads/$b:refs/heads/$b" 2>&1   # sans '+' : jamais forcé
}
runner_pid() { # pid du runner de CE dépôt s'il tourne, vide sinon
  local p; p="$(cat "$STATE_DIR/runner.pid" 2>/dev/null)"
  [[ -n "$p" ]] && kill -0 "$p" 2>/dev/null && echo "$p"
}

# -------------------------------------------------------------- PR / MR ---
# github | gitlab | none — d'après le remote, CLI authentifiée requise. Calculé
# une fois dans le shell courant (pr_platform_init) : `gh auth status` coûte un
# aller-retour réseau, et un cache posé dans un $(…) meurt avec le sous-shell.
_PR_PLATFORM=""
pr_platform_init() {
  [[ -n "$_PR_PLATFORM" ]] && return 0
  local url; url="$(git remote get-url "$PUSH_REMOTE" 2>/dev/null)"
  _PR_PLATFORM=none
  case "$url" in
    *github*) command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1 && _PR_PLATFORM=github ;;
    *gitlab*) command -v glab >/dev/null 2>&1 && glab auth status >/dev/null 2>&1 && _PR_PLATFORM=gitlab ;;
  esac
  return 0
}
pr_platform() { pr_platform_init; echo "$_PR_PLATFORM"; }
pr_open() { # pr_open <base> <head> <titre> <fichier-corps> [draft] → URL ; idempotent
  local base="$1" head="$2" title="$3" body="$4" draft="${5:-}" url
  case "$(pr_platform)" in
    github)
      url="$(gh pr list --head "$head" --base "$base" --state open --json url -q '.[].url' 2>/dev/null | head -n1)"
      if [[ -n "$url" ]]; then
        gh pr edit "$url" --body-file "$body" >/dev/null 2>&1
        echo "$url"; return 0
      fi
      gh pr create --base "$base" --head "$head" --title "$title" --body-file "$body" \
        ${draft:+--draft} 2>/dev/null | grep -oE 'https?://[^ ]+' | tail -n1 ;;
    gitlab)
      glab mr create --source-branch "$head" --target-branch "$base" --title "$title" \
        --description "$(cat "$body")" ${draft:+--draft} --yes 2>/dev/null \
        | grep -oE 'https?://[^ ]+' | tail -n1 ;;
    *) return 1 ;;
  esac
}
pr_automerge() { # pr_automerge <url> — fusion auto une fois les checks/revues requis verts
  case "$(pr_platform)" in
    github) gh pr merge "$1" --auto --merge >/dev/null 2>&1 ;;
    *) return 1 ;;
  esac
}

# -------------------------------------------------------------- worktrees ---
wt_root() { local r; r="$(repo_root)"; echo "${WT_ROOT:-$(dirname "$r")/.agent-worktrees/$(basename "$r")}"; }
# Installation des dépendances d'un worktree neuf. GATES.md « worktree_setup: »
# gagne ; sinon déduite du lockfile ; « none » désactive.
worktree_setup_cmd() {
  local c; c="$(policy worktree_setup)"
  if [[ -n "$c" ]]; then [[ "$c" == none ]] && echo "" || echo "$c"; return; fi
  if   [[ -f pnpm-lock.yaml ]];                then echo "pnpm install --frozen-lockfile --prefer-offline"
  elif [[ -f yarn.lock ]];                     then echo "yarn install --frozen-lockfile"
  elif [[ -f bun.lockb || -f bun.lock ]];      then echo "bun install --frozen-lockfile"
  elif [[ -f package-lock.json ]];             then echo "npm ci --prefer-offline --no-audit --no-fund"
  fi
}

# ------------------------------------------------------------------ gates ---
# Commandes d'un gate introuvables d'ici (heuristique : n'échoue jamais un run,
# un script peut être créé par une tâche amont).
gate_unresolved() { # gate_unresolved <gate> → " cmd1 npm:script2" ou vide
  local gate="$1" seg w s out=""
  while IFS= read -r seg; do
    set -f; set -- $seg; set +f
    while [[ $# -gt 0 ]]; do
      case "$1" in *=*|'!'|'('|'{'|time|env|exec|command) shift ;; *) break ;; esac
    done
    w="${1:-}"; [[ -z "$w" ]] && continue
    case "$w" in
      ./*|../*|/*) [[ -e "$w" ]] || out="$out $w" ;;
      npm|pnpm|yarn|bun)
        command -v "$w" >/dev/null 2>&1 || { out="$out $w"; continue; }
        s=""
        case "${2:-}" in
          test|t) s=test ;;
          run|run-script) s="${3:-}" ;;
          install|ci|i|exec|x|dlx|-*|"") s="" ;;
          *) [[ "$w" != npm ]] && s="$2" ;;
        esac
        [[ "$w" == bun && "${2:-}" == test ]] && s=""
        if [[ -n "$s" && -f package.json ]]; then
          if command -v jq >/dev/null 2>&1; then
            jq -e --arg s "$s" '.scripts[$s] // empty' package.json >/dev/null 2>&1 || out="$out $w:$s"
          else
            grep -qE "\"$s\"[[:space:]]*:" package.json || out="$out $w:$s"
          fi
        fi ;;
      test|'['|true|false|cd|echo|printf|exit|bash|sh) ;;
      *) command -v "$w" >/dev/null 2>&1 || out="$out $w" ;;
    esac
  done < <(printf '%s\n' "$gate" | awk '{ gsub(/&&|\|\||;|\|/, "\n"); print }')
  echo "$out"
}

# -------------------------------------------------------------- preflight ---
# Une seule fonction, deux appelants : `agent preflight` (lecture) et le runner
# (refuse de démarrer sur ✘). PF_MODE=approve saute les vérifs que la porte 1
# elle-même va satisfaire.
pf() { # pf ok|warn|fail <message>
  case "$1" in
    ok)   printf '  %s✔%s %s\n' "$c_ok" "$c_0" "$2" ;;
    warn) printf '  %s⚠%s %s\n' "$c_warn" "$c_0" "$2"; PF_WARN=$(( PF_WARN + 1 )) ;;
    fail) printf '  %s✘%s %s\n' "$c_err" "$c_0" "$2"; PF_FAIL=$(( PF_FAIL + 1 )) ;;
  esac
}
preflight() {
  PF_FAIL=0; PF_WARN=0
  local mode="${PF_MODE:-run}" b n line kind msg t id risk gate f unres br dirty wtr plat
  local tasks_tsv; tasks_tsv="$(task_table)"

  echo "${c_b}Outils${c_0}"
  for b in claude git awk; do
    if command -v "$b" >/dev/null 2>&1; then pf ok "$b"; else pf fail "$b introuvable"; fi
  done
  # Les verdicts des sceptiques et du vérificateur se lisent dans l'event JSON
  # « result » : sans jq ni python3, tout serait lu comme réfuté (fail closed).
  if command -v jq >/dev/null 2>&1; then pf ok jq
  elif [[ "$QUEUE_MODE" != local ]]; then pf fail "jq requis en QUEUE_MODE=$QUEUE_MODE"
  elif command -v python3 >/dev/null 2>&1; then pf warn "jq absent — python3 lira coûts et verdicts (brew install jq recommandé)"
  else pf fail "ni jq ni python3 — impossible de lire les verdicts des sceptiques (brew install jq)"; fi
  if command -v timeout >/dev/null 2>&1 || command -v gtimeout >/dev/null 2>&1; then pf ok "timeout"
  else pf warn "pas de timeout (macOS : brew install coreutils) — un agent bloqué ne sera pas tué"; fi

  echo "${c_b}Compte & auth${c_0}"
  if ! resolve_claude_profile; then pf fail "AGENT_CLAUDE_CONFIG_DIR introuvable : $AGENT_CLAUDE_CONFIG_DIR"
  else
    [[ -n "$PROFILE_NOTE" ]] && pf warn "${PROFILE_NOTE#⚠ }"
    b="$(claude_account)"
    if [[ "$b" == unknown ]]; then pf warn "profil Claude sans compte lisible (${CLAUDE_CONFIG_DIR:-défaut}) — claude puis /login ?"
    else pf ok "compte dépensé : $b"; fi
  fi
  case "$QUEUE_MODE" in
    github) if command -v gh >/dev/null && gh auth status >/dev/null 2>&1; then pf ok "gh authentifié"; else pf fail "QUEUE_MODE=github : gh absent ou non authentifié"; fi ;;
    gitlab) if command -v glab >/dev/null && glab auth status >/dev/null 2>&1; then pf ok "glab authentifié"; else pf fail "QUEUE_MODE=gitlab : glab absent ou non authentifié"; fi ;;
  esac
  b="$(setting PR_MODE pr_mode stacked)"
  if [[ "$b" != off ]]; then
    pr_platform_init; plat="$_PR_PLATFORM"
    if [[ "$plat" == none ]]; then pf warn "pr_mode=$b mais remote '$PUSH_REMOTE' sans gh/glab authentifié — aucun PR ne sera ouvert"
    else pf ok "PR via $plat (pr_mode=$b)"; fi
  fi

  echo "${c_b}Dépôt${c_0}"
  if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then pf fail "pas dans un dépôt git"
  else
    br="$(current_branch)"
    if [[ -z "$br" ]]; then pf fail "HEAD détachée — le run vit sur une branche d'intégration"
    elif is_protected_branch "$br"; then pf fail "branche '$br' protégée — jamais de run sur le tronc : git switch -c agent/<tranche>"
    else pf ok "branche d'intégration : $br (tronc : $(trunk_branch))"; fi
    # Les worktrees ne voient que le commité : tout ce qui est hors .agent/ doit l'être.
    dirty="$(git status --porcelain --untracked-files=no 2>/dev/null \
             | awk -v ad="$AGENT_DIR/" '{ p = substr($0, 4); gsub(/^"|"$/, "", p) }
                                        index(p, ad) != 1 && p != "CONTEXT.md" { print p }' \
             | head -n 5 | tr '\n' ' ')"
    if [[ -n "$dirty" ]]; then
      if [[ "$mode" == approve ]]; then pf warn "arbre modifié hors .agent/ : ${dirty}— à commiter avant agent run"
      else pf fail "arbre modifié hors .agent/ : ${dirty}— commite ou range d'abord (les agents fusionnent ici)"; fi
    else pf ok "arbre propre (hors .agent/, que le runner commite lui-même)"; fi
    b="$(git status --porcelain --untracked-files=normal 2>/dev/null | awk -v ad="$AGENT_DIR/" '/^\?\? / { p = substr($0, 4); if (index(p, ad) != 1) print p }' | head -n 5 | tr '\n' ' ')"
    [[ -n "$b" ]] && pf warn "fichiers non suivis hors .agent/ : ${b}— ignorés, mais une tâche qui crée le même chemin ne pourra pas s'intégrer"
    wtr="$(wt_root)"
    if mkdir -p "$wtr" 2>/dev/null && [[ -w "$wtr" ]]; then pf ok "worktrees : $wtr"
    else pf fail "worktrees : $wtr non inscriptible (WT_ROOT=…)"; fi
    b="$(worktree_setup_cmd)"
    if [[ -n "$b" ]]; then pf ok "installation par worktree : $b"
    elif [[ -f package.json ]]; then pf warn "package.json sans lockfile ni 'worktree_setup:' dans GATES.md — les gates npm échoueront dans un worktree neuf"
    fi
  fi

  echo "${c_b}Queue & dépendances${c_0}"
  n="$(printf '%s\n' "$tasks_tsv" | grep -c '^T' || true)"
  if (( n == 0 )); then pf fail "aucune tâche dans $QUEUE_DIR/ — lance d'abord doc-triage"
  else
    pf ok "$n tâche(s)"
    local errs=0
    while IFS="$TAB" read -r kind msg; do
      [[ -z "$kind" ]] && continue
      if [[ "$kind" == ERR ]]; then pf fail "$msg"; errs=$(( errs + 1 )); else pf warn "$msg"; fi
    done < <(graph validate)
    (( errs == 0 )) && pf ok "graphe valide : ids uniques, deps connues, aucun cycle, aucune attente sur owner"
    local nogate="" unresolved=""
    while IFS="$US" read -r t id risk _ _ f; do
      [[ "$t" == T && ( "$risk" == auto || "$risk" == review ) ]] || continue
      gate="$(fm "$f" gate)"
      if [[ -z "$gate" ]]; then nogate="$nogate $id"; continue; fi
      unres="$(gate_unresolved "$gate")"
      [[ -n "$unres" ]] && unresolved="$unresolved $id:[${unres# }]"
    done < <(printf '%s\n' "$tasks_tsv" | as_us)
    if [[ -n "$nogate" ]]; then pf fail "tâches exécutables sans gate :$nogate"; else pf ok "chaque tâche exécutable a un gate"; fi
    [[ -n "$unresolved" ]] && pf warn "commandes de gate introuvables d'ici (peut-être créées par une tâche amont) :$unresolved"
    # Les worktrees partent du commité : une queue non commitée serait invisible.
    # Le runner commite .agent/ au démarrage ; ici on ne fait que le dire.
    b="$(git status --porcelain -- "$AGENT_DIR" 2>/dev/null | grep -v "^?? $STATE_DIR" | wc -l | tr -d ' ')"
    (( b > 0 )) && pf ok "$b fichier(s) de .agent/ non commités — le runner les commitera au démarrage"
  fi

  echo "${c_b}Décisions — porte 1${c_0}"
  local refd="" missing="" open=0 answered=0 deferred=0 badst=""
  while IFS="$US" read -r t id _ _ _ f; do
    [[ "$t" == T ]] || continue
    for b in $(fm "$f" decisions | tr ',;' '  '); do [[ "$b" == - ]] || refd="$refd $b"; done
  done < <(printf '%s\n' "$tasks_tsv" | as_us)
  if [[ ! -f "$DECISIONS" ]]; then
    if [[ -n "$refd" ]]; then pf fail "des tâches citent des décisions ($refd ) mais $DECISIONS n'existe pas"
    else pf warn "pas de $DECISIONS — aucune décision n'a été consignée (normal seulement si le doc n'en laissait aucune)"; fi
  else
    while IFS="$US" read -r id b _; do
      case "$b" in
        open) open=$(( open + 1 )) ;; answered) answered=$(( answered + 1 )) ;; deferred) deferred=$(( deferred + 1 )) ;;
        *) badst="$badst $id=$b" ;;
      esac
    done < <(dec_table | as_us)
    [[ -n "$badst" ]] && pf fail "statut de décision invalide (open|answered|deferred) :$badst"
    for b in $refd; do [[ -n "$(dec_row "$b")" ]] || missing="$missing $b"; done
    [[ -n "$missing" ]] && pf fail "décisions citées par des tâches mais absentes du registre :$missing"
    if (( open > 0 )) && [[ "$mode" != approve ]]; then
      pf fail "$open décision(s) encore 'open' — réponds dans $DECISIONS puis : agent approve (les non répondues passent 'deferred')"
    else
      pf ok "registre : $answered répondue(s), $deferred différée(s) (→ implémentation paramétrique, sorties indicatives), $open ouverte(s)"
    fi
  fi

  echo "${c_b}Politique des portes — $GATES${c_0}"
  if [[ ! -f "$GATES" ]]; then
    pf fail "$GATES absent — agent approve le crée depuis le modèle"
  else
    b="$(policy decision_gate pending)"
    if [[ "$b" == approved* ]]; then pf ok "porte 1 : $b"
    elif [[ "$mode" == approve ]]; then :
    else pf fail "porte 1 non franchie (decision_gate: $b) — relis PLAN-SUMMARY.md + DECISIONS.md puis : agent approve"; fi
    local steps=""
    for b in build test smoke; do [[ -n "$(policy "integration_$b")" ]] && steps="$steps $b"; done
    if [[ -z "$steps" ]]; then pf warn "aucun gate d'intégration (integration_build/test/smoke) — pas de vérification inter-vagues, donc pas d'enchaînement automatique"
    elif [[ "$steps" != *smoke* ]]; then pf warn "gate d'intégration sans smoke :$steps — la tranche verticale n'est pas exercée de bout en bout"
    else pf ok "gate d'intégration :$steps"; fi
    b="$(setting PR_MODE pr_mode stacked)"
    case "$b" in off|final|stacked) ;; *) pf warn "pr_mode '$b' inconnu (off|final|stacked)" ;; esac
    is_on "$(setting AUTO_MERGE auto_merge off)" && pf ok "auto-merge activé — la porte 2 reste la revue requise par la protection de branche"
  fi
  if [[ -f "$WAVES" ]]; then
    b="$(grep -cE '^\|[^|]*\|.*\|[[:space:]]*planned[[:space:]]*\|' "$WAVES" || true)"
    pf ok "vagues : $b tranche(s) planifiée(s) à enchaîner (auto_chain=$(setting AUTO_CHAIN auto_chain on))"
  fi

  echo
  if (( PF_FAIL > 0 )); then
    echo "${c_err}✘ $PF_FAIL blocage(s)${c_0}, $PF_WARN avertissement(s)"
    return 1
  fi
  echo "${c_ok}✔ prêt${c_0} ($PF_WARN avertissement(s))"
  return 0
}

# ------------------------------------------------------------ porte finale ---
# Le corps du PR final : tout ce que l'humain doit juger, et rien d'autre.
final_pr_body() { # final_pr_body <ligne-statut-gate-intégration>
  local t id risk f st pr rv vf ttl cost n sens
  cost="$(cat "$STATE_DIR/cost_usd" 2>/dev/null || echo '?')"
  echo "## Porte 2 — revue finale"
  echo
  echo "Ce PR est la **seconde et dernière porte humaine** du run. La première :"
  echo "\`$(policy decision_gate 'non consignée')\`."
  echo "Tout ce qui suit a déjà passé, sans humain : gate shell, sceptique(s),"
  echo "vérification de bout en bout quand la tâche la déclare, gate d'intégration."
  echo
  echo "- **Gate d'intégration :** $1"
  echo "- **Coût agents :** \$$cost"
  echo
  echo "### Tâches intégrées"
  echo
  echo "| id | titre | risque | sceptiques | vérif. e2e | PR |"
  echo "|---|---|---|---|---|---|"
  n=0
  while IFS="$US" read -r t id risk _ _ f; do
    [[ "$t" == T && "$(status_of "$id")" == done && "$risk" != owner ]] || continue
    n=$(( n + 1 ))
    rv="$(cat "$STATE_DIR/review/$id" 2>/dev/null || echo '—')"
    vf="$(cat "$STATE_DIR/verify/$id" 2>/dev/null || echo '—')"
    pr="$(cat "$STATE_DIR/pr/$id" 2>/dev/null)"
    echo "| $id | $(fm "$f" title | tr '|' '/') | $risk | $rv | $vf | ${pr:-—} |"
  done < <(task_table | as_us)
  (( n == 0 )) && echo "| — | aucune | | | | |"
  echo
  ttl=""
  while IFS="$US" read -r t id risk _ _ f; do
    [[ "$t" == T && "$risk" == review && "$(status_of "$id")" == done ]] || continue
    sens="$(fm "$f" sensitive)"
    ttl="$ttl
- **$id** — $(fm "$f" title)${sens:+ _(sensible : ${sens})_}"
  done < <(task_table | as_us)
  if [[ -n "$ttl" ]]; then
    echo "### ⚠ À regarder de près (risk: review)"
    echo "Faites sans humain sous sceptiques renforcés ; c'est ici qu'elles se valident.$ttl"
    echo
  fi
  if [[ -n "$(dec_table | awk -F'\t' '$2 != "answered"')" ]]; then
    echo "### Décisions non tranchées — sorties indicatives"
    echo "Implémentées paramétriquement avec le défaut recommandé. Trancher = changer"
    echo "le paramètre, pas réécrire. Réponds dans \`$DECISIONS\`."
    echo
    echo "| id | question | défaut appliqué | impact |"
    echo "|---|---|---|---|"
    dec_table | awk -F'\t' '$2 != "answered" { printf "| %s | %s | %s | %s |\n", $1, $5, $3, $7 }'
    echo
    if git grep -n 'INDICATIVE(' -- . ":(exclude)$AGENT_DIR" >/dev/null 2>&1; then
      echo "<details><summary>Sites marqués <code>INDICATIVE(</code></summary>"
      echo; echo '```'
      git grep -n 'INDICATIVE(' -- . ":(exclude)$AGENT_DIR" 2>/dev/null | head -n 60
      echo '```'; echo "</details>"; echo
    fi
  fi
  ttl=""
  for f in "$STATE_DIR"/verify/*; do
    [[ -f "$f" ]] || continue
    st="$(cat "$f")"
    [[ "$st" == BLOCKED* ]] && ttl="$ttl
- **$(basename "$f")** — $st"
  done
  if [[ -n "$ttl" ]]; then
    echo "### Vérification de bout en bout impossible pendant le run"
    echo "Gate et sceptiques verts, mais le comportement n'a pas pu être exercé ici.$ttl"
    echo
  fi
  ttl=""
  while IFS="$US" read -r t id risk _ _ f; do
    [[ "$t" == T && "$risk" == owner && "$(status_of "$id")" != done ]] || continue
    ttl="$ttl
- [ ] **$id** — $(fm "$f" title) — \`$f\`"
  done < <(task_table | as_us)
  if [[ -n "$ttl" ]]; then
    echo "### À faire par toi (owner — irréversible ou hors dépôt)"
    echo "Jamais exécuté par la boucle. Les commandes exactes sont dans chaque fiche.$ttl"
    echo
  fi
  ttl=""
  while IFS="$US" read -r t id _ _ _ f; do
    [[ "$t" == T && "$(status_of "$id")" == blocked ]] || continue
    ttl="$ttl
- **$id** — $(fm "$f" title) → branche \`parked/$id\`"
  done < <(task_table | as_us)
  if [[ -n "$ttl" ]]; then
    echo "### Parquées — NON incluses"
    echo "$ttl"
    echo
  fi
}
