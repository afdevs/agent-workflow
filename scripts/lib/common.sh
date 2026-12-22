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
# Les rôles de l'équipe (analyste, PM, architecte, développeur, relecteur, QA…) :
# un fichier par rôle, au format des sous-agents Claude Code.
AGENTS_DIR="${AGENTS_DIR:-$WF_HOME/agents}"

AGENT_DIR="${AGENT_DIR:-.agent}"
QUEUE_DIR="${QUEUE_DIR:-$AGENT_DIR/queue}"
STATE_DIR="${STATE_DIR:-$AGENT_DIR/run}"
INBOX="${INBOX:-$AGENT_DIR/HUMAN-INBOX.md}"
PROGRESS="${PROGRESS:-$AGENT_DIR/PROGRESS.md}"
DECISIONS="${DECISIONS:-$AGENT_DIR/DECISIONS.md}"
GATES="${GATES:-$AGENT_DIR/GATES.md}"
WAVES="${WAVES:-$AGENT_DIR/WAVES.md}"
PLAN_SUMMARY="${PLAN_SUMMARY:-$AGENT_DIR/PLAN-SUMMARY.md}"
EPICS="${EPICS:-$AGENT_DIR/EPICS.md}"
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
# Les agents écrivent ces fichiers : on tolère ce qu'ils copient du modèle —
# commentaire de fin de ligne (« deps: a  # note »), liste YAML (« [a, b] »),
# guillemets, « none ». Sauf pour les valeurs libres : gate et verify (des
# commandes, « [ -f x ] » en est une), title.
fm() { # fm <file> <key> — la valeur peut contenir des ':'
  local v
  v="$(sed -n '2,/^---$/p' "$1" 2>/dev/null | tr -d '\r' | grep -m1 "^$2:" | sed "s/^$2:[[:space:]]*//; s/[[:space:]]*\$//")"
  case "$2" in gate|verify|title) printf '%s\n' "$v"; return ;; wave) v="${v#[Mm]}" ;; esac
  v="$(printf '%s\n' "$v" | sed -E 's/[[:space:]]+#([[:space:]].*)?$//; s/^\[(.*)\]$/\1/; s/^"(.*)"$/\1/; s/^'"'"'(.*)'"'"'$/\1/; s/^[[:space:]]+//; s/[[:space:]]+$//')"
  # « none » vide une LISTE (deps: none) ; ailleurs c'est une valeur (research: none).
  case "$2" in deps|decisions|covers|sensitive|ref|epic) [[ "$v" =~ ^(none|null|~|-)$ ]] && v="" ;; esac
  printf '%s\n' "$v"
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
# Écrit <clé>: <valeur> dans le front-matter de GATES.md (ajoutée si absente).
policy_set() { # policy_set <clé> <valeur>
  [[ -f "$GATES" ]] || return 1
  awk -v k="$1" -v v="$2" '
    NR == 1 && /^---$/ { fm = 1; print; next }
    fm && /^---$/ { if (!done) print k ": " v; fm = 0; done = 1; print; next }
    fm && index($0, k ":") == 1 && !done { print k ": " v; done = 1; next }
    { print }' "$GATES" > "$GATES.tmp" && mv -f "$GATES.tmp" "$GATES"
}
# PR : off | release (un PR de release par jalon) | ticket (un PR par ticket, plus
# les releases). Anciens noms acceptés : final → release, stacked → ticket.
pr_mode() {
  case "$(setting PR_MODE pr_mode ticket)" in
    off|none|no) echo off ;; release|final) echo release ;; *) echo ticket ;;
  esac
}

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
    function val(line, key) {
      sub("^" key ":[ \t]*", "", line); sub(/[ \t]+#([ \t].*)?$/, "", line); sub(/[ \t]+$/, "", line)
      if (line ~ /^\[.*\]$/) line = substr(line, 2, length(line) - 2)
      gsub(/["\047]/, "", line); sub(/^[ \t]+/, "", line); sub(/[ \t]+$/, "", line)
      if (line ~ /^(none|null|~)$/) line = ""
      if (key == "wave") sub(/^[Mm]/, "", line)
      return line }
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
touches_table() { # C id fichiers — une ligne par tâche qui déclare touches:
  task_files | tr '\n' '\0' | xargs -0 awk '
    function out() { if (id != "" && c != "") printf "C\t%s\t%s\n", id, c }
    function val(s) { sub(/^[a-z]+:[ \t]*/, "", s); sub(/[ \t]+#([ \t].*)?$/, "", s); gsub(/["\047\t]/, " ", s); gsub(/^ +| +$/, "", s); return s }
    FNR == 1 { out(); id = c = ""; stop = 0; next }
    { sub(/\r$/, "") }
    stop { next }
    /^---$/ { stop = 1; next }
    /^id:/ && id == "" { id = val($0) }
    /^touches:/ && c == "" { c = val($0); if (c ~ /^\[.*\]$/) c = substr(c, 2, length(c) - 2); if (c ~ /^(none|null|~)$/) c = "" }
    END { out() }' 2>/dev/null
}
graph() { # graph validate|ready|held|wave|blocked|waves — voir lib/graph.awk
  { task_table; state_table; verified_table; case "$1" in ready|held) touches_table ;; esac; } | awk -v mode="$1" -f "$LIB_DIR/graph.awk"
}
ready_tasks() { # "id<TAB>file", chemin critique d'abord
  graph ready | sort -t "$TAB" -k1,1nr -k2,2n | cut -f3,4
}

# ------------------------------------------------- registre des décisions ---
# .agent/DECISIONS.md : une section par décision — fait pour être rempli à la main.
#
#   ## D-01 — La question ?
#
#   - a) première option
#   - b) seconde option
#
#   Recommended: a — pourquoi
#   Impact: ce que ça change
#
#   Answer:
#   Status: open
#
# Le propriétaire n'écrit qu'après « Answer: » (une lettre, du texte, « ok » =
# l'option recommandée, « later » = différer). Le statut se DÉDUIT : une réponse
# écrite vaut answered, quel que soit le Status: (les outils le réécrivent).
# L'ancien format en tableau (| id | question | … |) se lit toujours et se
# convertit (dec_convert) dès qu'un outil écrit dans le registre.
# Sortie TSV :  id status default answer question options impact
dec_table() {
  [[ -f "$DECISIONS" ]] || return 0
  { dec_table_blocks; dec_table_rows; } | awk -F'\t' '!seen[$1]++'
}
dec_table_blocks() {
  awk '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    function bare(s) { gsub(/\*\*/, "", s); sub(/^[ \t]*[-*>][ \t]+/, "", s); return s }
    function fkey(s,   x) {
      x = tolower(bare(s))
      if (x ~ /^(answer|réponse|reponse)[ \t]*:/) return "answer"
      if (x ~ /^(status|statut)[ \t]*:/) return "status"
      if (x ~ /^(recommended|recommandé|recommande|recommandée|default|défaut|defaut)[ \t]*:/) return "default"
      if (x ~ /^impact[ \t]*:/) return "impact"
      if (x ~ /^options?[ \t]*:/) return "options"
      return ""
    }
    function fval(s) { s = bare(s); sub(/^[^:]*:/, "", s); return trim(s) }
    function flush(   a, la, st) {
      if (id == "") return
      a = trim(ans); la = tolower(a); st = tolower(trim(status))
      acc = (la ~ /^(ok|okay|yes|oui|default|défaut|defaut|recommended|recommandé|recommande|accept|accepted|accepté)\.?$/)
      dfr = (la ~ /^(later|defer|deferred|skip|plus tard|différer|differer|différée|differee)\.?$/)
      if (acc || dfr) a = ""
      if (a != "" || acc) st = "answered"
      else if (dfr) st = "deferred"
      else if (st == "") st = "open"
      gsub(/\t/, " ", q); gsub(/\t/, " ", a)
      printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\n", id, st, trim(def), a, trim(q), opts, trim(imp)
      id = ""
    }
    { sub(/\r$/, "") }
    /^#+[ \t]+/ {
      flush(); h = $0; sub(/^#+[ \t]+/, "", h)
      if (match(h, /^[A-Za-z]+-[A-Za-z0-9._-]+/)) {
        id = substr(h, 1, RLENGTH); q = substr(h, RLENGTH + 1)
        sub(/^[ \t]*(—|–|-|·|:)?[ \t]*/, "", q)
        status = ""; ans = ""; def = ""; imp = ""; opts = ""; field = ""
      }
      next
    }
    id == "" { next }
    {
      k = fkey($0)
      if (k != "") {
        field = k; v = fval($0)
        if (k == "answer") ans = v; else if (k == "status") status = v
        else if (k == "default") def = v; else if (k == "impact") imp = v
        else if (k == "options" && v != "") opts = v
        next
      }
      if ($0 ~ /^[ \t]*$/) { if (field == "answer") field = "answer-done"; next }
      if ((field == "" || field == "options") && $0 ~ /^[ \t]*[-*][ \t]+/) {
        o = bare($0); opts = (opts == "" ? trim(o) : opts " / " trim(o)); next
      }
      if (field == "answer") { ans = ans " " trim($0); next }
      if (field == "default") { def = def " " trim($0); next }
      if (field == "impact") { imp = imp " " trim($0); next }
      if (field == "") { q = q " " trim($0) }
    }
    END { flush() }' "$DECISIONS"
}
dec_table_rows() { # ancien format : tableau(x) markdown, colonnes nommées par l'en-tête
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
        else if (cell[1] ~ /^[A-Za-z]+-[A-Za-z0-9._-]+$/ && nc >= 6) {
          # ligne sans en-tête (un agent qui ajoute « | D-xx | … » par habitude) :
          # ordre du modèle historique
          col["id"] = 1; col["question"] = 2; col["options"] = 3; col["default"] = 4
          col["impact"] = 5; col["status"] = 6; col["answer"] = 7
        }
        else next
        if (hdr) next
      }
      if (cell[1] ~ /^:?-+:?$/) next
      id = get("id"); if (id == "") next
      printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\n", id, tolower(get("status")), get("default"), get("answer"), get("question"), get("options"), get("impact")
    }' "$DECISIONS"
}
dec_row() { dec_table | awk -F'\t' -v id="$1" '$1 == id { print; exit }'; }
dec_count() { dec_table | awk -F'\t' -v s="$1" '$2 == s { n++ } END { print n + 0 }'; }

# « b » ou « b, sauf … » → le texte de l'option b, suivi des précisions.
dec_answer_text() { # dec_answer_text <réponse> <options>
  local a="$1" o="$2" letter rest opt
  if [[ "$a" =~ ^([A-Za-z])(\)|\.)?([[:space:],;:—-].*)?$ ]]; then
    letter="${BASH_REMATCH[1]}"; rest="${BASH_REMATCH[3]}"
    opt="$(printf '%s\n' "$o" | awk -v L="$letter" '{ n = split($0, p, / \/ /)
      for (i = 1; i <= n; i++) { s = p[i]; sub(/^[ \t]+/, "", s)
        if (tolower(substr(s, 1, 1)) == tolower(L) && substr(s, 2, 1) ~ /[).:]/) { print s; exit } } }')"
    [[ -n "$opt" ]] && { printf '%s%s\n' "$opt" "${rest:+ —${rest#[,;:]}}"; return; }
  fi
  printf '%s\n' "$a"
}

dec_block() { # dec_block <id> <question> <options> <défaut> <impact> <statut> [réponse] → une section
  local o
  printf '\n## %s — %s\n\n' "$1" "$2"
  if [[ -n "$3" && "$3" != "?" ]]; then
    printf '%s\n' "$3" | awk '{ n = split($0, p, / \/ /); for (i = 1; i <= n; i++) { s = p[i]; gsub(/^[ \t]+|[ \t]+$/, "", s); if (s != "") print "- " s } }'
    printf '\n'
  fi
  printf 'Recommended: %s\n' "${4:-?}"
  [[ -n "$5" ]] && printf 'Impact: %s\n' "$5"
  printf '\nAnswer: %s\n' "${7:-}"
  printf 'Status: %s\n' "${6:-open}"
}

dec_is_table() { [[ -f "$DECISIONS" && -n "$(dec_table_rows | head -n 1)" ]]; }

# Lignes de tableau → sections. Fichier tout en tableau (ancien format) : réécrit
# (préambule du modèle + une section par ligne). Fichier déjà en sections avec
# quelques lignes égarées : les sections restent telles quelles (notes comprises),
# les lignes deviennent des sections ajoutées à la fin.
dec_convert() {
  dec_is_table || return 0
  local tmp="$DECISIONS.tmp" id st def ans q opts imp have
  have="$(dec_table_blocks | cut -f1)"
  { if [[ -z "$have" ]]; then
      if [[ -f "$TEMPLATES_DIR/DECISIONS.md" ]]; then cat "$TEMPLATES_DIR/DECISIONS.md"; else printf '# Decisions\n'; fi
    else
      grep -v '^[[:space:]]*|' "$DECISIONS" | awk 'NF { for (; blank > 0; blank--) print ""; print; next } { blank++ }'
    fi
    while IFS="$US" read -r id st def ans q opts imp; do
      printf '%s\n' "$have" | grep -qxF -- "$id" && continue
      dec_block "$id" "$q" "$opts" "$def" "$imp" "${st:-open}" "$ans"
    done < <(dec_table_rows | as_us)
  } > "$tmp" && mv -f "$tmp" "$DECISIONS"
}

dec_init() { # le registre existe, au nouveau format
  [[ -f "$DECISIONS" ]] || { mkdir -p "$(dirname "$DECISIONS")"
    if [[ -f "$TEMPLATES_DIR/DECISIONS.md" ]]; then cp "$TEMPLATES_DIR/DECISIONS.md" "$DECISIONS"; else printf '# Decisions\n' > "$DECISIONS"; fi; }
  dec_convert
}

dec_append() { # dec_append <id> <question> <options> <défaut> <impact> <statut> — une section en fin de registre
  dec_init
  dec_block "$1" "$2" "$3" "$4" "$5" "$6" >> "$DECISIONS"
}

# Réécrit le Status: (et, si DEC_SET_ANSWER=1, l'Answer:) d'une décision, en place.
# Réponse passée par l'environnement : aucun échappement awk à craindre.
dec_set() { # dec_set <id> <statut> [réponse]
  dec_init
  local seta=0; (( $# >= 3 )) && seta=1
  DEC_ANSWER="${3:-}" awk -v id="$1" -v st="$2" -v seta="$seta" '
    function bare(s) { gsub(/\*\*/, "", s); sub(/^[ \t]*[-*>][ \t]+/, "", s); return tolower(s) }
    function fkey(s,   x) { x = bare(s)
      if (x ~ /^(answer|réponse|reponse)[ \t]*:/) return "answer"
      if (x ~ /^(status|statut)[ \t]*:/) return "status"
      if (x ~ /^(recommended|recommandé|recommande|recommandée|default|défaut|defaut|impact|options?)[ \t]*:/) return "other"
      return "" }
    function close_block() {
      if (inb) { if (seta && !dida) print "Answer: " ENVIRON["DEC_ANSWER"]; if (!didst) print "Status: " st }
      inb = 0 }
    { sub(/\r$/, "") }
    /^#+[ \t]+/ {
      close_block(); h = $0; sub(/^#+[ \t]+/, "", h)
      inb = (match(h, /^[A-Za-z]+-[A-Za-z0-9._-]+/) && substr(h, 1, RLENGTH) == id)
      didst = 0; dida = 0; skip = 0; print; next }
    inb {
      k = fkey($0)
      if (skip) { if ($0 ~ /^[ \t]*$/ || k != "") skip = 0; else next }
      if (k == "status") { print "Status: " st; didst = 1; next }
      if (k == "answer" && seta) { print "Answer: " ENVIRON["DEC_ANSWER"]; dida = 1; skip = 1; next }
    }
    { print }
    END { close_block() }' "$DECISIONS" > "$DECISIONS.tmp" && mv -f "$DECISIONS.tmp" "$DECISIONS"
}

# Porte 1 : chaque décision prend un statut écrit — réponse écrite → answered,
# rien → deferred (défaut appliqué, sorties indicatives).
dec_close_open() {
  dec_init
  local id st _
  while IFS="$US" read -r id st _; do
    case "$st" in open) dec_set "$id" deferred ;; answered|deferred) dec_set "$id" "$st" ;; esac
  done < <(dec_table | as_us)
}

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
      if [[ -n "$ans" ]]; then echo "    Binding answer: $(dec_answer_text "$ans" "$opts")"
      else echo "    Binding answer: $def (recommended default, accepted)"; fi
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
# Le profil que la boucle va utiliser est-il connecté ? → 0 oui | 1 non | 2 inconnu
claude_logged_in() {
  local j; j="$(claude auth status 2>/dev/null)" || return 2
  printf '%s' "$j" | grep -qE '"loggedIn"[[:space:]]*:[[:space:]]*true' && return 0
  printf '%s' "$j" | grep -qE '"loggedIn"[[:space:]]*:[[:space:]]*false' && return 1
  return 2
}
# Les autres profils connectés de la machine, pour le conseil.
claude_profiles_hint() {
  local d out=""
  for d in "$HOME"/.claude-*; do
    [[ -d "$d" && -f "$d/.claude.json" ]] && grep -q '"oauthAccount"' "$d/.claude.json" 2>/dev/null && out="$out $d"
  done
  [[ -n "$out" ]] && echo "profil(s) connecté(s) ici :$out — export AGENT_CLAUDE_CONFIG_DIR=<l'un d'eux> (dans ~/.zshrc)"
  return 0
}
claude_account() { # -> "email (org)" | "unknown"
  local j mail org
  j="${CLAUDE_CONFIG_DIR:+$CLAUDE_CONFIG_DIR/}"; j="${j:-$HOME/}.claude.json"
  [[ -r "$j" ]] || { echo unknown; return; }
  # Le compte connecté est oauthAccount ; d'autres « emailAddress » peuvent
  # précéder dans le fichier (le premier trouvé n'est pas forcément le bon).
  if command -v jq >/dev/null 2>&1; then
    mail="$(jq -r '.oauthAccount.emailAddress // empty' "$j" 2>/dev/null)"
    org="$(jq -r '.oauthAccount.organizationName // empty' "$j" 2>/dev/null)"
    [[ -n "$mail" ]] && { echo "$mail${org:+ ($org)}"; return; }
  fi
  # sans jq : .claude.json est pretty-printed, tolérer les espaces autour du ':'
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
# Les branches dont l'orchestrateur est le SEUL auteur : task/<id> (une nouvelle
# tentative la recrée sur une base à jour) et les instantanés de jalon
# <intégration>-m<N>. Pour elles seules, --force-with-lease : le PR suit la
# tentative en cours, et rien d'écrit par quelqu'un d'autre n'est écrasé.
push_owned_branch() { # push_owned_branch <branche>
  local b="$1"
  case "$b" in
    "$TASK_PREFIX"/*) ;;
    "$(current_branch)"-m[0-9]*) ;;
    *) echo "push forcé refusé : '$b' n'est pas une branche de l'orchestrateur" >&2; return 2 ;;
  esac
  is_protected_branch "$b" && { echo "push refusé : '$b' est protégée" >&2; return 2; }
  git remote get-url "$PUSH_REMOTE" >/dev/null 2>&1 || return 3
  # Lease sur l'état RÉEL du remote (une branche supprimée par GitHub après
  # fusion ne laisse pas un suivi périmé qui ferait refuser le push).
  git fetch --quiet --prune "$PUSH_REMOTE" "+refs/heads/$b:refs/remotes/$PUSH_REMOTE/$b" >/dev/null 2>&1 \
    || git update-ref -d "refs/remotes/$PUSH_REMOTE/$b" 2>/dev/null
  git push --quiet --force-with-lease="refs/heads/$b" "$PUSH_REMOTE" "refs/heads/$b:refs/heads/$b" 2>&1
}
# Vivant ET c'est bien un runner (ou un de ses workers, même commande) : après
# un reboot ou un kill -9, un pid réattribué à un autre processus ne bloque ni
# la relance ni une vague.
runner_alive() { # runner_alive <pid>
  [[ -n "${1:-}" ]] && kill -0 "$1" 2>/dev/null && ps -p "$1" -o command= 2>/dev/null | grep -q 'autorun-queue'
}
runner_pid() { # pid du runner de CE dépôt s'il tourne, vide sinon
  local p; p="$(cat "$STATE_DIR/runner.pid" 2>/dev/null)"
  runner_alive "$p" && echo "$p"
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
    # --active : un autre compte (inactif, autre hôte) en panne ne doit pas tout couper
    *github*) command -v gh >/dev/null 2>&1 && gh auth status --hostname github.com --active >/dev/null 2>&1 && _PR_PLATFORM=github ;;
    *gitlab*) command -v glab >/dev/null 2>&1 && glab auth status >/dev/null 2>&1 && _PR_PLATFORM=gitlab ;;
  esac
  # gh devine le dépôt d'après les remotes, et refuse de choisir quand il y en a
  # plusieurs : on lui désigne celui du push, une fois pour toutes.
  if [[ "$_PR_PLATFORM" == github && -z "${GH_REPO:-}" ]]; then
    case "$url" in
      *github.com*[:/]*/*)
        url="${url#*github.com}"; url="${url#*[:/]}"; url="${url%.git}"
        [[ "$url" == */* ]] && export GH_REPO="$url" ;;
    esac
  fi
  return 0
}
pr_platform() { pr_platform_init; echo "$_PR_PLATFORM"; }
# Le compte qui ouvre les PR et les issues : le compte gh/glab ACTIF, distinct
# du compte Claude des agents.
forge_login() {
  pr_platform_init
  case "$_PR_PLATFORM" in
    github) gh api user --jq .login 2>/dev/null ;;
    gitlab) glab api user 2>/dev/null | jq -r '.username // empty' 2>/dev/null ;;
  esac
}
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
pr_ready() { # pr_ready <url> — sort le PR de brouillon
  case "$(pr_platform)" in
    github) gh pr ready "$1" >/dev/null 2>&1 ;;
    gitlab) glab mr update "${1##*/}" --ready >/dev/null 2>&1 ;;
    *) return 1 ;;
  esac
}
# Un commentaire sur le PR — ou, avec « review », une revue « comment » : GitHub
# n'accepte ni approve ni request-changes de l'auteur du PR, qui est ici le
# compte de l'orchestrateur ; le verdict passe donc par le statut de commit.
pr_note() { # pr_note <url> <fichier> [review]
  local body="$2.note"
  head -c 60000 "$2" > "$body"
  case "$(pr_platform)" in
    github)
      if [[ "${3:-}" == review ]]; then gh pr review "$1" --comment --body-file "$body" >/dev/null 2>&1
      else gh pr comment "$1" --body-file "$body" >/dev/null 2>&1; fi ;;
    gitlab) glab mr note "${1##*/}" -m "$(cat "$body")" >/dev/null 2>&1 ;;
    *) return 1 ;;
  esac
}
# Statut de commit « agent-workflow/review » : la protection de branche peut
# l'exiger, comme un check de CI.
commit_status() { # commit_status <sha> success|failure|pending <description>
  [[ "$(pr_platform)" == github ]] || return 0
  gh api -X POST "repos/{owner}/{repo}/statuses/$1" -f state="$2" \
    -f context="agent-workflow/review" -f description="$(printf '%s' "$3" | cut -c1-138)" >/dev/null 2>&1
}

# ---------------------------------------------------------------- tracker ---
# Miroir GitHub de la queue locale : une vague = un jalon (milestone), une épopée
# = une issue parente, un ticket = une sous-issue de son épopée, un PR par ticket.
# La queue .agent/ reste la source de vérité : le miroir est idempotent et
# best-effort — une panne GitHub ne fait jamais échouer une tâche.
TK_DIR="$STATE_DIR/tracker"
tracker_on() {
  case "$(setting TRACKER tracker auto)" in off|none|no) return 1 ;; esac
  [[ "$QUEUE_MODE" == local ]] || return 1
  pr_platform_init
  [[ "$_PR_PLATFORM" == github ]]
}
# Nom du plan dans les titres de jalons (deux plans dans un dépôt ne se mêlent pas).
plan_name() {
  local p; p="$(policy plan)"
  [[ -z "$p" ]] && p="$(basename "$(policy spec_dir)" 2>/dev/null)"
  [[ -z "$p" || "$p" == . ]] && p="$(basename "$(repo_root)")"
  printf '%s' "$p" | tr -cd 'A-Za-z0-9._ -'
}
# Les tables markdown de .agent/ : l'en-tête nomme les colonnes. → TSV
waves_table() { # wave slice source status
  [[ -f "$WAVES" ]] || return 0
  awk -F'|' '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    !/^[ \t]*\|/ { hdr = 0; next }
    { sub(/\r$/, ""); n = 0; for (i = 2; i <= NF; i++) c[++n] = trim($i); if (n > 0 && c[n] == "") n-- }
    !hdr { delete col; for (i = 1; i <= n; i++) { h = tolower(c[i]); if (h == "vague" || h == "milestone" || h == "jalon") h = "wave"; if (h == "statut") h = "status"; col[h] = i }; hdr = ("wave" in col); next }
    c[1] ~ /^:?-+:?$/ { next }
    { w = c[col["wave"]]; sub(/^[Mm]/, "", w); if (w !~ /^[0-9]+$/) next
      printf "%s\t%s\t%s\t%s\n", w, c[col["slice"]], c[col["source"]], tolower(c[col["status"]]) }' "$WAVES"
}
wave_slice() { waves_table | awk -F'\t' -v w="$1" '$1 == w { print $2; exit }'; }
epic_table() { # epic title wave covers
  [[ -f "$EPICS" ]] || return 0
  awk -F'|' '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    !/^[ \t]*\|/ { hdr = 0; next }
    { sub(/\r$/, ""); n = 0; for (i = 2; i <= NF; i++) c[++n] = trim($i); if (n > 0 && c[n] == "") n-- }
    !hdr { delete col; for (i = 1; i <= n; i++) col[tolower(c[i])] = i; hdr = ("epic" in col); next }
    c[1] ~ /^:?-+:?$/ { next }
    { e = c[col["epic"]]; if (e == "") next
      printf "%s\t%s\t%s\t%s\n", e, c[col["title"]], c[col["wave"]], c[col["covers"]] }' "$EPICS"
}
_tk_num_from_url() { grep -oE '/(issues|pull)/[0-9]+' | grep -oE '[0-9]+$' | tail -n1; }
# Recherche par libellé + jalon (le jalon porte le nom du plan et la vague) :
# pas l'index de recherche (en retard, limité), et jamais l'issue homonyme
# d'un autre plan.
_tk_find() { # _tk_find <préfixe-de-titre> <libellé> [titre du jalon] → numéro existant
  gh issue list --state all --label "$2" ${3:+--milestone "$3"} --limit 1000 --json number,title \
    --jq ".[] | select(.title | startswith(\"$1\")) | .number" 2>/dev/null | head -n1
}
tk_labels() {
  [[ -f "$TK_DIR/labels" ]] && return 0
  mkdir -p "$TK_DIR"
  gh label create "agent:task" --color 5319E7 --description "Ticket exécuté par la boucle agent-workflow" --force >/dev/null 2>&1
  gh label create "epic" --color 3E4B9E --description "Épopée : ses tickets sont ses sous-issues" --force >/dev/null 2>&1
  gh label create "risk:auto" --color 0E8A16 --description "Fait et fusionné sans humain" --force >/dev/null 2>&1
  gh label create "risk:review" --color FBCA04 --description "Fait sans humain, sous relecteurs renforcés ; à regarder à la release" --force >/dev/null 2>&1
  gh label create "risk:owner" --color B60205 --description "Irréversible ou hors dépôt : à faire par un humain" --force >/dev/null 2>&1
  gh label create "status:running" --color 1D76DB --description "Un agent y travaille" --force >/dev/null 2>&1
  gh label create "status:parked" --color D93F0B --description "Parqué : voir le dernier commentaire" --force >/dev/null 2>&1
  touch "$TK_DIR/labels"
}
tk_milestone() { # tk_milestone <vague> → titre du jalon (créé au besoin)
  local w="$1" c="$TK_DIR/milestone-$1" prefix title n
  [[ -s "$c" ]] && { sed -n 2p "$c"; return 0; }
  prefix="$(plan_name) · M$w"
  title="$prefix — $(wave_slice "$w" | tr -d '"')"; [[ "$title" == *"— " ]] && title="$prefix"
  n="$(gh api "repos/{owner}/{repo}/milestones?state=all&per_page=100" \
        --jq ".[] | select(.title == \"$prefix\" or (.title | startswith(\"$prefix \"))) | \"\(.number)\t\(.state)\t\(.title)\"" 2>/dev/null | head -n1)"
  if [[ -n "$n" ]]; then
    title="${n#*"$TAB"}"; title="${title#*"$TAB"}"
    # Fermé (vague vérifiée, puis replanifiée) : on le rouvre, sinon
    # `gh issue create --milestone` ne le trouve pas.
    [[ "$n" == *"${TAB}closed${TAB}"* ]] && gh api -X PATCH "repos/{owner}/{repo}/milestones/${n%%"$TAB"*}" -f state=open >/dev/null 2>&1
    n="${n%%"$TAB"*}"
  else
    n="$(gh api "repos/{owner}/{repo}/milestones" -f title="$title" \
          -f description="Vague $w du plan $(plan_name) — tickets exécutés par agent-workflow, release PR à la vérification." \
          --jq .number 2>/dev/null)"
  fi
  [[ "$n" =~ ^[0-9]+$ ]] || return 1
  mkdir -p "$TK_DIR"; printf '%s\n%s\n' "$n" "$title" > "$c"
  echo "$title"
}
tk_issue_dbid() { gh api "repos/{owner}/{repo}/issues/$1" --jq .id 2>/dev/null; }
tk_epic() { # tk_epic <E> → numéro de l'issue d'épopée (créée au besoin)
  local e="$1" c="$TK_DIR/epic-$1" row title w covers ms n body
  [[ -s "$c" ]] && { cat "$c"; return 0; }
  row="$(epic_table | awk -F'\t' -v e="$e" '$1 == e { print; exit }')"
  [[ -z "$row" ]] && return 1
  IFS="$US" read -r _ title w covers <<<"$(printf '%s' "$row" | as_us)"
  ms=""; [[ "$w" =~ ^[0-9]+$ ]] && ms="$(tk_milestone "$w")"
  n="$(_tk_find "[$e] " epic "$ms")"
  if [[ -z "$n" ]]; then
    body="$TK_DIR/epic-$e.md"
    { echo "> 🤖 Épopée tenue par la boucle agent-workflow — source : \`$EPICS\`."
      echo
      echo "**$title**"
      [[ -n "$covers" ]] && echo "- Couvre : $covers"
      [[ -n "$(policy spec_dir)" ]] && echo "- Spécifications : \`$(policy spec_dir)/\`"
      echo
      echo "Ses tickets sont ses sous-issues ; elle se ferme quand le dernier est fusionné."
    } > "$body"
    n="$(gh issue create --title "[$e] $title" --label epic --body-file "$body" ${ms:+--milestone "$ms"} 2>/dev/null | _tk_num_from_url)"
  fi
  [[ "$n" =~ ^[0-9]+$ ]] || return 1
  mkdir -p "$TK_DIR"; echo "$n" > "$c"; echo "$n"
}
tk_task_body() { # tk_task_body <fichier> <n-épopée>
  local f="$1" v
  echo "> 🤖 Ticket exécuté par la boucle agent-workflow — source : \`$f\` (fait foi)."
  echo
  echo "| | |"; echo "|---|---|"
  echo "| Risque | \`$(fm "$f" risk)\` |"
  [[ -n "$2" ]] && echo "| Épopée | #$2 |"
  v="$(fm "$f" deps)"; [[ -n "$v" && "$v" != - ]] && echo "| Dépend de | $v |"
  v="$(fm "$f" gate)"; [[ -n "$v" ]] && echo "| Gate | \`$(printf '%s' "$v" | sed 's/|/\\|/g')\` |"
  v="$(fm "$f" verify)"; [[ -n "$v" && "$v" != - ]] && echo "| Vérif. e2e | $(printf '%s' "$v" | sed 's/|/\\|/g') |"
  v="$(fm "$f" covers)"; [[ -n "$v" && "$v" != - ]] && echo "| Couvre | $v |"
  v="$(fm "$f" ref)"; [[ -n "$v" && "$v" != - ]] && echo "| Maquette | \`$v\` |"
  v="$(fm "$f" decisions)"; [[ -n "$v" && "$v" != - ]] && echo "| Décisions | $v |"
  echo
  awk 'NR == 1 && /^---$/ { fm = 1; next } fm && /^---$/ { fm = 0; next } !fm' "$f"
}
tk_task() { # tk_task <id> <fichier> → numéro de l'issue du ticket (créée au besoin)
  local id="$1" f="$2" c="$STATE_DIR/tasks/num-$1" n ep="" epn="" ms="" w risk dbid
  [[ -s "$c" ]] && { cat "$c"; return 0; }
  w="$(fm "$f" wave)"; ms="$(tk_milestone "${w:-1}")"
  n="$(_tk_find "[$id] " "agent:task" "$ms")"
  if [[ -z "$n" ]]; then
    risk="$(fm "$f" risk)"; ep="$(fm "$f" epic)"
    [[ -n "$ep" && "$ep" != - ]] && epn="$(tk_epic "$ep")"
    tk_task_body "$f" "$epn" > "$TK_DIR/task-$id.md"
    n="$(gh issue create --title "[$id] $(fm "$f" title)" --label "agent:task" --label "risk:${risk:-auto}" \
          --body-file "$TK_DIR/task-$id.md" ${ms:+--milestone "$ms"} \
          $( [[ "$risk" == owner ]] && echo "--assignee @me" ) 2>/dev/null | _tk_num_from_url)"
    [[ "$n" =~ ^[0-9]+$ ]] || return 1
    if [[ -n "$epn" ]] && dbid="$(tk_issue_dbid "$n")" && [[ -n "$dbid" ]]; then
      gh api -X POST "repos/{owner}/{repo}/issues/$epn/sub_issues" -F sub_issue_id="$dbid" >/dev/null 2>&1
    fi
  fi
  [[ "$n" =~ ^[0-9]+$ ]] || return 1
  mkdir -p "$STATE_DIR/tasks"; echo "$n" > "$c"; echo "$n"
}
# Publie ce qui manque : étiquettes, jalons des vagues en file, épopées, tickets.
tk_sync() { # → nombre de tickets publiés sur stdout
  tracker_on || return 0
  local t id risk f n new=0
  mkdir -p "$TK_DIR"; tk_labels
  while IFS="$US" read -r t id risk _ _ f; do
    [[ "$t" == T && -n "$id" ]] || continue
    [[ -s "$STATE_DIR/tasks/num-$id" ]] && continue
    if n="$(tk_task "$id" "$f")"; then
      new=$(( new + 1 ))
      [[ "$(status_of "$id")" == done ]] && gh issue close "$n" >/dev/null 2>&1
    fi
  done < <(task_table | as_us)
  echo "$new"
}
# Le cycle de vie d'un ticket, vu de GitHub.
tk_event() { # tk_event <id> start|park|done [texte]
  tracker_on || return 0
  local n; n="$(cat "$STATE_DIR/tasks/num-$1" 2>/dev/null)"; [[ -n "$n" ]] || return 0
  case "$2" in
    start) gh issue edit "$n" --add-label status:running --remove-label status:parked >/dev/null 2>&1 ;;
    park)  gh issue edit "$n" --add-label status:parked --remove-label status:running >/dev/null 2>&1
           gh issue comment "$n" --body "⏸ **Parqué** — ${3:-}" >/dev/null 2>&1 ;;
    done)  gh issue edit "$n" --remove-label status:running >/dev/null 2>&1
           gh issue close "$n" --comment "✅ ${3:-Fusionné.}" >/dev/null 2>&1
           tk_epic_maybe_close "$1" ;;
  esac
  return 0
}
tk_epic_maybe_close() { # ferme l'épopée du ticket quand tous ses tickets sont faits
  local f ep n t id _f left=0
  f="$(task_file "$1")"; ep="$(fm "$f" epic)"; [[ -n "$ep" && "$ep" != - ]] || return 0
  n="$(cat "$TK_DIR/epic-$ep" 2>/dev/null)"; [[ -n "$n" ]] || return 0
  while IFS="$US" read -r t id _ _ _ _f; do
    [[ "$t" == T && "$(fm "$_f" epic)" == "$ep" && "$(status_of "$id")" != done ]] && left=$(( left + 1 ))
  done < <(task_table | as_us)
  # Des vagues planifiées peuvent encore lui ajouter des tickets.
  (( left == 0 )) && [[ -z "$(waves_table | awk -F'\t' '$4 == "planned"')" ]] \
    && gh issue close "$n" --comment "✅ Tous les tickets de l'épopée sont fusionnés." >/dev/null 2>&1
  return 0
}
tk_wave_done() { # tk_wave_done <vague> — ferme le jalon
  tracker_on || return 0
  local n; n="$(sed -n 1p "$TK_DIR/milestone-$1" 2>/dev/null)"; [[ -n "$n" ]] || return 0
  gh api -X PATCH "repos/{owner}/{repo}/milestones/$n" -f state=closed >/dev/null 2>&1
  return 0
}

fr_ids() { grep -oE '(^|[^A-Za-z0-9])FR-[0-9]+' | grep -oE 'FR-[0-9]+' | sort -u; }
# Traçabilité : chaque exigence FR-n du PRD est couverte par un ticket (covers:)
# ou planifiée dans une vague (colonne source de WAVES.md). → les orphelines
fr_uncovered() {
  local prd spec ids c
  spec="$(policy spec_dir)"; prd="$spec/prd.md"
  [[ -n "$spec" && -f "$prd" ]] || return 0
  ids="$(fr_ids < "$prd")"
  [[ -z "$ids" ]] && return 0
  c="$( { task_files | while read -r f; do fm "$f" covers; done; waves_table | cut -f3; epic_table | cut -f4; } \
        | fr_ids)"
  comm -23 <(printf '%s\n' "$ids") <(printf '%s\n' "$c") | tr '\n' ' '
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
  # Les chaînes entre guillemets (regex, code python…) ne sont pas des commandes :
  # on les vide avant de couper sur && || ; |.
  done < <(printf '%s\n' "$gate" | sed -E "s/'[^']*'/''/g; s/\"[^\"]*\"/\"\"/g" | awk '{ gsub(/&&|\|\||;|\|/, "\n"); print }')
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
  local mode="${PF_MODE:-run}" b n line kind msg t id risk gate f unres br dirty wtr plat r
  local tasks_tsv; tasks_tsv="$(task_table)"

  echo "${c_b}Outils${c_0}"
  for b in claude git awk; do
    if command -v "$b" >/dev/null 2>&1; then pf ok "$b"; else pf fail "$b introuvable"; fi
  done
  # Les verdicts des sceptiques et du vérificateur se lisent dans l'event JSON
  # « result » : sans jq ni python3, tout serait lu comme réfuté (fail closed).
  if command -v jq >/dev/null 2>&1; then pf ok jq
  elif [[ "$QUEUE_MODE" != local ]]; then pf fail "jq requis en QUEUE_MODE=$QUEUE_MODE"
  elif command -v python3 >/dev/null 2>&1; then pf warn "jq absent — python3 lira les verdicts (brew install jq recommandé)"
  else pf fail "ni jq ni python3 — impossible de lire les verdicts des sceptiques (brew install jq)"; fi
  if command -v timeout >/dev/null 2>&1 || command -v gtimeout >/dev/null 2>&1; then pf ok "timeout"
  else pf warn "pas de timeout (macOS : brew install coreutils) — un agent bloqué ne sera pas tué"; fi

  echo "${c_b}Comptes${c_0}"
  if ! resolve_claude_profile; then pf fail "AGENT_CLAUDE_CONFIG_DIR introuvable : $AGENT_CLAUDE_CONFIG_DIR"
  else
    [[ -n "$PROFILE_NOTE" ]] && pf warn "${PROFILE_NOTE#⚠ }"
    b="$(claude_account)"
    claude_logged_in; n=$?
    if (( n == 1 )); then
      pf fail "profil Claude ${CLAUDE_CONFIG_DIR:-par défaut (~/.claude)} NON CONNECTÉ — chaque agent échouerait. $(claude_profiles_hint)"
    elif [[ "$b" == unknown ]]; then pf warn "profil Claude sans compte lisible (${CLAUDE_CONFIG_DIR:-défaut}) — claude puis /login ?"
    else pf ok "compte Claude des agents (leur usage est décompté ici) : $b$( (( n == 0 )) && echo ' — connecté') ${c_dim}— profil ${CLAUDE_CONFIG_DIR:-~/.claude} (AGENT_CLAUDE_CONFIG_DIR pour en changer)${c_0}"; fi
  fi
  case "$QUEUE_MODE" in
    github) if command -v gh >/dev/null && gh auth status --hostname github.com --active >/dev/null 2>&1; then pf ok "gh authentifié"; else pf fail "QUEUE_MODE=github : gh absent ou non authentifié"; fi ;;
    gitlab) if command -v glab >/dev/null && glab auth status >/dev/null 2>&1; then pf ok "glab authentifié"; else pf fail "QUEUE_MODE=gitlab : glab absent ou non authentifié"; fi ;;
  esac
  b="$(pr_mode)"
  pr_platform_init; plat="$_PR_PLATFORM"
  if [[ "$b" != off ]]; then
    if [[ "$plat" == none ]]; then pf warn "pr_mode=$b mais remote '$PUSH_REMOTE' sans gh/glab authentifié — aucun PR ne sera ouvert"
    else pf ok "PR via $plat, compte ${c_b}$(forge_login || true)${c_0} (pr_mode=$b : $( [[ "$b" == ticket ]] && echo 'un PR par ticket + une release par jalon' || echo 'une release par jalon' )) ${c_dim}— compte $( [[ "$plat" == github ]] && echo 'actif de gh (gh auth switch pour en changer)' || echo 'de glab' )${c_0}"; fi
    if [[ "$plat" == github && "$(gh api 'repos/{owner}/{repo}' --jq .allow_merge_commit 2>/dev/null)" == false ]]; then
      pf warn "le dépôt GitHub interdit les merge commits — une release fusionnée en squash met la suivante en conflit (Settings → Pull Requests → Allow merge commits)"
    fi
  fi
  b="$(setting TRACKER tracker auto)"
  if tracker_on; then pf ok "tickets publiés sur GitHub : jalons, épopées, sous-issues (tracker=$b)"
  elif [[ "$b" == github ]]; then pf warn "tracker=github mais gh non authentifié, remote non GitHub ou QUEUE_MODE≠local — rien ne sera publié"
  fi
  b=""
  for n in developer reviewer qa planner; do [[ -f "$AGENTS_DIR/$n.md" ]] || b="$b $n"; done
  if [[ -n "$b" ]]; then pf warn "rôles introuvables dans $AGENTS_DIR :$b — ces agents tourneront sans leur fiche"
  else pf ok "rôles de l'équipe : $AGENTS_DIR"; fi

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
    b="$(setting PR_MODE pr_mode ticket)"
    case "$b" in off|release|ticket|final|stacked) ;; *) pf warn "pr_mode '$b' inconnu (off|release|ticket) — ticket retenu" ;; esac
    is_on "$(setting AUTO_MERGE auto_merge off)" && pf ok "auto-merge des releases activé — fusion dès que la protection de branche est satisfaite"
    b="$(fr_uncovered)"
    [[ -n "${b// /}" ]] && pf warn "exigences du PRD couvertes par aucun ticket ni aucune vague : $b"
    b=""
    for f in $(queue_files); do
      r="$(fm "$f" ref)"; [[ -z "$r" || "$r" == - ]] && continue
      for r in $(printf '%s' "$r" | tr ',' ' '); do
        [[ -e "${r%%#*}" ]] || b="$b $(basename "$f" .md):${r%%#*}"
      done
    done
    [[ -n "$b" ]] && pf warn "ref: introuvable dans le dépôt (le ticket n'aura pas sa maquette) :$b"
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

# ------------------------------------------------------------- releases ---
# Le corps d'un PR de release : tout ce que l'humain doit juger, et rien d'autre.
# Avec une vague : le jalon M<vague> seul (PR de release ouvert à sa vérification).
final_pr_body() { # final_pr_body <ligne-statut-gate-intégration> [vague]
  local W="${2:-}" t id risk wave f st pr rv vf ttl n sens num prev w2 u
  if [[ -n "$W" ]]; then
    u="$(wave_slice "$W")"
    echo "## Release M$W${u:+ — $u}"
    echo
    echo "Jalon **M$W** du plan \`$(plan_name)\`, vérifié de bout en bout. Ce PR est"
    echo "**ta porte** pour ce jalon. Tout ce qui suit a déjà passé sans humain : gate"
    echo "shell, revue par l'agent relecteur sur chaque PR de ticket, QA de bout en bout"
    echo "quand le ticket la déclare, gate d'intégration. La boucle n'attend pas ce"
    echo "merge : elle continue sur le jalon suivant."
    prev=""
    for u in "$STATE_DIR"/pr/_release-*; do
      [[ -f "$u" ]] || continue
      w2="${u##*_release-}"; [[ "$w2" =~ ^[0-9]+$ ]] && (( w2 < W )) && prev="$prev M$w2 ($(cat "$u"))"
    done
    if [[ -n "$prev" ]]; then
      echo
      echo "Contient aussi, s'ils ne sont pas encore fusionnés :$prev — fusionne-les"
      echo "dans l'ordre, ou celui-ci seul : il les englobe."
    fi
  else
    echo "## Release — revue finale"
    echo
    echo "Tout ce qui suit a déjà passé sans humain : gate shell, agent relecteur,"
    echo "QA de bout en bout quand le ticket la déclare, gate d'intégration."
  fi
  echo
  echo "- **Fusion :** « Create a merge commit », pas « Squash » ni « Rebase » : les jalons"
  echo "  suivants repartent de ces commits, un squash les ferait entrer en conflit avec le tronc."
  echo "- **Porte 1 :** \`$(policy decision_gate 'non consignée')\`"
  echo "- **Gate d'intégration :** $1"
  [[ -n "$(policy spec_dir)" ]] && echo "- **Spécifications :** \`$(policy spec_dir)/\`"
  echo
  echo "### Tickets fusionnés"
  echo
  echo "| ticket | titre | risque | relecture | QA e2e | PR |"
  echo "|---|---|---|---|---|---|"
  n=0
  while IFS="$US" read -r t id risk wave _ f; do
    [[ "$t" == T && "$(status_of "$id")" == done && "$risk" != owner ]] || continue
    [[ -z "$W" || "${wave:-1}" == "$W" ]] || continue
    n=$(( n + 1 ))
    num="$(issue_num_of "$id")"
    rv="$(cat "$STATE_DIR/review/$id" 2>/dev/null || echo '—')"
    vf="$(cat "$STATE_DIR/verify/$id" 2>/dev/null || echo '—')"
    pr="$(cat "$STATE_DIR/pr/$id" 2>/dev/null)"
    echo "| ${num:+#$num }$id | $(fm "$f" title | sed 's/|/\\|/g') | $risk | $rv | $vf | ${pr:-—} |"
  done < <(task_table | as_us)
  (( n == 0 )) && echo "| — | aucun | | | | |"
  echo
  ttl=""
  while IFS="$US" read -r t id risk wave _ f; do
    [[ "$t" == T && "$risk" == review && "$(status_of "$id")" == done ]] || continue
    [[ -z "$W" || "${wave:-1}" == "$W" ]] || continue
    sens="$(fm "$f" sensitive)"
    ttl="$ttl
- **$id** — $(fm "$f" title)${sens:+ _(sensible : ${sens})_}"
  done < <(task_table | as_us)
  if [[ -n "$ttl" ]]; then
    echo "### ⚠ À regarder de près (risk: review)"
    echo "Faits sans humain sous relecteurs renforcés ; c'est ici qu'ils se valident.$ttl"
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
  while IFS="$US" read -r t id risk wave _ f; do
    [[ "$t" == T ]] || continue
    [[ -z "$W" || "${wave:-1}" == "$W" ]] || continue
    st="$(cat "$STATE_DIR/verify/$id" 2>/dev/null)"
    [[ "$st" == BLOCKED* ]] && ttl="$ttl
- **$id** — $st"
  done < <(task_table | as_us)
  if [[ -n "$ttl" ]]; then
    echo "### QA de bout en bout impossible pendant le run"
    echo "Gate et relecture verts, mais le comportement n'a pas pu être exercé ici.$ttl"
    echo
  fi
  ttl=""
  while IFS="$US" read -r t id risk wave _ f; do
    [[ "$t" == T && "$risk" == owner && "$(status_of "$id")" != done ]] || continue
    [[ -z "$W" || "${wave:-1}" == "$W" ]] || continue
    num="$(issue_num_of "$id")"
    ttl="$ttl
- [ ] ${num:+#$num }**$id** — $(fm "$f" title) — \`$f\`"
  done < <(task_table | as_us)
  if [[ -n "$ttl" ]]; then
    echo "### À faire par toi après le merge (owner — irréversible ou hors dépôt)"
    echo "Jamais exécuté par la boucle. Les commandes exactes sont dans chaque fiche.$ttl"
    echo
  fi
  ttl=""
  while IFS="$US" read -r t id _ wave _ f; do
    [[ "$t" == T && "$(status_of "$id")" == blocked ]] || continue
    [[ -z "$W" || "${wave:-1}" == "$W" ]] || continue
    ttl="$ttl
- **$id** — $(fm "$f" title) → branche \`parked/$id\`"
  done < <(task_table | as_us)
  if [[ -n "$ttl" ]]; then
    echo "### Parqués — NON inclus"
    echo "$ttl"
    echo
  fi
}
issue_num_of() { cat "$STATE_DIR/tasks/num-$1" 2>/dev/null; }
