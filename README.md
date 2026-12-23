# agent-workflow

Une petite équipe d'agents Claude qui mène un projet de l'idée aux PR fusionnés
— analyse, recherche, PRD, UX, architecture, tickets, code, revue, QA — pendant
que tu fais autre chose. L'esprit de BMAD et de Spec Kit (des rôles
spécialisés ; spec → plan → tickets → code), tenu dans une boucle bash sans
dépendance : un agent neuf par étape, l'état dans git et dans `.agent/`,
GitHub comme tableau de bord.

**Tu interviens deux fois, pas plus** : au début pour trancher un lot de
décisions et approuver le plan, puis à chaque jalon pour fusionner un PR de
release — quand tu veux : la boucle ne t'attend pas.

## L'équipe

| Rôle | Fiche | Ce qu'il produit |
|---|---|---|
| Analyste | `agents/analyst.md` | `brief.md` : problème, utilisateurs, périmètre, existant (avec chemins) |
| Chercheur | `agents/researcher.md` | `research.md` : options, versions, pièges — sourcés et datés |
| PM | `agents/pm.md` | `prd.md` : exigences FR-n testables, épopées, jalons (M1 = tranche verticale) |
| Designer UX | `agents/ux.md` | `ux.md` : parcours, écrans, états, textes (seulement s'il y a une interface) |
| Architecte | `agents/architect.md` | `architecture.md` + un ADR par choix coûteux à défaire, et les commandes build/test/smoke |
| Planificateur (PO / SM) | `agents/planner.md` + skill `doc-triage` | jalons, épopées, tickets atomiques avec gate, classe de risque, traçabilité FR → ticket |
| Développeur | `agents/developer.md` | le code d'**un** ticket, dans son worktree, test d'abord |
| Relecteur | `agents/reviewer.md` + charte | une revue postée sur le PR ; il doit échouer à réfuter, sinon retour au dev |
| QA | `agents/qa.md` + skill `verify` | le scénario du ticket joué pour de vrai, PASS / FAIL / BLOCKED avec preuves |

Chaque fiche est un sous-agent Claude Code (front-matter `name`, `tools`…) :
le runner la passe en prompt système de l'agent concerné, et tu peux aussi
l'utiliser en interactif.

## Le déroulé

```
agent plan "idée" ─▶ analyste → chercheur → PM → UX → architecte → planificateur
                     docs/specs/<plan>/ · docs/adr/ · .agent/ (jalons, épopées, tickets M1)
                     leurs questions → .agent/DECISIONS.md, en UN lot, chacune avec un défaut
                                        │
 ① agent approve ◀──────────────────────┘ tu réponds au lot, tu approuves le plan
     │ publie sur GitHub : jalon M1 → épopées → tickets (sous-issues)
     ▼
 agent run ─▶ pour chaque ticket, en parallèle, chacun dans son worktree :
                développeur → gate → PR brouillon (« Closes #n ») → relecteur(s), revue sur le PR
                → QA de bout en bout → PR prêt → merge train → fusionné, issue fermée
              fin de jalon : gate d'intégration (build + test + smoke)
                → ② PR de release M1 → main (tu fusionnes quand tu veux), jalon fermé
                → le planificateur trie M2 tout seul → … jusqu'au dernier jalon
```

Ce qu'on voit sur GitHub (miroir de `.agent/`, qui reste la source de vérité) :

| Dans `.agent/` | Sur GitHub |
|---|---|
| une vague de `WAVES.md` | un jalon `<plan> · M<n> — <tranche>`, fermé quand il est vérifié |
| une épopée de `EPICS.md` | une issue `epic`, parente de ses tickets, fermée avec le dernier |
| un ticket `queue/*.md` | une issue `agent:task` + `risk:*`, sous-issue de son épopée, dans son jalon ; `status:running` / `status:parked` |
| un ticket en cours | la branche `task/<id>` et son PR (brouillon → prêt → fusionné) vers la branche d'intégration |
| la revue, la QA | des revues et commentaires sur ce PR, et le statut de commit `agent-workflow/review` |
| un jalon vérifié | un instantané `<intégration>-m<n>` et son **PR de release** vers `main` |
| une tâche `owner` | une issue qui t'est assignée, et une case à cocher du PR de release |

## Ce que tu lui donnes

Ce qui arrive en vrai, rarement un PRD propre. `agent plan` prend n'importe
quel mélange :

| Tu as reçu | Commande | Ce que l'équipe en fait |
|---|---|---|
| une maquette HTML interactive (données factices) | `agent plan ~/Downloads/maquette/ "notes éventuelles"` | les écrans, champs, libellés et interactions **sont** le besoin : extraits, pas redessinés. Chaque ticket d'écran porte `ref:` vers sa page — le développeur la reproduit, le relecteur et la QA comparent avec elle. Les données factices ne sont jamais reprises ; la logique que ses scripts simulent (totaux, filtres, statuts) devient une décision, avec le comportement de la maquette comme défaut |
| une roadmap, une spec, un PRD | `agent plan docs/ROADMAP.md` | adopté, pas réécrit : numéroté, rendu testable, découpé en jalons et tickets. `--quick` pour aller droit aux tickets |
| une idée | `agent plan "un back-office pour les remboursements"` | toute l'équipe |
| un peu de tout | `agent plan maquette/ docs/brief.pdf "priorité : la facturation"` | tes mots priment sur les documents, le dépôt prime sur tout ce qui décrit l'existant |

Une source hors git est copiée dans `docs/specs/<plan>/` (commitée, pour que
chaque worktree l'ait) ; une source déjà dans le dépôt reste où elle est.

**Projet vierge ou existant** — détecté (clé `project:` de `.agent/GATES.md`
pour forcer) :

- **greenfield** : l'architecte choisit la pile (un ADR par choix, celle de la
  maquette de préférence) et M1 commence par un squelette qui marche :
  scaffold, commandes build/test/smoke, un chemin réel à travers toutes les
  couches ;
- **brownfield** : la pile et les conventions sont des faits, pas des choix ;
  on planifie des changements, jamais une réécriture de ce qui existe.

Les rôles se sautent seuls quand ils n'ont rien à apporter (pas de recherche
utile, pas d'interface) : pas de cérémonie pour un petit changement.

## Les commandes

```bash
agent plan <sources…>    # l'équipe planifie, sans te poser de question
agent decisions          # le lot de décisions à trancher (--ask : y répondre une par une)
agent approve [--yes]    # porte ① : approuver, publier jalons/épopées/tickets sur GitHub
                         #   (--yes : sans confirmation, requis hors terminal interactif)
agent run                # la boucle de livraison (préflight d'abord)
agent status             # où j'en suis + quoi faire maintenant   ← EN CAS DE DOUTE : ÇA

agent sync               # republier sur GitHub ce qui manque
agent finish             # (secours) gate d'intégration + PR de release à la main
agent preflight          # tout vérifier sans rien lancer
agent logs [id]          # regarder un agent travailler en direct
agent findings [id]      # lire ce que les relecteurs et la QA ont écrit (--all : tous les tours)
agent retry <id>         # relancer un ticket parqué, après correction
agent review <id>        # (secours) faire un ticket soi-même, sous supervision
agent done <id>          # (secours) déclarer fait un ticket fait à la main
```

`agent plan` : `--quick` (planificateur seul : petit changement, ou PRD déjà
écrit), `--from <étape>` (refaire à partir de là), `--only <étape>`,
`--name <slug>`, `--no-research`, `--no-ux`. Étapes : `analyst researcher pm
ux architect planner`. Relancé sans option, il reprend après la dernière
étape faite ; avec une autre demande, il refait tout.

## Installation (une fois par poste)

```bash
git clone <remote>/agent-workflow ~/tools/agent-workflow
echo 'export PATH="$HOME/tools/agent-workflow/scripts:$PATH"' >> ~/.zshrc && source ~/.zshrc
brew install coreutils jq        # macOS
gh auth login                    # PR, issues, jalons (ou glab auth login : PR/MR seulement)

# Le compte Claude de la boucle : par défaut le profil ~/.claude. Si ton compte
# connecté est ailleurs (ex. ~/.claude-work), épingle-le — sinon chaque agent
# échoue (« Not logged in ») ; agent preflight le vérifie :
echo 'export AGENT_CLAUDE_CONFIG_DIR=$HOME/.claude-work' >> ~/.zshrc

# Optionnel, pour l'usage interactif dans Claude Code :
ln -s ~/tools/agent-workflow/skills/doc-triage ~/.claude/skills/doc-triage
ln -s ~/tools/agent-workflow/skills/verify ~/.claude/skills/verify
mkdir -p ~/.claude/agents && ln -s ~/tools/agent-workflow/agents/*.md ~/.claude/agents/
```

Le runner lit les rôles, la charte du relecteur et les skills directement dans
ce dépôt : rien d'autre à installer. `agent preflight` dit ce qui manque.

## Un projet de A à Z

```bash
# 0. Une branche d'intégration pour les agents, dans son worktree (jamais sur main)
cd ~/devlab/monprojet
git worktree add ../monprojet-agent -b agent/develop
cd ../monprojet-agent

# 1. L'équipe planifie — sans toi, ~15-30 min
agent plan docs/besoin.md        # ou : agent plan "Un back-office pour gérer les remboursements"

# 2. Porte ① — ~10 min
agent decisions --ask            # réponds une par une (ou après « Answer: » dans .agent/DECISIONS.md)
#   relis .agent/PLAN-SUMMARY.md (approche, couverture FR → tickets, décisions),
#   au besoin docs/specs/<plan>/prd.md et docs/adr/
agent approve                    # publie jalon M1, épopées et tickets sur GitHub

# 3. Lancer, et faire autre chose
tmux new -d -s run 'agent run'

# 4. Suivre sur GitHub (jalons, issues, PR) ou avec agent status.
#    Quand un PR de release arrive : relis, fusionne. La boucle a déjà enchaîné.
```

Autres entrées :

- **Une maquette HTML** : `agent plan ~/Downloads/maquette/` (voir « Ce que tu
  lui donnes »).
- **Un PRD ou une spec existe déjà** : `agent plan docs/PRD.md` (adopté tel
  quel), ou `--quick` pour aller droit aux tickets.
- **Un petit changement** : `agent plan --quick "corriger l'export CSV des factures"`.
- **Trier un document à la main, en dialoguant** : dans `claude`, « trie
  docs/ROADMAP.md avec doc-triage » — il pose son lot de questions en direct,
  puis `agent approve` et `agent run` comme ci-dessus.

Un plan par branche d'intégration : un autre projet ou une autre grosse
fonctionnalité vit dans son propre worktree, avec son propre `agent plan`.

**Protection de branches conseillée** : protège `main` (revue requise) — les
PR de release sont ta porte. La branche d'intégration (`agent/develop`)
appartient aux agents : ne la protège pas, ou seulement en exigeant le statut
`agent-workflow/review`. Un `develop` tout court est dans
`PROTECTED_BRANCHES` par défaut (souvent partagé) : préfère `agent/develop`,
ou retire `develop` de la liste si tu la dédies aux agents.

### Répondre aux décisions

Le plus simple : `agent decisions --ask` pose les questions une par une dans le
terminal (Entrée = l'option recommandée, une lettre ou du texte = ta réponse,
`l` = plus tard, `p` = passer, `q` = quitter ; chaque réponse est enregistrée
aussitôt).

Ou dans le fichier : `.agent/DECISIONS.md` a une section par décision, avec ses
options `a)`, `b)`… et l'option recommandée. Tu n'écris qu'après `Answer:` :

```
## D-05 — Which paid services may the course use?

- a) Groq paid tier, R2, one voice service, capped at 10 USD a month
- b) free tiers only

Recommended: a — the report estimates cents per learner a month
Impact: accounts to create, cost guard

Answer: b, but allow R2
Status: open          ← tenu à jour par les outils, inutile d'y toucher
```

- une lettre (`b`), une lettre et des précisions, ou tes propres mots → la
  décision **lie** les tickets qui la citent ; `ok` = l'option recommandée ;
- `later`, ou rien : `agent approve` la passe en `deferred`. La boucle l'implémente
  alors **paramétriquement** avec le défaut (un seul paramètre nommé à
  changer), marque chaque endroit `INDICATIVE(<id>)` et la liste dans les PR
  de release. Elle n'invente jamais une règle métier, et ne s'arrête jamais
  pour en attendre une.

Une règle découverte en cours de route est traitée pareil
(`INDICATIVE(NEW)`) et ajoutée au registre en `deferred` (`D-<ticket>-<n>`).

## Un seul dossier : `.agent/`

```
.agent/
├── queue/            # les tickets                      → committé
├── PLAN-SUMMARY.md   # le plan, la couverture FR        → committé — porte ①
├── DECISIONS.md      # le registre des décisions        → committé — porte ①
├── GATES.md          # la politique des portes          → committé
├── WAVES.md          # les jalons                       → committé
├── EPICS.md          # les épopées                      → committé
├── PROGRESS.md       # journal des agents               → committé
├── HUMAN-INBOX.md    # parqués, owner, escalades        → committé
└── run/              # état, logs, durées, PR, tracker  → jamais committé
docs/specs/<plan>/    # input, brief, research, prd, ux, architecture → committé
docs/adr/             # les ADR (ou le dossier d'ADR existant du dépôt)
```

Le runner commite lui-même ce qu'il écrit dans `.agent/` (commits
`chore(agent): …`), `agent plan` commite chaque étape (`docs(plan): …`), et
`.agent/run/` est exclu via `.git/info/exclude` : rien à ajouter à ton
`.gitignore`. Les worktrees des tickets vivent **hors du dépôt**, dans
`../.agent-worktrees/<dépôt>/` (`WT_ROOT` pour changer).

## Ce qui se passe pour chaque ticket

Jusqu'à `PARALLEL` à la fois (ordre topologique, chemin critique d'abord),
chacun dans son worktree, sur `task/<id>`. Deux tickets dont les `touches:`
(fichiers annoncés par le planificateur) se recoupent ne tournent jamais
ensemble ; `agent status` dit qui attend qui. Sans `touches:`, rien ne change.

1. **Développeur** — `claude -p`, contexte vierge, rôle `developer`, le ticket
   + ses décisions.
2. **Gate shell** — la commande du ticket, exit 0 ; sinon nouvel essai, puis parking.
3. **PR du ticket** — l'orchestrateur (jamais l'agent) pousse `task/<id>` et
   ouvre un PR **brouillon** vers la branche d'intégration : « Closes #n »,
   jalon, épopée, gate, décisions.
4. **Relecteur(s)** — 1 à 5 agents indépendants, **en parallèle**, en lecture
   seule, chacun avec une lentille (intégrité, cas limites, argent, sécurité, données…). Chaque
   revue est **postée sur le PR**. Ils doivent tous échouer à réfuter
   (`VERDICT: NOT_REFUTED`) ; sinon le développeur corrige leurs constats,
   `MAX_REVIEW_ROUNDS` fois, puis parking. Nombre : `skeptics:` du ticket,
   sinon 3 si `sensitive:`, 2 si `review`, 1 sinon.
5. **QA** — si le ticket a `verify:`, un agent démarre l'appli et joue le
   scénario ; son rapport est posté sur le PR. FAIL → correction. BLOCKED
   (secret, service externe…) → dette listée au PR de release.
6. **PR prêt** — sorti de brouillon, statut `agent-workflow/review` vert.
7. **Merge train** — fusion `--no-ff` dans le worktree `_integration`, gate
   rejoué si d'autres tickets ont atterri entre-temps, avance de la branche
   d'intégration, push : GitHub marque le PR fusionné, l'issue se ferme (et
   l'épopée avec son dernier ticket). Conflit → le ticket est relancé sur la
   base à jour, sur le même PR. Gate rouge une fois intégrée → rejoué une
   fois (test instable, base ou ports partagés), puis le ticket retourne au
   développeur avec le travail des voisins fusionné ; parqué seulement après
   `MAX_MERGE_FIXES` renvois.

En fin de jalon : **gate d'intégration** (build + test + smoke de
`GATES.md`), **PR de release** vers le tronc (auto-merge optionnel), jalon
fermé, puis triage non interactif du jalon suivant (`auto_chain`), et on
continue. Le PR de release porte un instantané `<intégration>-m<n>` : ce que
tu relis est exactement ce qui a été vérifié, même si la boucle a avancé
depuis. Un PR de release englobe les précédents non fusionnés.

**Fusionne une release avec « Create a merge commit », jamais en squash ni en
rebase** : le jalon suivant contient ces mêmes commits, et git ne les
reconnaîtrait plus dans le tronc (conflits). Déjà squashé M1 ? Si
`git diff <intégration>-m1 origin/main` est vide (le tronc ne contient rien
d'autre), run arrêté : `git fetch && git merge -s ours origin/main` sur la
branche d'intégration. Sinon, un `git merge origin/main` normal, conflits
résolus à la main.

## Quand ça se passe mal

| Situation | Quoi faire |
|---|---|
| Je ne sais pas où j'en suis | `agent status` |
| `agent plan` s'arrête sur une étape | Le rapport est dans `.agent/run/logs/plan/<étape>.md`. Corrige (ou complète le doc d'entrée), puis `agent plan` : il reprend à cette étape |
| `agent run` refuse de démarrer | `agent preflight` : il dit quoi corriger (porte ① non franchie, cycle de dépendances, gate manquant…) |
| Un ticket est parqué | Son PR reste ouvert en brouillon avec la raison, l'issue passe `status:parked`, le travail est aussi sur `parked/<id>`. `agent findings <id>` montre les constats. Corrige la fiche, puis `agent retry <id>` |
| `⛔ slice-review` | Le jalon ne peut pas être vérifié (tickets parqués, gate d'intégration rouge, jalon suivant intriable sans toi). Détail dans `.agent/HUMAN-INBOX.md`. Corrige, puis `agent run` : la relance vaut réponse |
| Je veux voir ce qu'il fait | Les PR sur GitHub, `agent logs` (un seul ticket en cours) ou `agent logs <id>` |
| C'est long | Chaque ticket fini écrit `⏱ dev … · gate … · relecture … · QA … · total …` dans `agent logs` (et une ligne « Durées » dans son PR) : on voit où part le temps. Relecteurs en parallèle ; `PARALLEL` pour plus de tickets à la fois |
| Il dort | Limite d'usage : il reprend seul au reset, tous les workers ensemble. La ligne `queue start` de `queue.log` dit quel compte est dépensé |
| `reset time unparseable` en boucle | Il ne connaît pas l'heure de reset : attente qui double à chaque échec, reprise dès que ça passe |
| Il s'est arrêté seul | 3 parkings de suite = panne systémique. `agent status`, corrige, `agent run` |
| Crash, Ctrl-C, Mac éteint | `agent run` : les workers encore vivants sont adoptés, les autres reprennent dans leur worktree |
| `checkout d'intégration modifié hors orchestrateur` | Quelqu'un (ou un agent évadé) a modifié un fichier suivi dans le checkout du run. Range-le, puis `agent run` |
| Un ticket ne doit PAS tourner | `risk: owner` dans **la fiche** — il passe dans la checklist du PR de release |
| Pas de PR ni d'issue | `gh` non authentifié, remote non GitHub, `pr_mode: off` ou `tracker: off`. `agent preflight` le dit ; `agent sync` republie les issues, `agent finish` ouvre une release à la main |

## Les tickets `review` et `owner`

- **review** : exécuté par la boucle, sous relecteurs renforcés
  (`skeptics_review`, 3 si `sensitive:`), et **signalé** dans sa propre
  section du PR de release. Tu le juges là, avec le reste.
- **owner** : jamais exécuté par la boucle. Une issue t'est assignée, et il
  figure en **checklist dans le PR de release** (les commandes exactes sont
  dans la fiche) ; tu le fais après le merge, puis `agent done <id>`. Aucun
  ticket exécutable ne peut en dépendre — le préflight le refuse.
- `agent review <id>` / `agent done <id>` restent des **secours** : reprendre à
  la main un ticket que la boucle n'a pas su faire.

## Ce que l'agent ne fera JAMAIS tout seul

Deploys, suppressions que git ne sait pas rendre (`rm` est bloqué ; supprimer un
fichier suivi avec `git rm`, sur la branche du ticket, reste permis et relu),
réécriture d'historique git, migrations en prod, secrets, push : refusés par
`--disallowedTools` ou classés `owner` au triage. **Attention à ce que ça vaut**
(voir « Garde-fous ») : ces refus arrêtent un agent de bonne foi, ce n'est pas
un bac à sable. L'équipe de planification n'a ni commit ni push. Le push
est fait par l'orchestrateur, jamais vers une branche protégée
(`PROTECTED_BRANCHES`, le tronc compris) ; il ne force (`--force-with-lease`)
que les branches dont il est le seul auteur : `task/<id>` et les instantanés
`<intégration>-m<n>`.

## Réglages

`.agent/GATES.md` (committé, par projet) :

| Clé | Défaut | Rôle |
|---|---|---|
| `integration_build` / `_test` / `_smoke` | — | gate d'intégration de fin de jalon et d'`agent finish` |
| `worktree_setup` | lockfile | installation des dépendances d'un worktree neuf (`none` = rien) |
| `pr_mode` | `ticket` | `ticket` (un PR par ticket + une release par jalon) / `release` (releases seules) / `off` |
| `tracker` | `auto` | miroir GitHub : jalons, épopées, tickets (`off` pour s'en passer) |
| `auto_merge` | `off` | `gh pr merge --auto` sur chaque PR de release |
| `auto_chain` | `on` | trier seul le jalon suivant |
| `slice_review` | `on-failure` | `after-slice` = une pause, après la tranche verticale vérifiée |
| `skeptics_default` / `_review` / `_sensitive` | 1 / 2 / 3 | relecteurs par ticket |
| `secret_allow` | — | chemins (globs) exemptés du contrôle des secrets, ex. `tests/fixtures/*` |
| `trunk` | origin/HEAD | base des PR de release |
| `plan` / `spec_dir` / `adr_dir` | écrits par `agent plan` | nom du plan, dossier des specs, dossier des ADR |
| `project` / `prototype` | détectés par `agent plan` | `greenfield` / `brownfield` ; chemin de la maquette |

Variables d'environnement (par run) :

| Variable | Défaut | Rôle |
|---|---|---|
| `PARALLEL` | 4 | tickets simultanés |
| `MAX_MERGE_FIXES` | 2 | gate rouge une fois intégrée : combien de fois le ticket retourne au développeur avant parking |
| `BEST_MODEL` | opus | le meilleur modèle, utilisé quand ça compte : toute la planification, le tri des jalons, les tickets `review` ou `sensitive:` (dev, relecteurs, QA), toute 2e tentative ou 2e correction, et `model: best` sur un ticket |
| `MODEL` / `SKEPTIC_MODEL` / `VERIFY_MODEL` | sonnet | le modèle rapide des tickets courants : dev / relecteur / QA |
| `CHAIN_MODEL` | `$BEST_MODEL` | planificateur de chaque jalon suivant |
| `PLAN_MODEL` / `PLAN_TURNS` / `PLAN_TIMEOUT` | `$BEST_MODEL` / 120 / 45m | l'équipe de planification |
| `MAX_TURNS` / `RUN_TIMEOUT` | 150 / 30m | par implémentation |
| `MAX_ATTEMPTS` / `MAX_REVIEW_ROUNDS` | 2 / 2 | avant parking |
| `CONSEC_FAIL_LIMIT` | 3 | parkings de suite avant arrêt |
| `VERIFY_STRICT` | 0 | 1 = BLOCKED compte comme un échec |
| `WT_ROOT` | `../.agent-worktrees/<dépôt>` | où vivent les worktrees |
| `PUSH_REMOTE` / `PROTECTED_BRANCHES` | origin / main master develop… | push contrôlé |
| `QUEUE_MODE` | local | `local` (+ miroir GitHub) / `github` / `gitlab` (issues comme source) |
| `PR_MODE`, `TRACKER`, `AUTO_MERGE`, `AUTO_CHAIN`, `SLICE_REVIEW`, `SKEPTICS_*` | GATES.md | surcharge ponctuelle |
| `AGENTS_DIR` | `agents/` de ce dépôt | les fiches de rôle |
| `AGENT_CLAUDE_CONFIG_DIR` | profil par défaut | compte Claude utilisé (voir annexe) |

---

# Annexe — pour comprendre le pourquoi

## La règle d'or

> **Aucune règle métier n'est devinée.** Ce que le dépôt sait, le triage le
> résout seul ; ce que toi seul sais, il te le demande — une fois, en lot ;
> ce que tu ne tranches pas tourne en indicatif, visible dans les PR de release.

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
| `auto` | La boucle | Porte ② — le PR de release du jalon |
| `review` | La boucle, sous relecteurs renforcés | Porte ② — section dédiée du PR de release |
| `owner` | Un humain, jamais la boucle | Porte ② — issue assignée + checklist du PR de release, après le merge |

Le risque = réversibilité × rayon d'impact, **pas** la difficulté. Un
`rm -rf docs/old/` trivial est `owner` ; un triage de 400 erreurs de types
pénible est `auto`. La **sensibilité** (argent, sécurité, données…) est un axe
à part : le tag `sensitive:` ajoute des relecteurs avec la lentille
correspondante, quelle que soit la classe.

## Concepts à connaître

- **Gate** : une commande shell, exit 0 = travail prouvé. Test de mauvaise
  foi : « l'agent peut-il passer ce gate en bâclant ? »
- **Relecteur (sceptique)** : un agent neuf, en lecture seule, dont le seul
  travail est de réfuter « ce diff accomplit la tâche, honnêtement, dans son périmètre ». Il
  cherche ce que le gate ne voit pas : tests supprimés, `@ts-ignore`, config
  relâchée, règle métier inventée. Sans verdict lisible = réfuté (fail closed).
  Charte : `skills/doc-triage/references/skeptic-charter.md` ; sa revue est postée
  sur le PR du ticket.
- **Vérification e2e** : `verify:` dans la fiche = un scénario joué sur
  l'appli qui tourne, pas sur les tests. Skill : `skills/verify/SKILL.md`.
- **Ratchet** : gate sur un métrique qui part sale — le compte ne doit jamais
  remonter. `scripts/check-ratchet.sh` : `--init` une fois dans le checkout
  principal, sans option dans le gate des tickets, `--tighten` dans
  `integration_test` (seul le travail intégré resserre le compte).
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

D'où : le planificateur émet le **jalon M1** (une tranche verticale) et planifie les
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
  `rm`, `supabase *` refusés (`git rm` reste permis aux développeurs). C'est une
  comparaison de préfixes, pas un bac à sable : `find -delete` ou un script
  python passent. Pour du code ou des documents non fiables, lance la boucle
  dans un conteneur ou une VM, avec des accès limités.
- **Push coupé dans git** : l'environnement de chaque agent rend toute URL de
  push inutilisable, quelle que soit la façon d'appeler git (`git -C . push`,
  python…). Un agent qui chercherait à défaire cette config le pourrait ; `gh`
  n'est pas coupé.
- **Politique intouchable** : un ticket qui modifie `GATES.md`, `DECISIONS.md`,
  `WAVES.md`, `EPICS.md`, la queue ou l'inbox voit ces fichiers rétablis avant son gate.
- **Secrets** : avant tout push, le diff et l'historique de `task/<id>` sont
  contrôlés (`.env`, `.env.local`, clés privées, jetons reconnaissables). Trouvé
  = renvoyé au développeur, rien n'est poussé. Filet étroit : garde aussi la
  protection de push de GitHub ou gitleaks.
- **Relecteurs** : les sceptiques et la vérification
  n'ont pas Write/Edit, et tout ce qu'ils modifieraient est annulé ; l'équipe
  de planification n'a ni commit, ni push, ni checkout.
- **Parking** : une tâche qui échoue (gate, sceptiques, vérification) est
  parquée sur `parked/<id>` avec ses constats ; la boucle continue avec le
  reste. 3 parkings consécutifs = arrêt complet.
- **Reprise après crash** : runner unique par dépôt (`run/runner.pid`),
  workers adoptés ou repris dans leur worktree, rien ne se perd.
- **NEVER lists** : si une étape semble exiger un item NEVER, l'agent écrit le
  blocage dans PROGRESS.md et s'arrête — il n'improvise pas autour.

## Tester le runner

`tests/run.sh` (une dizaine de secondes) : de faux `claude` et `gh`, des dépôts
jetables, ni réseau ni modèle. À lancer après toute modification des scripts,
puis un court run réel sur un dépôt jetable : les faux CLI ne montrent pas tout.
Jamais pendant qu'un run utilise ces mêmes scripts.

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
bloqués. Sans jq, python3 lit les sorties des agents (l'un des deux est requis).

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
honnêtes, ratchet, tâches recon, sceptiques et portes : maison. Rôles
spécialisés et chaîne brief → PRD → architecture → tickets : inspirés de la
BMad Method (docs.bmad-method.org) et de GitHub Spec Kit
(github.github.io/spec-kit) — ici sans framework, un `claude -p` par rôle.
