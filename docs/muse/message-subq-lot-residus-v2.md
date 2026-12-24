SubQ, lot ULPM « résidus », issues #13, #16, #17 et #18 : fermer ce qui reste des audits, sans rouvrir ce qui est livré.

Contexte : les lots P0, P0-bis, P1-1, P1-2 et P1-3 sont clôturés. Ce lot démarre depuis main à 741ff6a, 384 tests, 0 échec, 0 sauté, CI verte ; confirme ce point de départ et ne perds aucun test en route. #36 reste hors périmètre, en attente de la nouvelle clé APT de Rom. Le test instable non reproduit de l'étape 0 du P1-3 reste sous surveillance : si l'échec réapparaît, capture la ligne sans perte et rapporte-la avant tout correctif.

Étape 0 — Triage des brouillons #3 et #4 (avant toute autre PR)
Deux PR brouillon de novembre sont toujours ouvertes, basées sur 705c3e1, donc avant tous les lots de durcissement : #3 (dépendances Debian transitives dans deb-pack, job CI ubuntu-24.04-arm) et #4 (points de montage rootfs, arguments CLI). Ne les fusionne pas telles quelles.
Pour chacune : dis ce qui est déjà dans main sous une autre forme, ce qui manque encore (la limitation « dépendances Debian enregistrées mais non traduites » du P1-3 suggère que #3 n'est pas reprise ; la détection rootfs du #54 ne couvre pas forcément les points de montage de #4), et ce qui est devenu faux ou dangereux depuis le durcissement. Rapport de triage d'abord, aucune reprise de code sans ma validation ; si une pièce mérite d'entrer, elle fera l'objet d'une issue et d'un lot séparés.
Note pour #16 : le job deb-pack de #3 tournait déjà sur ubuntu-24.04-arm, le runner ARM64 hébergé semble donc disponible pour ce dépôt.

Une PR par issue, dans cet ordre : #16, #13, #17, #18, après le rapport de triage de l'étape 0. La CI d'abord, parce qu'elle protège tout le reste ; la documentation en dernier, parce qu'elle doit décrire l'état final du lot.

1. #16 — CI complète (résidu commenté dans l'issue)
Reste exactement : CI non-Debian et ARM64, actions épinglées par SHA, permissions minimales et timeouts généralisés, couverture élargie non traitée.
- Matrice CI : au minimum une distribution non-Debian et un runner ARM64 si GitHub le fournit pour ce dépôt ; si l'ARM64 hébergé est indisponible, documente-le avec la preuve et mets en place le meilleur substitut honnête (émulation QEMU ciblée sur les tests sensibles à l'architecture, ou job manuel documenté), sans prétendre à une couverture ARM64 réelle.
- Toutes les actions tierces épinglées par SHA complet, avec commentaire de version ; permissions du workflow au minimum nécessaire, déclarées explicitement ; timeout sur chaque job.
- ULPM_REQUIRE_ALL_TESTS=1 reste actif sur toutes les jambes de la matrice : un skip sur une plateforme est un échec visible, pas un silence. Si un test est inapplicable sur une plateforme, il le déclare et le compte séparément, jamais en PASS.
- Couverture élargie : dispatch des commandes, make install DESTDIR, faux ulpm pour ulrm — au moins les chemins critiques non couverts, nommés dans la PR.

2. #13 — Manifest et plan complets (résidu commenté dans l'issue)
Reste exactement : ordre des versions unifié et défini par ULPM ; transport de dependencies/runtime/type dans le plan ; dépendances objet typées et bornes du manifest ; décisions différées provenance, séparation/migration des données et capacités hôte.
- Ordre des versions : un ordre total défini par ULPM, documenté, indépendant des outils de l'hôte (plus de dépendance à sort -V ou dpkg selon la machine), couvrant époque Debian conservée par #15, pré-versions et suffixes ; matrice de tests de comparaisons, y compris égalités et cas limites, et cohérence entre résolution, index, révocation et downgrade.
- Le plan de dépendances transporte dependencies, runtime et type jusqu'à la transaction : ce que le résolveur a décidé est exactement ce qui est installé, runtime compris ; test de bout en bout avec runtime contraint.
- Dépendances objet typées dans le validateur : chaque forme acceptée est typée champ par champ, toute forme inconnue refusée ; bornes du manifest explicites (tailles de chaînes, nombre d'entrées, profondeurs) refusées au-delà, avec tests aux bornes.
- Décisions différées (provenance, séparation/migration des données, capacités hôte) : ne les implémente pas dans ce lot ; écris-les comme décisions documentées avec le critère qui les rouvrirait, dans l'issue ou la documentation.

3. #17 — Installateur vérifié et layouts unifiés (résidu commenté dans l'issue)
Reste exactement : vérification des téléchargements réseau de install.sh, unification des layouts d'installation, source locale en mode pipe et injection BIN_DIR (B13/B14).
- Tout téléchargement réseau de l'installateur est vérifié avant usage : checksum ou signature contre une valeur épinglée ou publiée par un canal distinct du fichier téléchargé ; échec de vérification = refus avant écriture. Même exigence que self-update : pas de confiance TOFU silencieuse, limitation écrite si un canal ne peut pas être vérifié.
- Un seul layout d'installation de référence : install.sh, Makefile et APT/Debup produisent la même arborescence ou documentent explicitement leurs écarts ; self-update compatible avec chaque layout supporté ou refus explicite et testé sur les layouts non supportés. Migration des installations existantes documentée, jamais de déplacement silencieux.
- B13 : en mode pipe, la source locale ne doit pas être devinée depuis $PWD ; --ref honoré ou refusé explicitement, jamais ignoré en silence.
- B14 : aucune injection possible via BIN_DIR ou variables d'environnement dans les fichiers de shell modifiés ; valeurs validées et quotées, test avec valeur hostile.

4. #18 — Documentation vraie et duplication réduite
- Chaque affirmation publique du README et de la documentation pointe vers un test qui la démontre, ou est adoucie jusqu'à ce qui est démontré : « zero overhead », « any Linux », « 100% rootless », format v6 contre v5 réel, couverture de tests annoncée, --dry-run, syntaxe des permissions, codes de sortie, sémantique de recherche. La version annoncée est celle du code.
- Implémentations uniques pour logging, résolution de chemins, intégration desktop et complétion ; listes de modules/commandes définies une fois et dérivées partout où c'est possible. Pas de refactor big-bang : déduplication à comportement constant, prouvée par la suite existante, découpage de manage.sh/utils.sh seulement là où une responsabilité claire se sépare sans changer le comportement ; le reste est documenté comme dette assumée avec son critère de réouverture.
- Échecs masqués relus : chaque || true et 2>/dev/null restant est soit justifié en commentaire comme best-effort nommé, soit transformé en échec rapporté ; les échecs de durabilité (sync) sont rapportés, jamais transformés en succès.
- Le durcissement divers C/D de l'audit post-P0 rattaché à cette issue est traité ou explicitement reclassé avec justification.

Contraintes générales, mêmes règles que les lots précédents :
- Reproduction ou test échouant avant chaque correctif quand il s'agit d'un défaut ; pour la documentation, l'affirmation fausse citée avec le test qui la contredit ou son absence.
- Fail-closed partout ; compteur exact après chaque PR depuis la base 384, 0 échec, 0 sauté, ou écart expliqué. Aucun test ne disparaît.
- Aucune fusion sans ma validation. Pour chaque PR : problème reproduit ou affirmation auditée, correctif, décisions prises, compatibilité/migration, tests réels et résultats, limitations restantes.
- Après validation, fusions une par une dans l'ordre, mise à jour de la branche suivante sur le nouveau main, CI verte sur le nouveau commit et retest de main après chaque fusion ; fermeture de chaque issue seulement si ses critères sont couverts, sinon commentaire exact de ce qui reste — ce lot vise la fermeture des quatre, toute fermeture partielle doit être justifiée.

Objectif du lot : ne laisser aucune promesse sans preuve et aucun résidu sans propriétaire — après ce lot, il ne restera d'ouvert que #36, qui attend une clé, pas du code, et les brouillons #3/#4 auront un verdict de triage écrit.
