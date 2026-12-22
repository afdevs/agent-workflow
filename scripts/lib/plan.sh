# lib/plan.sh — `agent plan` : l'équipe de planification, sans humain.
#
# Sourcé par autorun-queue.sh en mode plan : run_agent, log, limites
# d'usage et lecture des verdicts viennent de lui. Compatible bash 3.2.
#
#   analyste ──▶ chercheur ──▶ PM ──▶ UX ──▶ architecte ──▶ planificateur
#   brief.md     research.md   prd.md  ux.md  architecture.md   .agent/ : jalons,
#                                             + ADR             épopées, tickets
#
# Chaque étape est un agent neuf avec son rôle (agents/<rôle>.md) ; elle écrit UN
# artefact, que l'orchestrateur commite aussitôt : relancer reprend après la
# dernière étape faite. Aucune question en direct : ce que seul le propriétaire
# peut trancher devient une ligne du registre .agent/DECISIONS.md, avec un défaut
# recommandé, et l'équipe avance sur ce défaut. La porte 1 relit le lot d'un coup.
#
# Les entrées varient, l'équipe aussi : une idée en une phrase, un document
# (roadmap, spec, PRD — adopté, pas réécrit), une maquette HTML interactive aux
# données factices (la référence des écrans, extraite, pas redessinée), ou un
# mélange. Projet vierge (greenfield : l'architecte choisit la pile, M1 commence
# par un squelette qui marche) ou existant (brownfield : la pile est un fait).
# Chaque rôle se saute quand il n'a rien à apporter.

PLAN_STAGES="analyst researcher pm ux architect planner"
SPEC=""; ADR_DIR=""

stage_artifact() {
  case "$1" in
    analyst) echo "$SPEC/brief.md" ;;      researcher) echo "$SPEC/research.md" ;;
    pm) echo "$SPEC/prd.md" ;;             ux) echo "$SPEC/ux.md" ;;
    architect) echo "$SPEC/architecture.md" ;;
    planner) echo "$PLAN_SUMMARY" ;;
  esac
}
stage_title() {
  case "$1" in
    analyst) echo "business analyst" ;;    researcher) echo "technical researcher" ;;
    pm) echo "product manager" ;;          ux) echo "UX designer" ;;
    architect) echo "software architect" ;;
    planner) echo "delivery planner (product owner / scrum master)" ;;
  esac
}
stage_paths() { # ce que l'étape a le droit d'écrire
  case "$1" in
    architect) echo "$SPEC/architecture.md, $ADR_DIR/" ;;
    planner) echo "$AGENT_DIR/ (never $STATE_DIR/), CONTEXT.md" ;;
    *) stage_artifact "$1" ;;
  esac
}
upstream_list() { # les artefacts déjà produits, dans l'ordre de l'équipe
  local f n
  for f in input brief research prd ux architecture; do
    [[ -s "$SPEC/$f.md" ]] || continue
    case "$f" in
      input) echo "- $SPEC/input.md — the owner's request: the source of truth for intent" ;;
      brief) echo "- $SPEC/brief.md — analyst's brief" ;;
      research) echo "- $SPEC/research.md — research report" ;;
      prd) echo "- $SPEC/prd.md — product requirements (FR-n, NFR-n, epics, milestones)" ;;
      ux) echo "- $SPEC/ux.md — UX specification" ;;
      architecture) echo "- $SPEC/architecture.md — architecture" ;;
    esac
  done
  n="$(ls "$ADR_DIR"/*.md 2>/dev/null | wc -l | tr -d ' ')"
  (( n > 0 )) && echo "- $ADR_DIR/ — $n architecture decision record(s)"
  [[ -f CONTEXT.md ]] && echo "- CONTEXT.md — the project's glossary"
  return 0
}
# Les sources du propriétaire, lues depuis le manifeste input.md.
src_list() { [[ -s "$SPEC/input.md" ]] && awk -v k="$1" '$1 == "-" && $2 == k ":" { print $3 }' "$SPEC/input.md" | tr '\n' ' ' | sed 's/ *$//'; }
sources_guide() {
  local ctx protos docs
  ctx="$(policy project)"; protos="$(src_list prototype)"; docs="$(src_list document)"
  echo "## How to read the owner's sources ($SPEC/input.md)"
  if [[ "$ctx" == greenfield ]]; then cat <<'EOF'
- Project: GREENFIELD — there is no application code yet. Stack and structure
  are choices: the architect makes them (one ADR each; boring, mainstream; when
  there is a prototype, prefer what it is built with). M1 starts with a walking
  skeleton: scaffold, the build/test/smoke commands, one real path through
  every layer.
EOF
  else cat <<'EOF'
- Project: BROWNFIELD — the code exists. Its stack, structure and conventions
  are facts to follow, not choices to revisit; an ADR only for a genuinely new
  choice. Plan changes to what exists; never rebuild what is already there.
EOF
  fi
  [[ -n "$protos" ]] && cat <<EOF
- Prototype ($protos): the owner's picture of the product. Its screens,
  fields, labels, navigation and interactions ARE the requirements: extract
  them, do not redesign them. Its data is FAKE — it shows shapes (entities,
  fields, formats), never values to keep and never rules. Logic its scripts fake
  (totals, filters, sorting, statuses, permissions) is a business rule only the
  owner can confirm: a ledger row whose recommended default is the prototype's
  behaviour. What it does not show (persistence, errors, empty and loading
  states, authorization, edge cases) is yours to specify from the repository's
  conventions — or a ledger row when it is a rule.
EOF
  [[ -n "$docs" ]] && cat <<EOF
- Document(s) ($docs): a roadmap, spec or PRD already written. Adopt it: keep
  its wording, its order and its scope; structure it, number it, make it
  testable — never rewrite or widen it. Where it contradicts the repository,
  the repository is the fact and the contradiction is a ledger row.
EOF
  grep -q '^## Owner.s words' "$SPEC/input.md" 2>/dev/null && cat <<'EOF'
- The owner's words (in input.md): intent and priorities. They win over a
  document they contradict.
EOF
  return 0
}
stage_deliverable() {
  local protos; protos="$(src_list prototype)"
  case "$1" in
    analyst) cat <<EOF
Write $SPEC/brief.md following the brief template of your role. Its
front-matter says whether external research is needed (\`research: needed|none\`)
and whether the work has a user interface (\`ui: yes|no\`).
EOF
;;
    researcher) cat <<EOF
Write $SPEC/research.md following the report template of your role: answer the
brief's open research questions with current, sourced facts (WebSearch /
WebFetch; every claim that matters has a URL). If the brief raises nothing
worth researching, write nothing and answer STAGE: SKIP.
EOF
;;
    pm) cat <<EOF
Write $SPEC/prd.md following the PRD template of your role: stable FR-<n> and
NFR-<n> ids, testable acceptance criteria, epics E<n>, and milestones M<n> where
M1 is the vertical slice. Front-matter \`ui: yes|no\`.
EOF
[[ -n "$protos" ]] && echo "Every screen and interaction of the prototype maps to FRs; each FR cites its prototype page."
;;
    ux)
      if [[ -n "$protos" ]]; then cat <<EOF
A prototype is given ($protos): DERIVE $SPEC/ux.md from it, do not design
anew. Follow the template of your role, and for each screen name its prototype
file (and anchor): fields, labels and actions exactly as shown; the states it
shows and the ones it lacks (specified here, or a ledger row). Add a section
"Data seen in the prototype": the entities, fields and formats its fake data
implies — input for the architect, never seed data.
EOF
      else cat <<EOF
Write $SPEC/ux.md following the template of your role. If the PRD has no user
interface in scope, write nothing and answer STAGE: SKIP.
EOF
      fi ;;
    architect) cat <<EOF
Write $SPEC/architecture.md following the template of your role, and one ADR
per decision that is expensive to reverse, as $ADR_DIR/NNNN-kebab-title.md
(continue the numbering of the ADRs already there). Its "Quality gates" section
names the exact build / test / smoke commands — verified to exist in the repo,
or specified as the first thing M1 must create.
EOF
;;
    planner) cat <<EOF
Run the doc-triage skill in PLAN MODE. It is copied at $STATE_DIR/doc-triage/
(SKILL.md, references/, assets/): read SKILL.md, then its "Plan mode" section,
and follow it exactly. Inputs: everything listed above. Outputs, in $AGENT_DIR/:
queue/ (milestone M1's tickets), EPICS.md, WAVES.md (one row per milestone),
GATES.md, DECISIONS.md, PLAN-SUMMARY.md. Keep these front-matter keys of
$GATES as they are: plan, spec_dir, adr_dir, project, prototype, decision_gate.
EOF
[[ -n "$protos" ]] && cat <<EOF
Every ticket that builds or changes a screen carries \`ref:\` (its prototype
page, e.g. \`ref: $(case "${protos%% *}" in *.html|*.htm) echo "${protos%% *}" ;; *) echo "${protos%% *}<page>.html" ;; esac)\`) and a \`verify:\` scenario: the
developer, the reviewer and QA all check the result against that page.
EOF
;;
  esac
}
stage_prompt() { # stage_prompt <étape>
  local st="$1"
  cat <<EOF
PLAN STAGE: $st — you are the team's $(stage_title "$st"), running unattended.
No human will answer: never ask a question, never end by offering options.
Decide, write, finish.

## Where things are
- Repository: the current directory. Read it before writing anything about it.
- Plan folder: $SPEC/
$(upstream_list)
- Decision ledger: $DECISIONS
- ADR folder: $ADR_DIR/

$(sources_guide)

## Your deliverable
$(stage_deliverable "$st")

## Decisions — never interrogate, never guess
Answer yourself every question that the repository, the owner's request or the
upstream artifacts answer, and say where the answer came from. A question only
the owner can answer — scope, a business rule (pricing, tax, eligibility,
limits, retention, permissions, legal wording), a trade-off with no defensible
default — becomes ONE section appended at the end of $DECISIONS, exactly:

## D-NN — the question, answerable on its own?

- a) first option
- b) second option

Recommended: a — why
Impact: what it changes (tickets, behavior)

Answer:
Status: open

Continue the existing numbering; never duplicate a decision already there.
Leave "Answer:" empty: only the owner writes there. Then go on
AS IF the recommended default were accepted, and cite the row (D-NN) wherever
you relied on it. Keep the batch short: only questions whose answer changes the
product or the plan. The owner answers the whole ledger once, before any code.

## Boundaries
- Write only: $(stage_paths "$st"), and new sections in $DECISIONS.
- Never write application code. Never run git commit, push, reset or checkout:
  the orchestrator commits each stage.

Finish with exactly one line, last, nothing after it:
STAGE: DONE
STAGE: SKIP <why>      nothing for this role here (e.g. no user interface)
STAGE: BLOCKED <why>   the deliverable cannot be produced at all (one line)
EOF
}

# ---- les sources du propriétaire --------------------------------------------
src_kind() { # prototype (du HTML) | document
  local p="$1"
  if [[ -d "$p" ]]; then
    local nh nm
    nh="$(find "$p" -maxdepth 3 \( -iname '*.html' -o -iname '*.htm' \) -not -path '*/node_modules/*' 2>/dev/null | wc -l | tr -d ' ')"
    nm="$(find "$p" -maxdepth 3 \( -iname '*.md' -o -iname '*.pdf' -o -iname '*.docx' -o -iname '*.txt' \) -not -path '*/node_modules/*' 2>/dev/null | wc -l | tr -d ' ')"
    if (( nh > 0 && nh >= nm )); then echo prototype; else echo document; fi
    return
  fi
  case "$(printf '%s' "$p" | tr '[:upper:]' '[:lower:]')" in *.html|*.htm) echo prototype ;; *) echo document ;; esac
}
src_sum() { # empreinte d'un fichier ou d'un dossier (pour voir qu'une source a changé)
  if [[ -d "$1" ]]; then
    (cd "$1" && find . -type f -not -path '*/.git/*' -not -path '*/node_modules/*' | LC_ALL=C sort \
      | while IFS= read -r f; do cksum "$f"; done) | cksum | awk '{ print $1 }'
  else cksum < "$1" | awk '{ print $1 }'; fi
}
# Une source suivie par git reste où elle est ; sinon elle est copiée dans le
# dossier du plan, pour que chaque worktree (développeur, relecteur, QA) l'ait.
src_place() { # src_place <chemin> <genre> → chemin dans le dépôt
  local p="${1%/}" root dest
  root="$(repo_root)"
  case "$p" in "$root"/*) p="${p#"$root"/}" ;; esac
  if [[ "$p" != /* && -n "$(git ls-files -- "$p" 2>/dev/null | head -n 1)" ]]; then
    [[ -d "$p" ]] && p="$p/"; echo "$p"; return 0
  fi
  if [[ "$2" == prototype ]]; then dest="$SPEC/prototype"; else dest="$SPEC/sources"; fi
  mkdir -p "$dest"; dest="$dest/$(basename "$p" | tr ' ' '-')"
  rm -rf "$dest"
  if [[ -d "$p" ]]; then
    cp -R "$p" "$dest" && rm -rf "$dest/.git" && find "$dest" -name node_modules -type d -prune -exec rm -rf {} + 2>/dev/null
    dest="$dest/"
  else
    cp "$p" "$dest"
  fi
  local kb; kb="$(du -sk "$dest" 2>/dev/null | awk '{ print $1 }')"
  (( ${kb:-0} > 51200 )) && echo "⚠ $dest pèse $(( kb / 1024 )) Mo (commité tel quel) — allège-le si c'est inutile" >&2
  echo "$dest"
}
src_desc() { # une ligne de description, pour le manifeste
  local p="$1" k="$2" n entry
  if [[ "$k" == prototype ]]; then
    if [[ -d "$p" ]]; then
      n="$(find "$p" \( -iname '*.html' -o -iname '*.htm' \) -not -path '*/node_modules/*' 2>/dev/null | wc -l | tr -d ' ')"
      entry="$(cd "$p" && { ls index.html 2>/dev/null || find . \( -iname '*.html' -o -iname '*.htm' \) | LC_ALL=C sort | head -n 1; } | sed 's|^\./||')"
      echo "interactive HTML prototype, fake data — $n page(s), entry $entry"
    else echo "interactive HTML prototype page, fake data"; fi
  else
    if [[ -d "$p" ]]; then echo "folder of documents ($(find "$p" -type f | wc -l | tr -d ' ') file(s))"
    else echo "document"; fi
  fi
}
# Projet vierge ou existant : compté sur le code suivi, hors docs, specs et maquettes.
project_context() { # project_context [préfixes à ignorer…]
  local v n
  v="$(policy project)"
  [[ "$v" == greenfield || "$v" == brownfield ]] && { echo "$v"; return; }
  n="$(git ls-files 2>/dev/null \
    | awk -v ex="$* $SPEC/" 'BEGIN { m = split(ex, x, " ") } { for (i = 1; i <= m; i++) if (x[i] != "" && index($0, x[i]) == 1) next; print }' \
    | grep -Ev '^(docs?|\.agent|\.github|\.claude|\.vscode)/' \
    | grep -Eiv '(^|/)(readme|license|changelog|contributing|claude|context|agents)[^/]*$|\.(md|txt|pdf|docx?|png|jpe?g|gif|svg|webp)$|(^|/)\.[^/]+$' \
    | wc -l | tr -d ' ')"
  if (( n <= 3 )); then echo greenfield; else echo brownfield; fi
}
plan_manifest() { # plan_manifest <idée> [sources…] → input.md sur stdout
  local idea="$1" p k place protos="" lines="" ctx
  shift
  for p in "$@"; do
    k="$(src_kind "$p")"
    place="$(src_place "$p" "$k")" || return 1
    [[ "$k" == prototype ]] && protos="$protos $place"
    lines="$lines- $k: $place — $(src_desc "$place" "$k") (sum $(src_sum "$place"))
"
  done
  ctx="$(project_context $protos)"
  echo "# Request"
  echo
  echo "project: $ctx"
  if [[ -n "$lines" ]]; then
    echo
    echo "## Sources"
    printf '%s' "$lines"
  fi
  if [[ -n "$idea" ]]; then
    echo
    echo "## Owner's words"
    echo
    echo "$idea"
  fi
}

# Une étape est faite quand elle a ABOUTI (DONE ou SKIP), pas quand son fichier
# existe : un artefact partiel (timeout, BLOCKED) se refait à la reprise.
# Le registre $SPEC/.stages est commité avec le plan.
stage_mark() { # stage_mark <étape> done|skip
  local f="$SPEC/.stages"
  { [[ -f "$f" ]] && grep -v "^$1 " "$f"; echo "$1 $2"; } > "$f.tmp"; mv -f "$f.tmp" "$f"
}
stage_unmark() { local f="$SPEC/.stages"; [[ -f "$f" ]] || return 0; grep -v "^$1 " "$f" > "$f.tmp"; mv -f "$f.tmp" "$f"; }
stage_state() { # → done | skip | vide
  if [[ -f "$SPEC/.stages" ]]; then awk -v s="$1" '$1 == s { print $2 }' "$SPEC/.stages" | tail -n1; return; fi
  # plan d'avant le registre : un artefact présent vaut étape faite
  [[ -s "$(stage_artifact "$1")" ]] && { [[ "$1" != planner || -n "$(queue_files)" ]]; } && echo done
  return 0
}
# Re-planifier : l'ancienne queue part de côté (le planificateur ne peut pas
# supprimer de fichiers, et des tickets périmés tourneraient). Refusé une fois
# le run commencé : ce qui est fait ou en cours ne se jette pas.
plan_reset_queue() {
  local f st n=0 bak
  for f in "$STATE_DIR"/state/*; do
    [[ -e "$f" ]] || continue
    st="$(cat "$f")"; case "$st" in done|running) n=$(( n + 1 )) ;; esac
  done
  if (( n > 0 )); then
    log "✘ $n ticket(s) déjà faits ou en cours : re-planifier jetterait leur travail."
    log "  → le jalon suivant se planifie seul (auto_chain) ; pour un nouveau plan : une nouvelle branche"
    return 1
  fi
  [[ -n "$(queue_files)$(ls "$WAVES" "$EPICS" "$PLAN_SUMMARY" 2>/dev/null)" ]] || return 0
  bak="$STATE_DIR/prev-plan/$(date +%Y%m%d-%H%M%S)"; mkdir -p "$bak"
  [[ -d "$QUEUE_DIR" ]] && mv "$QUEUE_DIR" "$bak/queue"
  for f in "$WAVES" "$EPICS" "$PLAN_SUMMARY"; do [[ -f "$f" ]] && mv "$f" "$bak/"; done
  rm -rf "$STATE_DIR/state" "$STATE_DIR/attempts"
  log "· ancienne queue mise de côté : $bak"
}

# Le front-matter d'un artefact (research: none, ui: no…).
art_fm() { [[ -f "$1" ]] && fm "$1" "$2" | tr '[:upper:]' '[:lower:]'; }

plan_paths() { # les chemins que le plan commite
  local p
  for p in "$SPEC" "$ADR_DIR" "$AGENT_DIR" CONTEXT.md; do [[ -e "$p" ]] && echo "$p"; done
}
plan_commit() { # plan_commit <message>
  local paths=() p
  while IFS= read -r p; do paths+=("$p"); done < <(plan_paths)
  (( ${#paths[@]} )) || return 0
  [[ -n "$(git status --porcelain --untracked-files=all -- "${paths[@]}" ":(exclude)$STATE_DIR" 2>/dev/null)" ]] || return 0
  git add -A -- "${paths[@]}" ":(exclude)$STATE_DIR" >/dev/null 2>&1
  # Les sources copiées (maquette, documents) entrent même si le .gitignore du
  # projet les exclut (dist/, build/…) : sinon les worktrees ne les auraient pas.
  for p in "$SPEC/prototype" "$SPEC/sources"; do [[ -d "$p" ]] && git add -f -- "$p" >/dev/null 2>&1; done
  if git commit -q -m "docs(plan): $1" -- "${paths[@]}" ":(exclude)$STATE_DIR" >>"$LOG" 2>&1; then
    log "commit : docs(plan): $1"
  else
    log "⚠ commit refusé (hooks ?) — $1 reste non commité"
  fi
}
# Une étape qui écrit hors de son périmètre : signalé, jamais commité.
plan_strays() {
  git status --porcelain --untracked-files=all 2>/dev/null \
    | awk -v s="$SPEC/" -v a="$ADR_DIR/" -v g="$AGENT_DIR/" '{ p = substr($0, 4); gsub(/^"|"$/, "", p) }
        index(p, s) != 1 && index(p, a) != 1 && index(p, g) != 1 && p != "CONTEXT.md" { print p }' \
    | head -n 8 | tr '\n' ' '
}

run_stage() { # run_stage <étape> → 0 | 1 échec
  local st="$1" art rc text v why strays before
  art="$(stage_artifact "$st")"
  before="$(plan_strays)"
  log "▶ $(stage_title "$st") → $art"
  run_agent "plan-$st" "$PWD" "$PLAN_MODEL" "$PLAN_TURNS" "$PLAN_TIMEOUT" "$PLAN_TOOLS" "$(stage_prompt "$st")" "$st"
  rc=$?
  (( rc == 77 )) && return 1
  text="$(result_text "$LAST_JSON")"; printf '%s\n' "$text" > "$RUN_DIR/$st.md"
  (( rc != 0 )) && explain_failure "$rc" "$PLAN_TIMEOUT"
  strays="$(plan_strays)"
  [[ -n "$strays" && "$strays" != "$before" ]] && log "⚠ $st a écrit hors de son périmètre (non commité) : $strays"
  v="$(verdict_of "$text" STAGE)"; why="$(verdict_rest "$text" STAGE)"
  case "$v" in
    SKIP) log "· $st : rien à faire — ${why:-sans raison}"; stage_mark "$st" skip; plan_commit "$st (sans objet : ${why:-—})"; return 0 ;;
    BLOCKED) stage_unmark "$st"; plan_commit "$st (partiel)"; log "✘ $st bloquée — ${why:-sans raison} (rapport : $RUN_DIR/$st.md)"; return 1 ;;
    DONE) ;;
    *)
      if (( rc == 0 )) && [[ -s "$art" ]]; then log "⚠ $st sans ligne STAGE: lisible — artefact présent, accepté"
      else log "✘ $st n'a pas abouti (rc=$rc${FAIL_REASON:+, $FAIL_REASON}) — rapport : $RUN_DIR/$st.md"; return 1; fi ;;
  esac
  if [[ ! -s "$art" ]]; then log "✘ $st annonce DONE mais $art est vide ou absent"; return 1; fi
  if [[ "$st" == planner ]] && ! planner_checks; then stage_unmark "$st"; return 1; fi
  stage_mark "$st" done
  plan_commit "$st"
  log "✔ $st"
  return 0
}
# Ce que le planificateur émet passe les contrôles d'une queue de porte 1.
planner_checks() {
  local bad="" f
  [[ -n "$(queue_files)" ]] || bad="$bad aucune tâche dans $QUEUE_DIR ;"
  [[ -f "$WAVES" ]] || bad="$bad $WAVES absent ;"
  [[ -f "$GATES" ]] || bad="$bad $GATES absent ;"
  bad="$bad$(graph validate | awk -F'\t' '$1 == "ERR" { printf " %s ;", $2 }')"
  for f in $(queue_files); do
    [[ "$(fm "$f" risk)" == owner ]] && continue
    [[ -n "$(fm "$f" gate)" ]] || bad="$bad $f sans gate ;"
  done
  [[ -z "${bad// /}" ]] && return 0
  log "✘ queue émise refusée :$bad"
  log "  → corrige à la main, ou relance l'étape : agent plan --from planner"
  return 1
}

plan_usage() {
  cat <<'EOF'
agent plan [maquette/] [document.md…] ["idée"] [options]
                                       l'équipe planifie, sans te poser de question

  Sources, à mélanger librement :
    un dossier ou un .html   maquette interactive (données factices) : les écrans
                             en sont extraits ; chaque ticket d'écran y renvoie (ref:)
    un autre fichier/dossier roadmap, spec, PRD… : adopté, pas réécrit
    du texte                 l'idée, ou tes consignes
  Hors git, une source est copiée dans docs/specs/<plan>/. Projet vierge ou
  existant : détecté (clé project: de .agent/GATES.md pour forcer).

  analyste → chercheur → PM (PRD) → UX → architecte (archi + ADR) → planificateur
  (jalons, épopées, tickets du jalon M1). Les questions qui te reviennent vont,
  en un seul lot, dans .agent/DECISIONS.md — tu y réponds à la porte 1.

  --name <slug>       nom du plan (dossier docs/specs/<slug>/, titres des jalons)
  --from <étape>      refaire à partir de cette étape (les suivantes aussi)
  --only <étape>      refaire cette étape seule
  --quick             planificateur seul, directement sur le document (petit
                      changement, ou un PRD déjà écrit)
  --no-research       sans chercheur      --no-ux   sans designer UX
  étapes : analyst researcher pm ux architect planner

  Relancer sans option reprend après la dernière étape faite.
EOF
}

plan_main() {
  local input="" name="" from="" only="" quick=0 nores=0 noux=0 stages st started=0 redo slug rc
  local srcs=() idea="" man
  while (( $# )); do
    case "$1" in
      --name) name="${2:-}"; shift 2 ;;
      --from) from="${2:-}"; shift 2 ;;
      --only) only="${2:-}"; shift 2 ;;
      --quick) quick=1; shift ;;
      --no-research) nores=1; shift ;;
      --no-ux) noux=1; shift ;;
      -h|--help) plan_usage; return 0 ;;
      -*) echo "option inconnue : $1" >&2; plan_usage >&2; return 1 ;;
      *) # un chemin relatif s'entend depuis le dossier où l'on a lancé la commande
         if [[ "$1" != /* && -e "${AGENT_ORIG_PWD:-$PWD}/$1" ]]; then
           srcs+=("$(cd "$(dirname "${AGENT_ORIG_PWD:-$PWD}/${1%/}")" && pwd)/$(basename "${1%/}")")
         elif [[ -e "$1" ]]; then srcs+=("$1"); else idea="${idea:+$idea }$1"; fi
         input="${input:+$input }$1"; shift ;;
    esac
  done
  for st in "$from" "$only"; do
    [[ -z "$st" ]] && continue
    case " $PLAN_STAGES " in *" $st "*) ;; *) echo "étape inconnue : $st ($PLAN_STAGES)" >&2; return 1 ;; esac
  done

  # Le plan se commite sur la branche d'intégration — jamais sur le tronc.
  if [[ -z "$INTEGRATION_BRANCH" ]] || is_protected_branch "$INTEGRATION_BRANCH"; then
    echo "branche '${INTEGRATION_BRANCH:-détachée}' : le plan se commite sur la branche des agents, jamais sur le tronc." >&2
    echo "→ git switch -c agent/develop   (ou un worktree dédié), puis agent plan" >&2
    return 1
  fi

  claude_logged_in
  if (( $? == 1 )); then
    echo "profil Claude ${CLAUDE_CONFIG_DIR:-par défaut (~/.claude)} NON CONNECTÉ — l'équipe ne pourrait pas travailler." >&2
    echo "→ $(claude_profiles_hint)" >&2
    echo "→ ou : claude, puis /login" >&2
    return 1
  fi
  rm -f "$STATE_DIR/auth_failed"
  mkdir -p "$AGENT_DIR"
  [[ -f "$GATES" ]] || cp "$TEMPLATES_DIR/GATES.md" "$GATES"
  [[ -f "$DECISIONS" ]] || cp "$TEMPLATES_DIR/DECISIONS.md" "$DECISIONS"

  # Où vivent les spécifications : un dossier par plan, dans le dépôt.
  if [[ -n "$name" ]]; then slug="$name"
  elif [[ -n "$(policy spec_dir)" ]]; then slug="$(basename "$(policy spec_dir)")"
  elif (( ${#srcs[@]} )); then slug="$(basename "${srcs[0]%/}")"; slug="${slug%.*}"
  else slug="$(printf '%s' "$idea" | awk '{ for (i = 1; i <= NF && i <= 5; i++) printf "%s ", $i }')"; fi
  slug="$(printf '%s' "$slug" | tr '[:upper:]' '[:lower:]' | tr -cs 'a-z0-9' '-' | sed 's/^-*//; s/-*$//' | cut -c1-40)"
  [[ -z "$slug" ]] && slug=plan
  SPEC="$(policy spec_dir)"
  [[ -z "$SPEC" || -n "$name" ]] && SPEC="docs/specs/$slug"
  ADR_DIR="$(policy adr_dir)"
  if [[ -z "$ADR_DIR" ]]; then
    for st in docs/adr docs/adrs doc/adr adr docs/decisions docs/architecture/decisions; do
      [[ -d "$st" ]] && { ADR_DIR="$st"; break; }
    done
  fi
  ADR_DIR="${ADR_DIR:-docs/adr}"
  # Un plan par branche d'intégration : ses jalons, sa queue, ses releases.
  if [[ -n "$(policy spec_dir)" && "$(policy spec_dir)" != "$SPEC" && -n "$(queue_files)" ]]; then
    echo "cette branche porte déjà le plan $(policy spec_dir) — un nouveau plan vit sur sa propre branche :" >&2
    echo "→ git worktree add ../$(basename "$(repo_root)")-$slug -b agent/$slug && cd ../$(basename "$(repo_root)")-$slug && agent plan …" >&2
    return 1
  fi
  mkdir -p "$SPEC"

  # La demande du propriétaire : un manifeste de ses sources (maquette, documents)
  # et de ses mots. Les sources hors git sont copiées dans le plan.
  if [[ -n "$input" ]]; then
    local prev=""; [[ -s "$SPEC/input.md" ]] && prev="$(cat "$SPEC/input.md")"
    man="$(plan_manifest "$idea" ${srcs[@]+"${srcs[@]}"})" || return 1
    printf '%s\n' "$man" > "$SPEC/input.md"
    # Une autre demande sur le même plan : tout ce qui en découle est à refaire.
    if [[ -n "$prev" && "$prev" != "$(cat "$SPEC/input.md")" && -z "$from" && -z "$only" ]]; then
      from=analyst; (( quick )) && from=planner
      echo "demande modifiée — le plan est refait depuis : $from" >&2
    fi
  elif [[ ! -s "$SPEC/input.md" ]]; then
    plan_usage >&2; return 1
  fi
  [[ -n "$(policy plan)" ]] || policy_set plan "$slug"
  policy_set spec_dir "$SPEC"
  policy_set adr_dir "$ADR_DIR"
  st="$(awk '$1 == "project:" { print $2; exit }' "$SPEC/input.md")"
  [[ -n "$st" ]] && policy_set project "$st"
  [[ -n "$(src_list prototype)$(policy prototype)" ]] && policy_set prototype "$(src_list prototype)"
  mkdir -p "$STATE_DIR"; rm -rf "$STATE_DIR/doc-triage"; cp -R "$SKILL_DIR" "$STATE_DIR/doc-triage"

  # --quick se souvient de lui-même : une reprise ne convoque pas toute l'équipe.
  [[ -z "$input$from$only" && "$(policy plan_team)" == quick ]] && quick=1
  if (( quick )); then policy_set plan_team quick; else policy_set plan_team full; fi
  stages="$PLAN_STAGES"
  # --from / --only explicites priment sur --quick (sinon rien ne tournerait).
  (( quick )) && [[ -z "$only" && ( -z "$from" || "$from" == planner ) ]] && stages="planner"
  [[ -n "$only" ]] && stages="$only"
  PLAN_PHASE=1; RUN_DIR="$STATE_DIR/logs/plan"; mkdir -p "$RUN_DIR"; LOG_TAG="plan"
  # Plan d'avant le registre des étapes : on le reconstruit une fois, d'après les artefacts.
  if [[ ! -f "$SPEC/.stages" ]]; then
    for st in $PLAN_STAGES; do [[ "$(stage_state "$st")" == done ]] && echo "$st done"; done > "$SPEC/.stages"
  fi
  log "=== plan « $(plan_name) » | $(policy project) | $SPEC | ADR : $ADR_DIR | modèle $PLAN_MODEL | étapes : $stages ==="
  [[ -n "$(src_list prototype)" ]] && log "maquette : $(src_list prototype) — les écrans en sont extraits, ses données sont factices"
  [[ -n "$(src_list document)" ]] && log "document(s) : $(src_list document) — adoptés, pas réécrits"
  plan_commit "demande du propriétaire"

  for st in $stages; do
    redo=0
    [[ -n "$only" ]] && redo=1
    if [[ -n "$from" ]]; then
      [[ "$st" == "$from" ]] && started=1
      (( started )) || { log "· $st : gardée (--from $from)"; continue; }
      redo=1
    fi
    if (( ! redo )); then
      case "$(stage_state "$st")" in
        done) log "· $st : déjà faite ($(stage_artifact "$st"))"; continue ;;
        skip) log "· $st : déjà jugée sans objet"; continue ;;
      esac
    fi
    stage_unmark "$st"
    if [[ "$st" == planner ]]; then plan_reset_queue || return 1; fi
    if [[ "$st" == researcher ]] && { (( nores )) || [[ "$(art_fm "$SPEC/brief.md" research)" == none ]]; }; then
      if (( nores )); then log "· researcher : sautée (--no-research)"; else log "· researcher : sans objet (brief : research: none)"; fi
      continue
    fi
    if [[ "$st" == ux ]] && { (( noux )) || [[ "$(art_fm "$SPEC/prd.md" ui)" == no || ( ! -s "$SPEC/prd.md" && "$(art_fm "$SPEC/brief.md" ui)" == no ) ]]; }; then
      log "· ux : sans objet (pas d'interface)"; continue
    fi
    run_stage "$st"; rc=$?
    if (( rc != 0 )); then
      log "plan interrompu à l'étape $st — corrige puis : agent plan   (reprise ici ; --from $st pour la refaire)"
      return "$rc"
    fi
  done
  plan_report
  return 0
}

plan_report() {
  local n_t n_e n_w n_open n_adr unc
  n_t="$(queue_files | wc -l | tr -d ' ')"
  n_e="$(epic_table | wc -l | tr -d ' ')"
  n_w="$(waves_table | wc -l | tr -d ' ')"
  n_open="$(dec_count open)"
  n_adr="$(ls "$ADR_DIR"/*.md 2>/dev/null | wc -l | tr -d ' ')"
  unc="$(fr_uncovered)"
  LOG_TAG=""
  log "=== plan prêt ==="
  {
    echo
    echo "${c_b}PLAN PRÊT${c_0} — $(plan_name)"
    echo "  Spécifications : $SPEC/  ($(cd "$SPEC" 2>/dev/null && ls *.md 2>/dev/null | tr '\n' ' '))"
    echo "  ADR            : $n_adr dans $ADR_DIR/"
    echo "  Livraison      : $n_w jalon(s) · $n_e épopée(s) · $n_t ticket(s) pour M1 (les jalons suivants se trient seuls)"
    [[ -n "${unc// /}" ]] && echo "  ${c_warn}⚠ exigences couvertes par aucun ticket ni jalon : $unc${c_0}"
    echo "  Décisions      : ${c_b}$n_open à trancher${c_0} (chacune avec un défaut recommandé)"
    echo
    echo "${c_b}PORTE 1${c_0} — la seule fois où l'on t'attend avant le code :"
    echo "  1. ${c_b}agent decisions --ask${c_0} — réponds une par une (ou après « Answer: » dans $DECISIONS ; sans réponse : l'option recommandée, marquée provisoire)"
    echo "  2. relis ${c_b}$PLAN_SUMMARY${c_0} (et, au besoin, $SPEC/prd.md + les ADR)"
    echo "  3. ${c_b}agent approve${c_0} — publie jalons, épopées et tickets sur GitHub"
    echo "  4. ${c_b}tmux new -d -s run 'agent run'${c_0}"
  } | tee -a "$LOG"
}
