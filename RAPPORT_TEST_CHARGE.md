# Rapport de test de charge — Python_Testing_2627 (GUDLFT)

> Date d'exécution : **2026-12-09**
> Branche de travail : `test/test-charge` (créée depuis `96084a2`)
> Outil de charge : **Locust 2.47.0**
> Sources de référence des mesures : fichiers CSV dans `loadtests/results/` (produits par Locust) et logs serveur `server_*.err.log`.

---

## 1. Objectif et périmètre

**Objectif** : mesurer le comportement de l'application Flask `Python_Testing_2627` sous charge progressive (10 → 100 utilisateurs simultanés), pour les parcours publics, authentifiés et de réservation, et documenter les performances réelles ainsi que les risques observés.

**Périmètre** :
- Application Flask servie en local par le serveur de développement Werkzeug.
- Données **isolées** dans `loadtests/data/` (aucune donnée de production, aucun fichier original modifié).
- Mesures de débit, temps de réponse et erreurs pour trois scénarios (S1, S2, S3).
- Vérification de l'intégrité des réservations (stock/points) sur le scénario S3.

**Hors périmètre** :
- Test en environnement de production ou derrière un vrai serveur WSGI.
- Tests de montée en charge distribuée (plusieurs machines de charge).
- Test du chemin métier « stock épuisé » (voir section 10).

---

## 2. Environnement technique et configuration

| Élément | Valeur constatée |
|---|---|
| Système | Windows (win32) |
| Python | 3.13.3 |
| Environnement virtuel | `.venv` |
| Flask | 3.1.3 |
| Werkzeug | 3.1.9 |
| Locust | 2.47.0 |
| Serveur applicatif | `python -m flask --app <server.py> run --no-reload` (serveur **de développement** Werkzeug, `threaded=True` par défaut) |
| Port | 5050 |
| Répertoire de travail du serveur | `loadtests/data/` (afin que les `open("clubs.json")` / `open("competitions.json")` relatifs lisent les **fixtures isolées**) |

**Remarque de reproductibilité** : `requirements.txt` déclare des versions plus anciennes (`Flask==1.1.2`, `Werkzeug==1.0.1`, etc.) que celles réellement installées dans le `.venv`, et **ne liste pas Locust**. Pour reproduire, installer explicitement l'outil de charge (`pip install locust==2.47.0`). Les résultats ci-dessous correspondent aux versions **effectivement utilisées** listées ci-dessus.

**Fixtures isolées utilisées** :
- `loadtests/data/clubs.json` : `Load Test Club` (email `loadtest@example.com`, **100 000 000** points) et `Load Test Club B` (100 000 000 points).
- `loadtests/data/competitions.json` : `Load Test Festival` (date 2030-06-15, **10 000 000** places) et `Load Test Classic` (date 2030-11-20, 10 000 000 places).

**Preuve d'isolation** (vérifiée avant exécution) :
- `/points` contient `Load Test Club` mais **aucun** des clubs originaux (`Simply Lift`, `Iron Temple`, `She Lifts`).
- `POST /showSummary` avec `loadtest@example.com` renvoie une page contenant `Load Test Festival` et **pas** `Spring Festival`.
- Les empreintes SHA256 de `competitions.json`, `clubs.json` et `server.py` sont **identiques avant et après** l'ensemble des tests.

**Commandes d'orchestration exécutées** :
```powershell
.\loadtests\run_load_tests.ps1 -Scenarios public
.\loadtests\run_load_tests.ps1 -Scenarios auth
.\loadtests\run_load_tests.ps1 -Scenarios booking
```

Invocation Locust utilisée pour chaque palier (via le script) :
```powershell
python -m locust -f locustfile.py <UserClass> --headless -u <N> -r 5 -t 60s --host http://127.0.0.1:5050 --csv <prefix> --only-summary
```

---

## 3. Présentation des scénarios S1, S2 et S3

Les trois scénarios sont définis dans `locustfile.py`. Chaque `HttpUser` possède un temps de réflexion `wait_time = between(1, 3)` secondes.

| Scénario | Classe Locust | Actions | Authentification | Poids des tâches |
|---|---|---|---|---|
| **S1 — Public** | `PublicUser` | `GET /` et `GET /points` | Aucune | `GET /` = 1 ; `GET /points` = 2 |
| **S2 — Authentifié** | `AuthUser` | `on_start` : `POST /showSummary` (login), puis `GET /book/<competition>/<club>` et `GET /points` | Session via login | `GET /book/...` = 3 ; `GET /points` = 1 |
| **S3 — Réservation** | `BookingUser` | `on_start` : `POST /showSummary` (login), puis `POST /purchasePlaces` (1 place par requête) | Session via login | `POST /purchasePlaces` = 1 |

**Critères de réussite / classification** :
- S1 et S2 : réponse **HTTP 200** = succès ; toute autre issue = échec technique.
- S3 : `POST /purchasePlaces` renvoyant **200** = réservation **acceptée** ; **302** = **refus** (validation métier ou accès/session, redirection) ; tout autre code ou erreur de connexion = **erreur technique**.
- L'identification 200/302 des réservations est faite à partir des **logs d'accès serveur** (autorité sur ce qui a réellement été traité), indépendamment du comptage Locust.

---

## 4. Méthodologie

- **Paliers** : 10, 25, 50 et 100 utilisateurs simultanés.
- **Montée en charge** : `spawn-rate = 5 utilisateurs/seconde`.
- **Durée** : **60 secondes** de charge utile par palier (hors temps de montée et de démarrage).
- **Redémarrage entre paliers** : le serveur Flask est **arrêté puis relancé** avant chaque palier. Comme l'application charge ses données en mémoire à l'import et ne les persiste jamais sur disque, le redémarrage **réinitialise l'état mémoire** (stock et points reviennent aux valeurs des fixtures). Cela garantit l'indépendance des paliers.
- **Contrôle de santé** : avant chaque palier, le script attend que `GET /` réponde 200.
- **Condition d'arrêt** : si le taux d'échec agrégé d'un palier dépasse **10 %**, ou si Locust se termine avec un code non nul, la montée en charge du scénario est stoppée.
- **Sorties** : pour chaque couple (scénario, palier), Locust écrit `<scenario>_<N>u_stats.csv`, `_failures.csv`, `_exceptions.csv` ; le script conserve aussi les logs serveur `server_<scenario>_<N>u.err.log` et, pour S3, un récapitulatif `booking_state.csv`.
- **Durée observée par scénario** : les fenêtres Locust (montée en charge + charge utile + redémarrages entre paliers) durent S1 env. 4 min 13 s, S2 env. 4 min 13 s et S3 env. 4 min 15 s ; les logs serveur, qui incluent en plus le contrôle de santé et les lectures d'état, couvrent environ S1 4 min 15 s, S2 4 min 15 s et S3 4 min 17 s.

> Les valeurs de performance sont **lues dans les CSV Locust** (ligne `Aggregated`). Les comptages HTTP de S3 proviennent des **logs serveur**.

---

## 5. Résultats réels par scénario

Les colonnes « Moyenne », « Médiane » et « p95 » sont en millisecondes. Les débits sont en requêtes/seconde.

### 5.1 Scénario S1 — Public

| Palier | Requêtes | Req/s | Moyenne | Médiane | p95 | Erreurs | Taux d'erreur |
|---:|---:|---:|---:|---:|---:|---:|---:|
| 10 u | 293 | 5,01 | 5,19 | 4 | 12 | 0 | 0,00 % |
| 25 u | 719 | 12,34 | 4,81 | 4 | 7 | 0 | 0,00 % |
| 50 u | 1357 | 23,22 | 5,09 | 5 | 8 | 0 | 0,00 % |
| 100 u | 2490 | 42,65 | 5,79 | 5 | 10 | 1 | 0,04 % |

**Détail par route à 100 u** :

| Route | Requêtes | Req/s | Moyenne | Médiane | p95 | Erreurs |
|---|---:|---:|---:|---:|---:|---:|
| `GET /` | 832 | 14,25 | 5,77 | 5 | 10 | 0 |
| `GET /points` | 1658 | 28,40 | 5,80 | 5 | 10 | 1 |

### 5.2 Scénario S2 — Authentifié

| Palier | Requêtes | Req/s | Moyenne | Médiane | p95 | Erreurs | Taux d'erreur |
|---:|---:|---:|---:|---:|---:|---:|---:|
| 10 u | 300 | 5,13 | 5,75 | 4 | 11 | 0 | 0,00 % |
| 25 u | 738 | 12,68 | 5,44 | 4 | 12 | 0 | 0,00 % |
| 50 u | 1417 | 24,25 | 5,57 | 4 | 11 | 0 | 0,00 % |
| 100 u | 2569 | 43,99 | 6,34 | 5 | 13 | 0 | 0,00 % |

**Détail par route à 100 u** :

| Route | Requêtes | Req/s | Moyenne | Médiane | p95 | Erreurs |
|---|---:|---:|---:|---:|---:|---:|
| `GET /book/<competition>/<club>` | 1847 | 31,63 | 6,00 | 5 | 12 | 0 |
| `GET /points` | 622 | 10,65 | 5,74 | 5 | 12 | 0 |
| `POST /showSummary (login)` | 100 | 1,71 | 16,33 | 15 | 51 | 0 |

### 5.3 Scénario S3 — Réservation

| Palier | Requêtes | Req/s | Moyenne | Médiane | p95 | Erreurs | Taux d'erreur |
|---:|---:|---:|---:|---:|---:|---:|---:|
| 10 u | 305 | 5,21 | 6,41 | 6 | 13 | 0 | 0,00 % |
| 25 u | 744 | 12,74 | 6,79 | 6 | 13 | 0 | 0,00 % |
| 50 u | 1408 | 24,08 | 7,72 | 7 | 15 | 0 | 0,00 % |
| 100 u | 2588 | 44,38 | 9,09 | 7 | 21 | 0 | 0,00 % |

**Détail par route à 100 u** :

| Route | Requêtes | Req/s | Moyenne | Médiane | p95 | Erreurs |
|---|---:|---:|---:|---:|---:|---:|
| `POST /purchasePlaces` | 2488 | 42,66 | 8,58 | 7 | 18 | 0 |
| `POST /showSummary (login)` | 100 | 1,71 | 21,67 | 21 | 35 | 0 |

---

## 6. Analyse des résultats et évolution avec la charge

- **Débit** : croissance quasi linéaire avec le nombre d'utilisateurs sur les trois scénarios. Débit agrégé observé à 100 u : S1 ≈ **42,65 req/s**, S2 ≈ **43,99 req/s**, S3 ≈ **44,38 req/s**.
- **Latence des GET (S1/S2)** : remarquablement stable. Moyenne entre **4,81 et 5,79 ms** (S1) et **5,44 à 6,34 ms** (S2) ; p95 ≤ **13 ms** sur tous les paliers.
- **Latence des réservations (S3)** : elle **augmente avec la charge** — moyenne 6,41 → 6,79 → 7,72 → **9,09 ms**, p95 13 → 13 → 15 → **21 ms** entre 10 et 100 u. `POST /purchasePlaces` est plus coûteux que les GET car il effectue validations + écriture mémoire + rendu complet de `welcome.html`.
- **Login (`POST /showSummary`)** : coût plus élevé que les GET. En S2, la médiane passe de **46 ms à 10 u** à **≈14–15 ms de 25 à 100 u** (effet de démarrage à froid : premières requêtes + rendu complet ; échantillon réduit à 10 logins au palier 10 u). En S3, la médiane du login passe de 14 ms à 10 u à **21 ms** à 100 u, cohérent avec la contention CPU croissante en local.
- **Aucune saturation** visible jusqu'à 100 u : pas d'effondrement du débit, pas d'explosion des latences, pas de 5xx.

---

## 7. Résultats spécifiques aux réservations (S3)

Chaque palier repart d'un serveur redémarré : **stock initial = 10 000 000** et **points initiaux = 100 000 000** à chaque palier. `Acceptées` = nombre de réponses **200** sur `POST /purchasePlaces` comptées dans le **log serveur** ; `Refusées` = réponses **302**.

| Palier | Acceptées (200) | Refusées (302) | Autres statuts | Stock final | Stock attendu (initial − acceptées) | Delta stock | Points finaux | Points attendus | Delta points |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 10 u | 298 | 0 | 0 | 9 999 702 | 9 999 702 | **0** | 99 999 702 | 99 999 702 | **0** |
| 25 u | 724 | 0 | 0 | 9 999 276 | 9 999 276 | **0** | 99 999 276 | 99 999 276 | **0** |
| 50 u | 1369 | 0 | 0 | 9 998 631 | 9 998 631 | **0** | 99 998 631 | 99 998 631 | **0** |
| 100 u | 2505 | 0 | 0 | 9 997 495 | 9 997 495 | **0** | 99 997 495 | 99 997 495 | **0** |

**Interprétation** :
- **Aucune survente ni incohérence de points observée** : à chaque palier, `stock final = stock initial − acceptées` et `points finaux = points initiaux − acceptées`, exactement.
- **Aucun refus (302)** sur ces runs : le stock étant volontairement très élevé (10 M), le chemin « stock épuisé » n'a pas été sollicité.
- **Aucune erreur HTTP serveur** : les logs serveur S3 ne contiennent que des **200** ; aucun `500`, aucun `Traceback`.
- **Aucune erreur de connexion** : `booking_*_failures.csv` et `booking_*_exceptions.csv` sont vides (en-tête seul).
- **Écart de comptage serveur vs Locust** : le log serveur peut compter **plus** de requêtes que le CSV Locust (ex. 2612 lignes 200 côté serveur vs 2588 requêtes dans le CSV à 100 u). Cet écart de 24 se décompose en **17 réservations comptées côté serveur mais non finalisées dans l'instantané CSV** (2505 `POST /purchasePlaces` acceptées côté serveur vs 2488 dans le CSV) et **7 requêtes auxiliaires du script** non comptées par Locust (1 `GET /` de contrôle de santé + 2 `POST /showSummary` + 2 `GET /book` + 2 `GET /points`). C'est pourquoi la cohérence stock/points est calculée à partir du **comptage serveur** (autorité), et non du CSV.

---

## 8. Analyse des anomalies et risques

### 8.1 S1 — unique échec à 100 utilisateurs
- **1 seul échec** sur 2490 requêtes (taux **0,04 %**) : `GET /points`, erreur enregistrée `status 0` (`public_100u_failures.csv`).
- `status 0` est une **erreur de connexion côté client** (connexion réinitialisée/échouée, aucune réponse HTTP reçue), **et non une erreur HTTP serveur**.
- Confirmation par les logs serveur S1 : **toutes les requêtes journalisées sont des 200** (aucun 5xx, aucun `Traceback`). Une erreur de connexion côté client n'implique donc pas d'erreur applicative côté serveur (une réponse perdue côté client n'est pas exclue, mais aucune trace d'erreur serveur n'apparaît).
- **Effet sur l'orchestration** : cet unique `status 0` a fait sortir Locust avec le **code 1** au palier 100 u, déclenchant le message d'arrêt du script ; comme 100 u était le dernier palier, les quatre paliers ont bien été exécutés.
- Conclusion : incident **transitoire de transport** au pic de 100 u, à surveiller mais non représentatif d'une défaillance applicative.

### 8.2 S2 — aucun échec
- **0 échec** sur les 4 paliers ; `auth_*_failures.csv`/`auth_*_exceptions.csv` vides ; logs serveur **exclusivement 200** ; aucune redirection parasite (aucun 302) ; session maintenue (login 200 puis `GET /book` 200).

### 8.3 Écart entre l'affichage console Locust et les CSV
- Sur certains paliers, l'affichage console de fin montre un pic de latence isolé nettement supérieur au CSV (fourchettes observées dans la console : S1 100 u ≈ 235–240 ms vs CSV max 30,58 ms ; S2 100 u ≈ 190–193 ms vs CSV max 61,46 ms ; S3 50 u ≈ 327–330 ms vs CSV max 29,23 ms). Ces valeurs console ne sont **pas reproductibles à partir des CSV** (elles n'y figurent pas et ne sont pas archivées).
- La **cause exacte de cet écart n'a pas été établie** (probable différence de synchronisation entre l'affichage console et l'écriture du CSV, mais non démontrée). **Le CSV est utilisé comme source de référence** pour toutes les mesures du présent rapport.

### 8.4 Risque théorique de concurrence (état global mutable partagé)
- `server.py` charge `competitions` et `clubs` **une seule fois à l'import** dans des variables globales mutables, partagées par toutes les requêtes. `purchasePlaces` effectue une séquence **lire → valider → écrire** (`competition["numberOfPlaces"]`, `club["points"]`) **sans verrou**.
- Le serveur `flask run` est `threaded=True` : plusieurs requêtes peuvent donc s'exécuter en parallèle. Un entrelacement dans la fenêtre lecture/écriture pourrait provoquer des **mises à jour perdues** (deux réservations acceptées mais une seule décomptée → survente relative).
- **Constat expérimental** : sur ces runs, **aucune mise à jour perdue** n'a été observée (deltas stock/points = 0 partout). La section critique est probablement très courte et le débit modéré (≈ 44 req/s), ce qui rend une collision peu probable — mais cette probabilité n'a pas été mesurée.
- **Mise en garde importante** : **l'absence de survente observée n'est pas une preuve de thread-safety.** Le risque reste **théorique mais réel**, et pourrait se manifester à plus forte concurrence, avec des temps de traitement plus longs, ou sous un vrai serveur multi-workers. Une protection (verrou, transaction, base de données) serait nécessaire avant tout usage en production.

### 8.5 Écart `requirements.txt` vs environnement réel
- `requirements.txt` ne reflète pas les versions installées (Flask 3.1.3 / Werkzeug 3.1.9 réellement utilisés). Risque de reproductibilité pour d'autres postes/CI.

---

## 9. Limites des tests

- **Serveur de développement Werkzeug** : mono-processus multi-thread (`threaded=True`), non représentatif d'une cible de production (Gunicorn/uWSGI/Waitress, multi-workers, reverse proxy).
- **Exécution locale** : Locust et le serveur Flask tournent sur **la même machine**, ce qui crée de la contention CPU et peut gonfler les latences aux paliers élevés.
- **Pas de test de production** : aucune mesure sur un environnement déployé ni derrière un load balancer.
- **Durée courte** : 60 s de charge utile par palier ; pas de test d'endurance (saturation mémoire, fuites, dérive dans le temps).
- **Runs uniques** : un seul run par (scénario, palier) ; pas de répétition ni d'intervalle de confiance/variance.
- **Assets statiques non chargés** : Locust ne récupère pas `static/style.css` ; la charge réelle perçue par un navigateur serait vraisemblablement plus élevée.
- **Stock très élevé** : avec 10 000 000 de places, le **chemin de refus métier (stock épuisé)** et une **survente réelle** ne sont pas exercés ; le scénario S3 mesure surtout le débit et la cohérence des décomptes.
- **Données en mémoire** : l'application ne persiste rien ; la cohérence observée vaut pour l'état mémoire du processus, pas pour un stockage durable.
- **Pas de test d'authentification/sécurité** : la connexion se fait par simple email (POC), ce n'est pas un test de sécurité.

---

## 10. Proposition d'amélioration (non exécutée)

> Les éléments suivants sont des **propositions**. Ils **n'ont pas été exécutés** et aucun résultat ne leur est associé dans ce rapport.

1. **Scénario « petit stock » dédié** : utiliser une fixture de test avec un stock volontairement faible (par ex. 25 places) et un compte à points limités, afin d'exercer réellement le **chemin de refus métier** (302 « pas assez de places » / « pas assez de points ») et de vérifier la **survente** par comparaison `acceptées` vs `stock initial − stock final`. À exécuter sur des fixtures isolées, avec redémarrage entre paliers.
2. **Test de concurrence ciblé** : forte concurrence synchronisée (barrière de départ) pour maximiser la probabilité d'entrelacement sur la section critique lire→écrire, et vérifier les deltas stock/points.
3. **Durcissement applicatif** : introduire un verrou/transaction ou une base de données pour rendre les décomptes atomiques ; ajouter des tests de concurrence automatisés.
4. **Comparaison de serveurs** : rejouer les mêmes scénarios sous un serveur WSGI de production (par ex. Waitress/Gunicorn) avec plusieurs workers.
5. **Charge plus réaliste** : charger aussi les assets statiques, allonger la durée (endurance), répéter les runs pour obtenir moyenne/écart-type, et répartir la charge sur plusieurs machines.
6. **Mise à jour de `requirements.txt`** pour refléter exactement l'environnement utilisé.

---

## 11. Conclusion générale

Sur l'environnement local de développement et avec des données isolées, l'application **n'a pas montré de saturation jusqu'à 100 utilisateurs simultanés** sur les trois parcours testés :
- débit agrégé de **≈42,7 à 44,4 req/s** à 100 u sur S1/S2/S3 ;
- temps de réponse GET stables (**≈4,8 à 6,3 ms** de moyenne, p95 ≤ 13 ms) ;
- réservations plus coûteuses mais maîtrisées (**~9 ms** de moyenne, p95 21 ms à 100 u) ;
- **0 erreur serveur (5xx)**, **0 refus (302)** et **0 incohérence** stock/points sur S3 ;
- un seul incident transitoire de **connexion** (`status 0`) en S1 à 100 u, sans erreur applicative associée.

Ces résultats sont **encourageants pour un POC**, mais ils ne préjugent pas du comportement en production : le serveur de dev, l'exécution locale, la non-persistance et surtout le **risque de concurrence sur l'état global mutable partagé** limitent la portée des conclusions. **L'absence de survente observée ne constitue pas une preuve de thread-safety.** Un test dédié à petit stock et un durcissement de la gestion de l'état sont recommandés avant toute mise en production.

---

### Annexe — Fichiers de résultats utilisés

| Fichier | Contenu |
|---|---|
| `loadtests/results/public_{10,25,50,100}u_stats.csv` | Métriques S1 |
| `loadtests/results/public_100u_failures.csv` | Unique échec S1 (`status 0`) |
| `loadtests/results/auth_{10,25,50,100}u_stats.csv` | Métriques S2 |
| `loadtests/results/booking_{10,25,50,100}u_stats.csv` | Métriques S3 |
| `loadtests/results/booking_state.csv` | Stock/points/acceptées/refusées S3 |
| `loadtests/results/*_stats_history.csv` | Historique temporel (pas de 10 s) des métriques Locust (non exploité dans ce rapport) |
| `loadtests/results/server_{public,auth,booking}_<N>u.err.log` | Logs d'accès serveur (répartition des codes HTTP) |
| `locustfile.py` | Définition des scénarios S1/S2/S3 |
| `loadtests/run_load_tests.ps1` | Orchestration des paliers |
| `loadtests/data/clubs.json`, `loadtests/data/competitions.json` | Fixtures isolées |
