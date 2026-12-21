# agent-workflow

Transformer un document de planification en tâches, et laisser des agents les
coder, les relire, les vérifier et les intégrer tout seuls — la nuit, pendant
que tu dors. **Tu interviens deux fois, pas plus** : au début pour trancher et
approuver, à la fin pour relire le PR.

## Les deux portes

```
 triage ──▶ ① DÉCISIONS & PLAN ──▶ ··· boucle autonome ··· ──▶ ② PR FINAL
            agent approve              (aucun humain)          tu relis, tu merges
```

| Porte | Quand | Toi | Commande |
|---|---|---|---|
| **① Décisions & plan** | avant le run | tu réponds **en une fois** au lot de décisions, tu relis le plan | `agent approve` |
| **② Revue finale** | fin du run | tu relis et merges le PR que la boucle a ouvert | — (GitHub/GitLab) |

Entre les deux, tout avance au vert, sans toi : gate shell → sceptiques qui
doivent échouer à réfuter → vérification de bout en bout → intégration →
PR empilé → gate d'intégration de fin de vague → triage automatique de la
vague suivante. La seule escalade en cours de route est le **slice-review** :
une vague qui ne peut pas être vérifiée.

## Les commandes

```bash
agent approve      # porte ① : approuver décisions + plan
agent run          # lancer la boucle (préflight d'abord)
agent status       # où j'en suis + quoi faire maintenant   ← EN CAS DE DOUTE : ÇA
agent finish       # porte ② à la main (rejoue le gate d'intégration, ouvre le PR final)

agent preflight    # tout vérifier sans rien lancer
agent decisions    # le registre des décisions
agent logs [id]    # regarder un agent travailler en direct
agent retry <id>   # relancer une tâche parquée, après correction
agent review <id>  # (secours) faire une tâche soi-même, sous supervision
agent done <id>    # (secours) déclarer faite une tâche faite à la main
```

`agent status` répond toujours à « et maintenant ? ». `agent done` n'est plus
un déblocage de routine : la boucle n'attend jamais personne en cours de run.

## Installation (une fois par poste)

```bash
git clone <remote>/agent-workflow ~/tools/agent-workflow
ln -s ~/tools/agent-workflow/skills/doc-triage ~/.claude/skills/doc-triage
ln -s ~/tools/agent-workflow/skills/verify ~/.claude/skills/verify     # optionnel, pour l'usage interactif
echo 'export PATH="$HOME/tools/agent-workflow/scripts:$PATH"' >> ~/.zshrc && source ~/.zshrc
# macOS : brew install coreutils jq
# PR automatiques : gh auth login   (ou glab auth login)
```

Le runner lit la charte des sceptiques et le skill `verify` directement dans
ce dépôt : rien d'autre à installer. `agent preflight` dit ce qui manque.

## Un seul dossier : `.agent/`

```
.agent/
├── queue/            # les tâches                      → committé
├── PLAN-SUMMARY.md   # le plan (approche, vagues…)    → committé — porte ①
├── DECISIONS.md      # le registre des décisions       → committé — porte ①
├── GATES.md          # la politique des portes         → committé
├── WAVES.md          # le découpage en vagues          → committé
├── PROGRESS.md       # journal des agents              → committé
├── HUMAN-INBOX.md    # parquées, owner, escalades      → committé
└── run/              # état, logs, coûts               → jamais committé
```

Le runner commite lui-même ce qu'il écrit dans `.agent/` (commits
`chore(agent): …`) et exclut `.agent/run/` via `.git/info/exclude` : rien à
ajouter à ton `.gitignore`. `CONTEXT.md` (glossaire du projet) reste à la
racine : il appartient au projet, pas à un run.

Les worktrees des tâches vivent **hors du dépôt**, dans
`../.agent-worktrees/<dépôt>/` (`WT_ROOT` pour changer) : un par tâche en
cours, plus `_integration` où se jouent les fusions.

## Utilisation

```bash
# 1. Une branche d'intégration dédiée, dans son worktree (jamais sur main)
cd ~/devlab/monprojet
git worktree add ../monprojet-agent -b agent/ma-tranche
cd ../monprojet-agent

# 2. Trier le document
claude
> Trie docs/ROADMAP.md avec doc-triage pour la boucle autonome.
#   → il résout seul tout ce que le dépôt et le document disent
#   → il te pose UNE fois le lot de vraies décisions (avec un défaut recommandé chacune)
#   → il produit .agent/ : queue (vague 1), GATES, DECISIONS, WAVES, PLAN-SUMMARY

# 3. Porte ① — ~10 min
agent decisions          # réponds dans .agent/DECISIONS.md (ou laisse : défaut indicatif)
#   relis .agent/PLAN-SUMMARY.md : Approche, Auto-résolu, Owner, Gate debt
agent approve

# 4. Lancer, et aller dormir
tmux new -d -s run 'agent run'

# 5. Porte ② — le matin
agent status             # te donne le lien du PR final
```

### Répondre aux décisions

Chaque ligne de `.agent/DECISIONS.md` a un défaut recommandé. Pour chacune :

- `status: answered` + `answer` (vide = défaut accepté) → la décision **lie**
  les tâches qui la citent ;
- ou rien : `agent approve` la passe en `deferred`. La boucle l'implémente
  alors **paramétriquement** avec le défaut (un seul paramètre nommé à
  changer), marque chaque endroit `INDICATIVE(<id>)` et la liste dans le PR
  final. Elle n'invente jamais une règle métier, et ne s'arrête jamais pour
  en attendre une.

Une règle découverte en cours de route est traitée pareil
(`INDICATIVE(NEW)`) et ajoutée au registre en `deferred` (`D-<tâche>-<n>`).

## Ce qui se passe entre les portes

Pour chaque tâche, dans son propre worktree, jusqu'à `PARALLEL` à la fois
(ordre topologique, chemin critique d'abord) :

1. **Implémentation** — `claude -p`, contexte vierge, la fiche + ses décisions.
2. **Gate shell** — la commande de la fiche, exit 0 ; sinon nouvel essai, puis parking.
3. **Sceptiques** — 1 à 5 `claude -p` indépendants, en lecture seule, chacun
   avec une lentille (intégrité, cas limites, argent, sécurité, données…). Ils
   doivent **tous** échouer à réfuter (`VERDICT: NOT_REFUTED`) ; sinon tour de
   correction sur leurs constats, `MAX_REVIEW_ROUNDS` fois, puis parking.
   Nombre : `skeptics:` de la fiche, sinon 3 si `sensitive:`, 2 si `review`, 1 sinon.
4. **Vérification e2e** — si la fiche a `verify:`, un agent démarre l'appli et
   joue le scénario (skill `verify`). FAIL → correction. BLOCKED (secret,
   service externe…) → dette listée au PR final.
5. **Intégration** — fusion `--no-ff` dans le worktree `_integration`, gate
   rejoué si d'autres tâches ont atterri entre-temps, puis avance rapide de la
   branche d'intégration. Conflit → la tâche est relancée sur la base à jour.
6. **Push contrôlé + PR empilé** — l'orchestrateur (jamais l'agent) pousse
   `task/<id>` et ouvre son PR sur la branche d'intégration ; il se marque
   fusionné tout seul.

En fin de vague : **gate d'intégration** (build + test + smoke de
`GATES.md`), puis triage non interactif de la vague suivante (`auto_chain`),
puis on continue. Quand il ne reste rien : **PR final** vers le tronc
(auto-merge optionnel, il attend quand même la revue requise).

## Quand ça se passe mal

| Situation | Quoi faire |
|---|---|
| Je ne sais pas où j'en suis | `agent status` |
| `agent run` refuse de démarrer | `agent preflight` : il dit quoi corriger (porte ① non franchie, cycle de dépendances, gate manquant…) |
| Une tâche est parquée | `agent status` donne la raison et les constats ; le travail est sur `parked/<id>`. Corrige la fiche, puis `agent retry <id>` — la tentative suivante est invitée à reprendre `parked/<id>` |
| `⛔ slice-review` | La vague ne peut pas être vérifiée (tâches parquées, gate d'intégration rouge, vague suivante intriable sans toi). Détail dans `.agent/HUMAN-INBOX.md`. Corrige, puis `agent run` : la relance vaut réponse |
| Je veux voir ce qu'il fait | `agent logs` (une seule tâche en cours) ou `agent logs <id>` |
| Rien ne s'affiche depuis 20 min | Normal : implémentation + sceptiques + vérification prennent 10-40 min par tâche |
| Il dort | Limite d'usage : il reprend seul au reset, tous les workers ensemble. La ligne `queue start` de `queue.log` dit quel compte est dépensé |
| `reset time unparseable` en boucle | Il ne connaît pas l'heure de reset : attente qui double à chaque échec, reprise dès que ça passe |
| Il s'est arrêté seul | 3 parkings de suite = panne systémique, ou budget atteint. `agent status`, corrige, `agent run` |
| Crash, Ctrl-C, Mac éteint | `agent run` : les workers encore vivants sont adoptés, les autres reprennent dans leur worktree |
| `checkout d'intégration modifié hors orchestrateur` | Quelqu'un (ou un agent évadé) a modifié un fichier suivi dans le checkout du run. Range-le, puis `agent run` |
| Une tâche ne doit PAS tourner | `risk: owner` dans **la fiche** — elle passe dans la checklist du PR final |
| Pas de PR, juste un message | `gh`/`glab` non authentifié ou `pr_mode: off` : le corps du PR est prêt dans `.agent/run/logs/final-pr.md`, `agent finish` réessaie |

## Les tâches `review` et `owner`

- **review** : exécutée par la boucle, sous sceptiques renforcés
  (`skeptics_review`, 3 si `sensitive:`), et **signalée** dans sa propre
  section du PR final. Tu la juges à la porte ②, avec le reste.
- **owner** : jamais exécutée par la boucle. Elle figure en **checklist dans
  le PR final** (les commandes exactes sont dans la fiche) ; tu la fais après
  le merge, puis `agent done <id>`. Aucune tâche exécutable ne peut en
  dépendre — le préflight le refuse.
- `agent review <id>` / `agent done <id>` restent des **secours** : reprendre à
  la main une tâche que la boucle n'a pas su faire.

## Ce que l'agent ne fera JAMAIS tout seul

Deploys, suppressions de fichiers, réécriture d'historique git, migrations en
prod, secrets, push. Bloqués mécaniquement (`--disallowedTools`) ou classés
`owner` au triage. Le push lui-même est fait par l'orchestrateur, jamais vers
une branche protégée (`PROTECTED_BRANCHES`), jamais en force.

## Réglages

`.agent/GATES.md` (committé, par projet) :

| Clé | Défaut | Rôle |
|---|---|---|
| `integration_build` / `_test` / `_smoke` | — | gate d'intégration de fin de vague et d'`agent finish` |
| `worktree_setup` | lockfile | installation des dépendances d'un worktree neuf (`none` = rien) |
| `pr_mode` | `stacked` | `off` / `final` / `stacked` |
| `auto_merge` | `off` | `gh pr merge --auto` sur le PR final |
| `auto_chain` | `on` | trier seul la vague suivante |
| `slice_review` | `on-failure` | `after-slice` = une pause, après la tranche verticale vérifiée |
| `skeptics_default` / `_review` / `_sensitive` | 1 / 2 / 3 | sceptiques par tâche |
| `trunk` | origin/HEAD | base du PR final |

Variables d'environnement (par run) :

| Variable | Défaut | Rôle |
|---|---|---|
| `PARALLEL` | 2 | tâches simultanées |
| `MODEL` / `SKEPTIC_MODEL` / `VERIFY_MODEL` / `CHAIN_MODEL` | sonnet | modèles par rôle |
| `BUDGET_TOTAL` / `BUDGET_PER_RUN` | 40.00 / 5.00 | plafonds en $ (run complet / par appel) |
| `MAX_TURNS` / `RUN_TIMEOUT` | 150 / 30m | par implémentation |
| `MAX_ATTEMPTS` / `MAX_REVIEW_ROUNDS` | 2 / 2 | avant parking |
| `CONSEC_FAIL_LIMIT` | 3 | parkings de suite avant arrêt |
| `VERIFY_STRICT` | 0 | 1 = BLOCKED compte comme un échec |
| `WT_ROOT` | `../.agent-worktrees/<dépôt>` | où vivent les worktrees |
| `PUSH_REMOTE` / `PROTECTED_BRANCHES` | origin / main master… | push contrôlé |
| `QUEUE_MODE` | local | `local` / `github` / `gitlab` |
| `PR_MODE`, `AUTO_MERGE`, `AUTO_CHAIN`, `SLICE_REVIEW`, `SKEPTICS_*` | GATES.md | surcharge ponctuelle |
| `AGENT_CLAUDE_CONFIG_DIR` | profil par défaut | compte Claude utilisé (voir annexe) |

---

# Annexe — pour comprendre le pourquoi

## La règle d'or

> **Aucune règle métier n'est devinée.** Ce que le dépôt sait, le triage le
> résout seul ; ce que toi seul sais, il te le demande — une fois, en lot ;
> ce que tu ne tranches pas tourne en indicatif, visible au PR final.

Le runner n'est pas la pièce importante — c'est une boucle bash volontairement
bête. La pièce importante est le triage : extraire les décisions qui sont dans
TA tête et pas dans le document. Exemple réel : la roadmap disait « 96 tables
artisanales à migrer » ; le triage a révélé que les `<table>` de
`views/landing/blocks/` sont du **contenu client de landing pages**, pas des
tables de l'app — exclues à vie. Une nuit de boucle sans cette décision aurait
cassé des pages clients.

Ce qui a changé : on ne t'interroge plus en direct, question après question.
Une session de 40 questions dont 30 trouvaient leur réponse dans le dépôt
épuisait ton attention avant d'arriver aux 10 qui comptaient. Le triage
résout maintenant seul tout ce qu'il peut prouver (et le liste, preuve à
l'appui, dans `PLAN-SUMMARY.md § Auto-resolved` — tu l'audites en une
minute), et te pose le reste d'un bloc.

## Classes de risque

| Classe | Qui exécute | Quand un humain regarde |
|---|---|---|
| `auto` | La boucle | Porte ② |
| `review` | La boucle, sous sceptiques renforcés | Porte ② — section dédiée du PR final |
| `owner` | Un humain, jamais la boucle | Porte ② — checklist du PR final, après le merge |

Le risque = réversibilité × rayon d'impact, **pas** la difficulté. Un
`rm -rf docs/old/` trivial est `owner` ; un triage de 400 erreurs de types
pénible est `auto`. La **sensibilité** (argent, sécurité, données…) est un axe
à part : le tag `sensitive:` ajoute des sceptiques avec la lentille
correspondante, quelle que soit la classe.

## Concepts à connaître

- **Gate** : une commande shell, exit 0 = travail prouvé. Test de mauvaise
  foi : « l'agent peut-il passer ce gate en bâclant ? »
- **Sceptique** : un agent neuf, en lecture seule, dont le seul travail est de
  réfuter « ce diff accomplit la tâche, honnêtement, dans son périmètre ». Il
  cherche ce que le gate ne voit pas : tests supprimés, `@ts-ignore`, config
  relâchée, règle métier inventée. Sans verdict lisible = réfuté (fail closed).
  Charte : `skills/doc-triage/references/skeptic-charter.md`.
- **Vérification e2e** : `verify:` dans la fiche = un scénario joué sur
  l'appli qui tourne, pas sur les tests. Skill : `skills/verify/SKILL.md`.
- **Ratchet** : gate sur un métrique qui part sale — le compte ne doit jamais
  remonter. `scripts/check-ratchet.sh`.
- **Indicatif** : sortie implémentée avec le défaut recommandé d'une décision
  non tranchée, marquée `INDICATIVE(<id>)`. `git grep -n 'INDICATIVE('` les
  liste toutes.
- **Vague / tranche verticale** : la vague 1 traverse toutes les couches sur
  un seul chemin, prouvé par le smoke. Les suivantes l'élargissent.
- **Agent amnésique** : chaque appel démarre avec un contexte vierge. L'état
  vit dans les fichiers (`PROGRESS.md`, la queue, git), jamais dans la
  conversation (Ralph loop, Huntley/Pocock).
- **CONTEXT.md** : glossaire liant à la racine du repo. On ajoute, on ne
  supprime jamais. Lu par les agents ET les triages futurs.
- **Tâche recon** : quand la taille d'un chantier est inconnaissable, UNE
  tâche dont le livrable est le plan de découpage ; la vague suivante le
  consomme.

## Tout le document d'un coup, ou vague par vague ?

Vague par vague — mais sans re-trier à la main. La règle reste : **chaque
tâche s'ancre dans le dépôt tel qu'il est au moment où elle est émise.**
Compiler tout le document d'un coup casse quatre choses :

1. **Les phases tardives référencent un état qui n'existe pas encore.** Cas
   réel : les tests RPC de la Phase 4 avaient un gate malhonnête *tant que le
   squash de la Phase 2 n'avait pas atterri*.
2. **La queue périme pendant qu'elle s'exécute.** À la tâche 60, quarante
   commits ont tout déplacé.
3. **Fatigue de décision.** 50 décisions d'un coup → « fais comme tu veux ».
4. **La revue cesse d'être réelle.** 26 tâches se relisent ; 120 se tamponnent.

D'où : le triage émet la **vague 1** (une tranche verticale) et planifie les
autres dans `WAVES.md`. Quand une vague passe son gate d'intégration, le
runner relance le triage en **mode chaîne** — non interactif, sur le dépôt tel
qu'il est devenu, les nouvelles décisions en `deferred` — et continue. Si la
vague suivante ne peut pas être triée sans toi (prémisse contredite par le
dépôt, décision structurelle sans défaut défendable), c'est un slice-review.

## Garde-fous intégrés (ne pas désactiver)

- **Isolation** : chaque tâche dans son worktree, sur `task/<id>` ; un agent
  qui change de branche est arrêté ; une écriture dans le checkout du run
  arrête l'intégration (escalade).
- **Rate limits** : détection de la limite, attente jusqu'au reset annoncé,
  partagée entre tous les workers. C'est une attente, pas un contournement.
- **`--disallowedTools`** : `git push`, `filter-repo`, `reset`, `rebase`,
  `rm`, `supabase *` bloqués mécaniquement. Les sceptiques et la vérification
  n'ont pas Write/Edit, et tout ce qu'ils modifieraient est annulé.
- **Parking** : une tâche qui échoue (gate, sceptiques, vérification) est
  parquée sur `parked/<id>` avec ses constats ; la boucle continue avec le
  reste. 3 parkings consécutifs = arrêt complet.
- **Budget** : plafond total et par appel ; atteint = arrêt propre, reprise au
  prochain `agent run`.
- **Reprise après crash** : runner unique par dépôt (`run/runner.pid`),
  workers adoptés ou repris dans leur worktree, rien ne se perd.
- **NEVER lists** : si une étape semble exiger un item NEVER, l'agent écrit le
  blocage dans PROGRESS.md et s'arrête — il n'improvise pas autour.

## Par système d'exploitation

Un seul runner bash (compatible bash 3.2) pour tous les OS.

**Linux / serveur (recommandé pour les runs longs)** :

```bash
tmux new-session -d -s run "agent run 2>&1 | tee run.log"
tmux ls                     # la session tourne ?
agent status                # où ça en est
tmux attach -t run          # entrer voir (Ctrl-b d pour ressortir)

# sans tmux (équivalent) :
nohup agent run > run.log 2>&1 &
tail -f run.log
```

**macOS** — le runner se relance tout seul sous `caffeinate` (le Mac ne dort
pas pendant le run ; garder le capot OUVERT et le secteur branché) :

```bash
brew install coreutils jq   # parsing exact des resets + timeout des agents bloqués
tmux new -d -s run 'agent run'
tail -f .agent/run/queue.log
```

Sans coreutils, le runner fonctionne en mode dégradé (annoncé au démarrage) :
attente forfaitaire au lieu de l'heure exacte de reset, pas de kill des agents
bloqués. Sans jq : suivi des coûts désactivé (mode local seulement).

**Choisir le compte Claude** — par défaut la boucle utilise le **profil par
défaut de Claude Code**, quel que soit le `CLAUDE_CONFIG_DIR` du shell qui la
lance : un run non surveillé doit dépendre de sa config, pas du terminal d'où on
l'a démarré (et ce terminal est souvent lui-même une session Claude Code, qui
exporte son propre profil). Un `CLAUDE_CONFIG_DIR` hérité est donc ignoré, avec
un avertissement dans le log.

Pour épingler un autre profil, une seule variable :

```bash
AGENT_CLAUDE_CONFIG_DIR=$HOME/.claude-work agent run
```

Le compte réellement utilisé est écrit dans la ligne `queue start` de
`.agent/run/queue.log` :

```
=== queue start | mode=local | model=sonnet | parallel=2 | profile=/Users/moi/.claude-work | account=moi@boite.com (Boite) ===
```

À vérifier en premier quand un `usage limit hit` ne correspond pas à la
dashboard que vous regardez : les quotas sont par compte, et un runner sur le
mauvais profil dort sur une limite qui n'est pas celle que vous surveillez.

**Windows** — via Git Bash (déjà requis par Claude Code sur Windows) :

```bat
cd \chemin\du\worktree
set QUEUE_MODE=local
set BUDGET_TOTAL=15.00
\chemin\agent-workflow\scripts\autorun-queue.cmd
```

Le `.cmd` est un simple wrapper qui lance le script bash dans Git Bash.
Alternative pour les runs de plusieurs jours : WSL, qui se comporte comme le
cas Linux. Dans tous les cas Windows : désactiver la mise en veille pendant
le run (Paramètres → Alimentation).

## Conventions équipe

- Boucle sur **worktree + branche d'intégration dédiée**, jamais sur `main` (le
  préflight refuse les branches protégées).
- Ne travaille pas dans le checkout du run pendant qu'il tourne : c'est là que
  l'orchestrateur avance la branche d'intégration. Le reste du dépôt est à toi.
- Journal de la boucle = `.agent/PROGRESS.md` (par branche, fusion en union
  entre agents parallèles). Au merge, reverser dans le journal du projet selon
  sa convention.
- Les fichiers de gouvernance du projet (journal, kanban, `CLAUDE.md`, version
  du `package.json`…) sont dans le NEVER de chaque tâche — à adapter par
  projet lors du triage.
- Les corrections de drift constatées au triage (doc source vs repo)
  s'appliquent au doc **au merge**, sinon le triage suivant les redécouvre.
- Le choix du mode fait partie du lot de la porte ① : mode local tant que
  l'équipe n'est pas onboardée (pas de pollution du tracker), mode issues
  (github/gitlab selon le remote) dès qu'elle l'est.

## tmux : `[exited]` immédiat au lancement

`[exited]` = le process du panneau est mort instantanément, tmux détruit la
session et rend la main. La session a existé, rien n'a tourné dedans.

Cause n°1 en contexte d'automatisation : **pas de vrai TTY**. Si la commande
tourne sans pseudo-terminal, le shell lit un EOF immédiat sur stdin et sort.
Diagnostic en une commande : `tty` → si `not a tty`, c'est ça.
(`agent run` gère ce cas : sans TTY il suppose un lancement détaché et ne pose
aucune question interactive.)

Autres suspects, dans l'ordre :

- `echo $TMUX` non vide → tu es déjà DANS tmux (nesting).
- `~/.tmux.conf` → un `default-command` cassé (ou `remain-on-exit on` qui
  masque la vraie erreur).
- rc shell cassé : `tmux new -s test '/bin/bash --noprofile --norc'` — si ça
  tient, le coupable est ton `.bashrc`/`.profile` (un `exit` ou une commande
  qui échoue au démarrage).

La parade qui évite tout ça : **ne pas dépendre de l'attache interactive**.

```bash
tmux new-session -d -s run "agent run 2>&1 | tee run.log"
tmux capture-pane -pt run    # jeter un œil sans s'attacher
tmux attach -t run           # uniquement depuis un vrai terminal
```

Et si tu pilotes depuis un agent (aucun terminal humain), tmux n'est pas le
bon outil — lance directement détaché :

```bash
setsid bash -c 'agent run' > run.log 2>&1 < /dev/null &
# ou
nohup agent run > run.log 2>&1 &
```

puis `tail -f run.log` ou `agent status` pour suivre.

## Crédits & lectures

Architecture : « Ralph loop » (Geoffrey Huntley — contexte frais par
itération, l'état dans les fichiers, boucle bash bête) ; grilling adversarial
et TDD-in-the-loop (Matt Pocock, aihero.dev) ; classes de risque, gates
honnêtes, ratchet, tâches recon, sceptiques et portes : maison.
