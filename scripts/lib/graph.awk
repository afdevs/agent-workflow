# graph.awk — le graphe des tâches, calculé en une passe à chaque tour de boucle.
# POSIX awk (BWK/macOS, gawk, mawk) : pas d'extension GNU.
#
# Entrée (TSV, mélangée dans n'importe quel ordre sauf T dans l'ordre de la queue) :
#   T <id> <risk> <wave> <deps> <file>   une ligne par tâche
#   S <id> <status>                      état courant (absent = pending)
#   V <wave>                             vague déjà vérifiée (gate d'intégration vert)
#   C <id> <chemins>                     touches: déclaré (modes ready et held seulement)
#
# -v mode=
#   validate  "ERR\t…" / "WARN\t…" : ids dupliqués, deps inconnues, cycles, owner en amont
#   ready     "prio\tordre\tid\tfile" des tâches lançables de la vague courante
#             (trier : sort -k1,1nr -k2,2n — chemin critique d'abord, puis ordre de queue)
#             Deux tâches dont les touches: se recoupent ne sont jamais lancées ensemble.
#   held      "id\tautre\tchemin" : prêtes, mais retenues par une tâche en cours
#             (ou prioritaire) qui touche les mêmes fichiers
#   wave      "w\ttotal\tdone\tactive\tready\tblocked\tunknown" pour la vague courante,
#             rien s'il ne reste aucune vague non vérifiée avec du travail exécutable
#   blocked   "id\tbloqueur" : tâches en attente derrière une tâche parquée (transitivement)
#   waves     "w\ttotal\tdone\tactive\tblocked\tverified" pour chaque vague
#
# « Exécutable » = risk auto|review. Les tâches owner relèvent de la porte finale :
# elles n'appartiennent à aucune vague exécutable et rien ne peut en dépendre.

BEGIN { FS = "\t"; n = 0; nnoid = 0 }

{ sub(/\r$/, "") }

$1 == "T" {
  t = $2
  if (t == "") { noid[++nnoid] = $6; next }
  if (t in risk) { dupl[t] = 1; next }
  ids[++n] = t; order[t] = n
  risk[t] = $3; depstr[t] = $5; file[t] = $6
  w = $4; gsub(/[^0-9]/, "", w); wave[t] = (w == "" ? 1 : w + 0)
  next
}
$1 == "S" { st[$2] = $3; next }
$1 == "V" { verified[$2 + 0] = 1; next }
$1 == "C" { touchstr[$2] = $3; next }

function stat(t) { return (t in st) ? st[t] : "pending" }
function runnable(t) { return risk[t] == "auto" || risk[t] == "review" }
function active(s) { return s == "running" || s == "ready" }

# Longueur du chemin critique en aval de t (t compris) : lancer d'abord ce qui
# débloque la plus longue chaîne raccourcit le run entier.
function cp(t,   i, u, best, v) {
  if (t in memo) return memo[t]
  if (t in visiting) return 0
  visiting[t] = 1; best = 0
  for (i = 1; i <= nr[t]; i++) { u = R[t, i]; v = cp(u); if (v > best) best = v }
  delete visiting[t]
  memo[t] = best + 1
  return memo[t]
}

# Première tâche parquée en amont de t, "" sinon.
function blocker(t,   i, d, b) {
  if (t in bmemo) return bmemo[t]
  if (t in bvisit) return ""
  bvisit[t] = 1
  for (i = 1; i <= nd[t]; i++) {
    d = D[t, i]
    if (!(d in risk)) continue
    if (stat(d) == "blocked") { bmemo[t] = d; return d }
    if (stat(d) != "done") { b = blocker(d); if (b != "") { bmemo[t] = b; return b } }
  }
  bmemo[t] = ""
  return ""
}

function deps_done(t,   i, d) {
  for (i = 1; i <= nd[t]; i++) {
    d = D[t, i]
    if (stat(d) != "done") return 0
  }
  return 1
}

# touches: → préfixes de chemin, sans rien après le premier joker (* ? {).
# Prudent exprès : trop sérialiser coûte du temps, pas assez coûte un conflit.
# Les [crochets] restent littéraux : app/[id]/page.tsx est un vrai chemin.
function load_touches(t,   m, a, j, p, cut) {
  nt[t] = 0
  if (!(t in touchstr)) return
  m = split(touchstr[t], a, /[ ,;]+/)
  for (j = 1; j <= m; j++) {
    p = a[j]; if (p == "") continue
    if (match(p, /[*?{]/)) { p = substr(p, 1, RSTART - 1); if (!sub(/\/[^\/]*$/, "", p)) p = "" }
    while (sub(/^\.\//, "", p) || sub(/^\/+/, "", p)) ;
    sub(/\/+$/, "", p); if (p == ".") p = ""
    P[t, ++nt[t]] = p
  }
}
# Le chemin commun à deux tâches ("." = tout le dépôt), "" si elles sont disjointes.
function overlap(t, u,   i, j, a, b) {
  for (i = 1; i <= nt[t]; i++) for (j = 1; j <= nt[u]; j++) {
    a = P[t, i]; b = P[u, j]
    if (a == "" || b == "") return (a b == "" ? "." : a b)
    if (a == b || index(a, b "/") == 1) return a
    if (index(b, a "/") == 1) return b
  }
  return ""
}
# Choisit, par priorité, les tâches prêtes sans fichier commun avec une tâche en
# cours (ou à intégrer) ni avec une prête mieux placée. Sans touches: rien ne retient.
function select_ready(cw,   i, j, k, t, c, x, nb) {
  for (i = 1; i <= n; i++) {
    t = ids[i]; load_touches(t)
    if (active(stat(t))) busy[++nb] = t
    else if (runnable(t) && wave[t] == cw && stat(t) == "pending" && deps_done(t)) {
      for (k = ++c; k > 1 && cp(cand[k - 1]) < cp(t); k--) cand[k] = cand[k - 1]
      cand[k] = t
    }
  }
  for (i = 1; i <= c; i++) {
    t = cand[i]
    for (j = 1; j <= nb; j++) if ((x = overlap(t, busy[j])) != "") break
    if (j <= nb) { if (mode == "held") print t "\t" busy[j] "\t" x; continue }
    busy[++nb] = t
    if (mode == "ready") print cp(t) "\t" order[t] "\t" t "\t" file[t]
  }
}

# Plus basse vague portant du travail exécutable et pas encore vérifiée.
function current_wave(   i, t, best) {
  best = -1
  for (i = 1; i <= n; i++) {
    t = ids[i]
    if (!runnable(t) || (wave[t] in verified)) continue
    if (best < 0 || wave[t] < best) best = wave[t]
  }
  return best
}

function validate(   i, j, k, t, d, u, q, head, changed, cyc) {
  for (k in dupl) print "ERR\tid dupliqué dans la queue : " k
  for (k = 1; k <= nnoid; k++) print "ERR\ttâche sans id : " noid[k]
  for (i = 1; i <= n; i++) {
    t = ids[i]
    if (risk[t] != "auto" && risk[t] != "review" && risk[t] != "owner")
      print "ERR\t" t " : risk '" risk[t] "' invalide (auto|review|owner)"
    for (j = 1; j <= nd[t]; j++) {
      d = D[t, j]
      # En modes issues, une tâche faite est une issue fermée : absente du fetch
      # mais « done » dans run/state. Seule une dep inconnue ET non faite est une erreur.
      if (!(d in risk)) { if (stat(d) != "done") print "ERR\t" t " dépend de '" d "', absente de la queue"; continue }
      if (d == t) { print "ERR\t" t " dépend d'elle-même"; continue }
      if (runnable(t) && risk[d] == "owner")
        print "ERR\t" t " dépend de la tâche owner " d " — owner = porte finale, rien ne peut l'attendre (découpe : l'agent prépare, l'humain applique après le merge)"
      if (wave[d] > wave[t])
        print "ERR\t" t " (vague " wave[t] ") dépend de " d " (vague " wave[d] ") — une dépendance ne peut pas venir d'une vague ultérieure"
    }
  }
  # Cycles. Kahn retire tout ce qui n'est pas dans un cycle ou en aval d'un
  # cycle ; on épluche ensuite l'aval (nœuds sans dépendant restant) pour ne
  # nommer que les tâches réellement prises dans une boucle.
  for (i = 1; i <= n; i++) {
    t = ids[i]; indeg[t] = 0
    for (j = 1; j <= nd[t]; j++) if (D[t, j] in risk) indeg[t]++
  }
  q = 0; head = 1
  for (i = 1; i <= n; i++) if (indeg[ids[i]] == 0) Q[++q] = ids[i]
  while (head <= q) {
    t = Q[head++]; removed[t] = 1
    for (j = 1; j <= nr[t]; j++) { u = R[t, j]; if (--indeg[u] == 0) Q[++q] = u }
  }
  for (i = 1; i <= n; i++) {
    t = ids[i]; if (t in removed) continue
    od[t] = 0
    for (j = 1; j <= nr[t]; j++) if (!(R[t, j] in removed)) od[t]++
  }
  changed = 1
  while (changed) {
    changed = 0
    for (i = 1; i <= n; i++) {
      t = ids[i]
      if ((t in removed) || od[t] > 0) continue
      removed[t] = 1; changed = 1
      for (j = 1; j <= nd[t]; j++) { d = D[t, j]; if ((d in risk) && !(d in removed)) od[d]-- }
    }
  }
  cyc = ""
  for (i = 1; i <= n; i++) if (!(ids[i] in removed)) cyc = cyc " " ids[i]
  if (cyc != "") print "ERR\tcycle de dépendances entre :" cyc
}

END {
  for (i = 1; i <= n; i++) {
    t = ids[i]; s = depstr[t]; gsub(/[,;]/, " ", s)
    m = split(s, a, " "); nd[t] = 0
    for (j = 1; j <= m; j++) {
      d = a[j]
      if (d == "" || d == "-") continue
      nd[t]++; D[t, nd[t]] = d
      if (d in risk) { nr[d]++; R[d, nr[d]] = t }
    }
  }

  if (mode == "validate") { validate(); exit }

  if (mode == "blocked") {
    for (i = 1; i <= n; i++) {
      t = ids[i]
      if (!runnable(t) || stat(t) != "pending") continue
      b = blocker(t)
      if (b != "") print t "\t" b
    }
    exit
  }

  if (mode == "waves") {
    for (i = 1; i <= n; i++) {
      t = ids[i]; if (!runnable(t)) continue
      w = wave[t]; seenw[w] = 1; tot[w]++
      s = stat(t)
      if (s == "done") dn[w]++
      else if (active(s)) ac[w]++
      else if (s == "blocked" || (s == "pending" && blocker(t) != "")) bl[w]++
    }
    for (w in seenw) print w "\t" tot[w] "\t" (dn[w] + 0) "\t" (ac[w] + 0) "\t" (bl[w] + 0) "\t" ((w in verified) ? 1 : 0)
    exit
  }

  cw = current_wave()
  if (cw < 0) exit

  if (mode == "ready" || mode == "held") { select_ready(cw); exit }

  if (mode == "wave") {
    ctot = cdn = cac = crd = cbk = cun = 0
    for (i = 1; i <= n; i++) {
      t = ids[i]
      if (!runnable(t) || wave[t] != cw) continue
      ctot++; s = stat(t)
      if (s == "done") cdn++
      else if (active(s)) cac++
      else if (s == "blocked") cbk++
      else if (s == "pending") { if (blocker(t) != "") cbk++; else if (deps_done(t)) crd++ }
      else cun++
    }
    print cw "\t" ctot "\t" cdn "\t" cac "\t" crd "\t" cbk "\t" cun
    exit
  }
}
