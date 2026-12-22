# lib/guards.sh — ce que la boucle garantit sans compter sur un agent : pas de
# push par un agent, pas de politique modifiée par un ticket, pas de secret
# poussé. Sourcé par autorun-queue.sh après common.sh. Compatible bash 3.2.

# ------------------------------------------------------------------- push ---
# --disallowedTools compare des PRÉFIXES : « git push » est refusé, mais pas
# « git -C . push » ni un push lancé depuis python. On coupe donc plus bas, dans
# git : toute URL de push devient une adresse sans transport. Env du seul agent
# (à appeler dans son sous-shell) ; l'orchestrateur, lui, garde son push.
_git_cfg() { # _git_cfg <clé> <valeur> — une entrée de config git par l'environnement
  local n="${GIT_CONFIG_COUNT:-0}"
  export "GIT_CONFIG_KEY_$n=$1" "GIT_CONFIG_VALUE_$n=$2" GIT_CONFIG_COUNT=$(( n + 1 ))
}
block_agent_push() {
  local dead="push-reserve-a-l-orchestrateur://" r u p
  for p in https:// http:// ssh:// git:// git@; do _git_cfg "url.$dead.pushInsteadOf" "$p"; done
  for r in $(git remote 2>/dev/null); do
    # Un pushurl explicite échappe à pushInsteadOf : insteadOf, lui, s'y applique.
    while IFS= read -r u; do [[ -n "$u" ]] && _git_cfg "url.$dead.insteadOf" "$u"; done \
      < <(git config --get-all "remote.$r.pushurl" 2>/dev/null)
    while IFS= read -r u; do [[ -n "$u" ]] && _git_cfg "url.$dead.pushInsteadOf" "$u"; done \
      < <(git config --get-all "remote.$r.url" 2>/dev/null)
  done
  return 0
}

# -------------------------------------------------------------- politique ---
# Les fichiers qui disent ce que la boucle a le droit de faire (gates, décisions,
# queue…) appartiennent à l'orchestrateur et à toi. Un ticket qui y touche est
# ramené à sa base, dans un commit, AVANT son gate : ce qui est testé est ce qui
# atterrit.
restore_policy() { # restore_policy <wt> <base> <id> [chemin…] — défaut : toute la politique
  local wt="$1" base="$2" id="$3" f changed; shift 3
  (( $# )) || set -- "$GATES" "$DECISIONS" "$WAVES" "$EPICS" "$PLAN_SUMMARY" "$INBOX" "$QUEUE_DIR"
  changed="$(git -C "$wt" -c core.quotePath=false diff --name-only --no-renames "$base"..HEAD -- "$@")"
  [[ -n "$changed" ]] || return 0
  while IFS= read -r f; do
    if git -C "$wt" cat-file -e "$base:$f" 2>/dev/null; then git -C "$wt" checkout -q "$base" -- "$f"
    else git -C "$wt" rm -q -f -- "$f"; fi
  done <<<"$changed"
  git -C "$wt" commit -q --no-verify -m "chore($id): fichiers de l'orchestrateur rétablis" >/dev/null 2>&1
  log "⚠ $id a modifié des fichiers réservés à l'orchestrateur — rétablis : $(printf '%s' "$changed" | tr '\n' ' ')"
}

# ---------------------------------------------------------------- secrets ---
# Un secret poussé est un secret à révoquer : on cherche AVANT tout push, dans
# le diff ET dans l'historique de la branche. Motifs volontairement étroits (des
# jetons reconnaissables, pas « ça ressemble à un mot de passe ») : ce filet ne
# remplace ni gitleaks ni la protection de push de GitHub.
ENV_EXCLUDES=(':(exclude,glob)**/.env' ':(exclude,glob)**/.env.local' ':(exclude,glob)**/.env.*.local')
ENV_KEEP=(-e .env -e .env.local -e '.env.*.local')
SECRET_PATTERNS='clé privée	-----BEGIN ([A-Z]+ )*PRIVATE KEY-----
clé Stripe live	(sk|rk)_live_[0-9A-Za-z]{10,}
clé AWS	(AKIA|ASIA)[0-9A-Z]{16}
jeton GitHub	(gh[pousr]_[0-9A-Za-z]{36}|github_pat_[0-9A-Za-z_]{60,})
jeton GitLab	glpat-[0-9A-Za-z_-]{20}
jeton Slack	xox[abprs]-[0-9A-Za-z-]{20,}
clé Anthropic ou OpenAI	sk-(ant|proj|svcacct)-[0-9A-Za-z_-]{40,}
clé Supabase secrète	(sb_secret_[0-9A-Za-z_-]{20,}|sbp_[0-9a-f]{40})
clé Supabase service_role	eyJ[0-9A-Za-z_-]+\.[0-9A-Za-z_-]*(c2VydmljZV9yb2xl|NlcnZpY2Vfcm9sZ|zZXJ2aWNlX3JvbG)'
# Exemples publics : la doc d'AWS, et la clé de démo locale de Supabase.
SECRET_PUBLIC='(AKIA|ASIA)[0-9A-Z]*EXAMPLE|eyJ[0-9A-Za-z_-]+\.eyJpc3MiOiJzdXBhYmFzZS1kZW1v'
added_lines() { # stdin : un diff -U0 → « fichier<TAB>ligne ajoutée »
  awk '/^diff --git / { h = 1; next }
       h && /^\+\+\+ / { f = substr($0, 5); sub(/^b\//, "", f); sub(/\t$/, "", f); next }
       /^@@/ { h = 0; next }
       !h && /^\+/ { print f "\t" substr($0, 2) }'
}
secret_allowed() { # secret_allowed <fichier> — globs de secret_allow: (GATES.md)
  local g
  while IFS= read -r g; do
    # shellcheck disable=SC2053  # motif voulu
    [[ -n "$g" && "$1" == $g ]] && return 0
  done < <(policy secret_allow | tr ', ' '\n\n')
  return 1
}
secret_hits() { # secret_hits <wt> <plage> net|log → « fichier — nature », jamais la valeur
  local wt="$1" range="$2" cmd="diff" names added kind re f
  [[ "$3" == log ]] && cmd="log --format="
  names="$(git -C "$wt" -c core.quotePath=false $cmd --name-only --no-renames --diff-filter=A "$range")"
  added="$(git -C "$wt" -c core.quotePath=false $cmd -p -U0 --no-color --no-ext-diff --no-textconv --no-renames --src-prefix=a/ --dst-prefix=b/ "$range" \
           | added_lines | LC_ALL=C grep -vE "$SECRET_PUBLIC")"
  { while IFS= read -r f; do
      case "${f##*/}" in .env|.env.local|.env.*.local) printf '%s\t%s\n' "$f" "fichier d'environnement local" ;; esac
    done <<<"$names"
    while IFS="$TAB" read -r kind re; do
      printf '%s\n' "$added" | LC_ALL=C grep -E -e "$re" | cut -f1 | sort -u \
        | while IFS= read -r f; do printf '%s\t%s\n' "$f" "$kind"; done
    done <<<"$SECRET_PATTERNS"
  } | sort -u | while IFS="$TAB" read -r f kind; do
        secret_allowed "$f" || printf '%s — %s\n' "$f" "$kind"
      done
}
# → 0 rien à cacher | 1 secret dans le diff (constats pour l'agent dans <rapport>)
no_secrets() { # no_secrets <wt> <base> <id> <rapport>
  local wt="$1" base="$2" hits msg
  hits="$(secret_hits "$wt" "$base..HEAD" net)"
  if [[ -n "$hits" ]]; then
    { echo "Secret check failed — Blocking. These files must not be committed:"; echo
      printf '%s\n' "$hits" | sed 's/^/- /'; echo
      echo "Remove the value (or the file: git rm --cached) and commit. Read secrets from"
      echo "the environment; document the variable name in .env.example. Nothing was pushed;"
      echo "the orchestrator cleans the branch history once the diff is clean."; } > "$4"
    return 1
  fi
  [[ -n "$(secret_hits "$wt" "$base..HEAD" log)" ]] || return 0
  # Retiré du code, mais encore dans un commit : la branche n'a qu'un auteur, on
  # la condense en un seul commit propre plutôt que de pousser l'historique.
  msg="$(git -C "$wt" log --reverse --format='- %s' "$base..HEAD")"
  git -C "$wt" reset -q --soft "$base" || return 1
  if ! git -C "$wt" diff --cached --quiet; then
    git -C "$wt" commit -q --no-verify -m "feat($3): travail condensé (un secret retiré de l'historique)" -m "$msg" || return 1
  fi
  log "⚠ un commit intermédiaire contenait un secret — historique de la branche condensé avant push"
}
