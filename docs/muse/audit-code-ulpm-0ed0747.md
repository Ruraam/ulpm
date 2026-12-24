# Audit du code ULPM — commit 0ed0747

Dépôt : `Ruraam/ulpm`  
Date d’audit : 2026-12-19  
Méthode : lecture du code Bash, de la documentation, des tests et de la CI ; vérifications syntaxiques ; exécution des tests dans un environnement sans `mksquashfs`/`unsquashfs`. Aucun fichier du dépôt n’a été modifié.

## Verdict

ULPM est un **prototype avancé / bêta technique**, nettement plus construit qu’un simple format d’archive :

- LPK = image SquashFS compressée en zstd, manifest JSON v5, trailer de signature Ed25519 ;
- index de dépôt statique signé et clé épinglée ;
- vérification SHA-256 et signature avant mutation lors des transactions ;
- résolution topologique des dépendances avec détection de cycles ;
- sandbox Bubblewrap rootless ;
- verrou global, snapshot et journal de récupération ;
- environ 9 700 lignes de Bash entre CLI, bibliothèques et installateur, plus documentation et tests.

En revanche, trois garanties centrales ne sont pas encore au niveau annoncé :

1. **Le sandbox ne contient pas encore un paquet de confiance devenu hostile.** Le manifest s’accorde lui-même ses permissions, avec des défauts larges et plusieurs contournements.
2. **Le plan de dépendances résolu n’est pas nécessairement le plan installé.** Version, dépôt et contrainte sont perdus, puis resélectionnés.
3. **Le rollback est compensatoire et incomplet**, pas une atomicité stricte : certains échecs de récupération peuvent être traités comme des succès.

La phrase qui résume l’audit :

> ULPM vérifie plutôt bien **qui a publié** ce qu’il télécharge ; il vérifie moins bien **ce que le paquet a le droit de faire**, **que ce qu’il installe est exactement ce que le résolveur avait décidé**, et **qu’un échec ramène toujours à l’état antérieur**.

---

## Points forts confirmés

- **Format inspectable** : SquashFS zstd, manifest JSON v5, signature Ed25519 en trailer (`docs/lpk-format.md:3-12`). Le manifest déclare identité, version, architecture, point d’entrée, runtime, dépendances, caractère partagé et permissions (`docs/lpk-format.md:93-112`).
- **Reproductibilité recherchée** : dates normalisées, permissions réduites, `mksquashfs -all-root -no-xattrs -mkfs-time` et `-reproducible` si disponible (`lib/pack.sh:353-394`).
- **Dépôts signés** : index avec SHA-256 par paquet et signature Ed25519 détachée (`docs/repositories.md:3-16`) ; vérification de la clé épinglée, de son empreinte, de la signature et d’un schéma d’index (`lib/repo.sh:111-176`).
- **Vérifications avant mutation** : téléchargement, SHA-256, signature, puis comparaison ID/version du manifest à l’index avant commit (`lib/transaction.sh:434-468`).
- **Sandbox par défaut** : refus sans Bubblewrap sauf opt-out explicite, `--clearenv`, `--cap-drop ALL`, `--new-session`, `--die-with-parent`, namespaces PID/UTS, payload en lecture seule (`lib/sandbox.sh:70-84`, `lib/sandbox.sh:893-914`, `lib/sandbox.sh:1029`).
- **Crypto par défaut stricte** : mode strict, rejet des paquets non signés ou non fiables, Ed25519 (`lib/crypto.sh:267-304`, `lib/crypto.sh:374-395`).
- **Hygiène Bash réelle** : `set -Eeuo pipefail`, citations généralement correctes, tableaux d’arguments, `mktemp`, verrou `flock`, écritures par fichier temporaire + renommage (`bin/ulpm:6`, `lib/utils.sh:540-572`).
- **Tests pertinents** sur signatures, altération, épinglage de clé et installation, avec isolation par `HOME`/XDG temporaires (`tests/run.sh:8-28`, `tests/run.sh:74-219`).

---

## Constats critiques

### 1. Symlink `root` du payload suivi jusqu’à l’hôte

Si `$mnt_dir/root` existe, il devient le payload sans vérifier qu’il s’agit d’un vrai répertoire et non d’un symlink (`lib/sandbox.sh:774-775`), avant bind-mount en lecture seule sur `/app` (`lib/sandbox.sh:1029`). Un SquashFS contenant `root -> /home/<user>` expose donc le home hôte en lecture dans le sandbox.

Même famille : `runtime`/`runtime_abi` du manifest sont concaténés sans validation dans un chemin (`lib/sandbox.sh:723-724`, `lib/sandbox.sh:220-228`), permettant une traversée `../` vers un répertoire hôte ensuite bind-monté sur `/usr` (`lib/sandbox.sh:916-920`).

**Correction :** refuser tout symlink aux frontières du payload, résoudre et confiner chaque chemin issu du manifest dans le montage, valider `runtime` comme identifiant simple.

### 2. Permissions auto-accordées par le manifest, défauts permissifs

Aucun consentement utilisateur n’apparaît dans le chemin d’exécution : le manifest s’accorde `home: read-write`, binds custom, D-Bus, devices, et le sandbox obéit. Défauts : réseau activé sans bloc `permissions` ; GPU, audio, GUI, DRI et input vrais par défaut ; Downloads en lecture-écriture par défaut (`lib/sandbox.sh:726-738`). Expositions inconditionnelles supplémentaires : `/media`, `/run/media`, `/mnt` en lecture-écriture, D-Bus système, `/dev/shm` partagé, `/dev/fb0` (`lib/sandbox.sh:905-913`, `lib/sandbox.sh:1019-1021`).

**Correction :** modèle de consentement à l’installation, défauts de moindre privilège, profil explicite `desktop-compat` plutôt que défauts silencieux, suppression des expositions inconditionnelles ou justification par capacité.

### 3. Binds custom : source sensible non filtrée, mode inconnu = lecture-écriture

Pour `filesystem.custom`, seule la destination est validée ; la source résolue n’est confrontée à aucune denylist (`lib/sandbox.sh:946-962`). Un manifest peut demander `~/.ssh`, `~/.gnupg` ou les clés ULPM. Tout mode différent de `ro`/`read` — y compris une faute de frappe — produit un bind lecture-écriture (`lib/sandbox.sh:955-958`), contrairement à `docs/security.md:164-167`.

**Correction :** denylist sur la source réelle, modes strictement énumérés, rejet de toute valeur inconnue, consentement explicite pour les binds hors données de l’app.

### 4. Rootfs et `--strict` : restrictions annoncées non appliquées

Un paquet se déclare rootfs et obtient un régime élargi ; les permissions du manifest y sont ignorées et le réseau forcé (`lib/sandbox.sh:699-704`). `--strict` n’est pas transmis au mode rootfs. En mode app, `--strict` ne coupe qu’une partie des expositions ; audio, GUI/X11, D-Bus, binds custom, media/mnt et D-Bus système subsistent (`lib/sandbox.sh:744-745`). Le seccomp n’est appliqué que si un fichier BPF préexiste, aucun n’est fourni (`lib/sandbox.sh:1181-1187`).

**Correction :** faire de `--strict` un plafond de capacités appliqué uniformément, y compris rootfs ; documenter exactement ce qu’il coupe ; fournir ou retirer la promesse seccomp.

### 5. D-Bus fail-open

Sans `xdg-dbus-proxy`, le bus de session complet est bindé directement (`lib/sandbox.sh:1143-1147`). Si le proxy échoue — y compris à cause d’une règle invalide fournie par le manifest sans validation (`lib/sandbox.sh:1087-1099`) — repli aussi sur le socket direct (`lib/sandbox.sh:1133-1141`). Un paquet peut donc provoquer lui-même le fallback. Le « session mode » du manifest supprime également le proxy (`lib/sandbox.sh:1149-1156`).

**Correction :** fail-closed : pas de proxy, pas de D-Bus, sauf consentement explicite de l’utilisateur ; valider les règles `talk`/`own`.

### 6. Usurpation d’`app_id` en exécution directe

`ulpm run` accepte un fichier local (`lib/run.sh:19-25`) ; l’`app_id` du manifest détermine données persistantes (`lib/sandbox.sh:758-759`) et namespace D-Bus (`lib/sandbox.sh:1079-1084`), sans lien vérifié entre signataire, `app_id` et épinglage d’éditeur dans ce chemin. Tout signataire de confiance peut revendiquer l’identité d’une autre app et accéder à ses données.

**Correction :** lier `app_id` à l’éditeur épinglé, ou namespace de données par signataire pour l’exécution directe non installée.

### 7. Le plan de dépendances n’est pas le plan installé

La résolution ne conserve qu’une liste d’ID (`lib/deps.sh:350-376`) ; version, dépôt et contrainte sont perdus. La transaction resélectionne ensuite la version la plus récente sans la contrainte (`lib/transaction.sh:16-82`, `lib/transaction.sh:391-394`). Une dépendance `<=2.0` ou épinglée `=1.4.2` peut donc être installée dans une autre version, ou échouer tardivement. Aggravant : un ID déjà traité ignore une seconde exigence plus stricte (`lib/deps.sh:241-262`).

De plus, `--repo` ne contraint ni la récursion (`lib/deps.sh:364`) ni les dépendances dans la transaction (`lib/transaction.sh:391-394`), contrairement à `docs/dependencies-transactions.md:115-117`.

**Correction prioritaire :** plan immuable `(id, version, arch, repo, file, sha256, contrainte)`, aucune resélection pendant téléchargement/commit, intersection des contraintes multiples.

### 8. Récupération après crash pouvant abandonner un état partiel

Le snapshot vit sous `~/.cache/ulpm/transactions`, le WAL ne contient qu’un chemin vers lui (`lib/transaction.sh:286-294`, `lib/transaction.sh:525-533`). Si le cache est nettoyé, la récupération supprime le journal sans rollback (`lib/transaction.sh:194-208`). Si le rollback de récupération échoue, aucun code d’échec explicite n’est retourné (`lib/transaction.sh:198-214`), et une nouvelle transaction peut démarrer (`lib/transaction.sh:276-284`).

**Correction :** snapshot hors cache, dans l’état durable ; échec de récupération = échec bruyant et blocage des nouvelles transactions.

### 9. Rollback pouvant déclarer un succès sans restaurer

Si `meta.json` est absent ou invalide, la liste des applications est vide et le rollback peut réussir sans restaurer les répertoires (`lib/transaction.sh:112-166`) ; snapshot et journal sont ensuite supprimés. Si `installed.db` n’existait pas avant, une base créée par la transaction n’est pas supprimée au rollback (`lib/transaction.sh:144-150`). L’historique n’est que partiellement restauré (`lib/transaction.sh:152-163`).

**Correction :** valider strictement les métadonnées, ne jamais supprimer le snapshot sur un rollback non prouvé, restaurer aussi l’absence initiale, inventorier tous les effets à annuler.

### 10. Jeton GitHub potentiellement envoyé à une URL arbitraire

`cmd_stream` construit un en-tête d’autorisation GitHub puis l’envoie vers `target_url` sans vérifier l’hôte dans `lib/stream.sh:176-197`, alors que toute URL HTTP(S) est acceptée (`lib/stream.sh:15-18`). Si un jeton est disponible, un stream tiers peut le divulguer, surtout en HTTP. Même famille : `ulrm` insère le jeton dans l’URL de clone, persistée dans `.git/config` (`bin/ulrm:141-145`).

**Correction :** n’envoyer le jeton qu’aux hôtes GitHub attendus, en HTTPS ; authentification éphémère pour les clones.

---

## Constats élevés

- **Rejeu d’ancien index signé** : pas d’expiration, de séquence monotone ni de révocation vérifiés (`lib/repo.sh:149-176`) ; HTTP accepté (`lib/repo.sh:46-56`). La signature empêche la modification, pas le retour à un ancien état signé.
- **Validation du manifest faible** : `validate_manifest` ne contrôle qu’une partie du schéma v5 documenté (`lib/pack.sh:20-41` vs `docs/lpk-format.md:51-112`) — version, dépendances, runtime, permissions et champs inconnus insuffisamment validés.
- **Détection rootfs avant extraction** : `is_rootfs_payload` teste un répertoire encore vide (`lib/pack.sh:599-610`) ; le mode assemblage d’un rootfs brut est donc incohérent.
- **Index et manifest peuvent raconter deux histoires** : la transaction ne compare que `id` et `version`, pas `name`, `arch`, dépendances ou runtime (`lib/transaction.sh:455-468`), alors que le snapshot utilise le `name` de l’index.
- **Index signé sans vérifier les paquets** : `repo_build_and_sign_index` ne vérifie ni signature ni manifest complet des LPK (`lib/repo.sh:209-255`).
- **Conversion `.deb` perteuse et silencieuse** : dépendances directes « bibliothèque » seulement, contraintes/alternatives/virtuels/transitifs non fidèlement résolus, échecs avalés, époque Debian supprimée (`lib/deb.sh:204-231`, `lib/deb.sh:353-414`). Un `.deb` GitHub repacké puis signé localement sans provenance explicite peut blanchir la confiance (`lib/deb.sh:306-331`, `lib/deb.sh:464-465`).
- **Extractions d’archives inégales** : ZIP Python rigoureux (`lib/pack.sh:131-213`), mais fallbacks `unzip`/TAR et TAR Python beaucoup moins contraints en symlinks, taille et nombre de fichiers (`lib/pack.sh:214-324`, `lib/deb.sh:12-57`).
- **Downloads pouvant retomber sur tout le home** en lecture-écriture (`lib/sandbox.sh:39-51`, `lib/sandbox.sh:941-944`).
- **TOCTOU vérification/montage** : signature vérifiée par chemin, puis même chemin monté plus tard sans copie privée ni re-vérification (`lib/crypto.sh:328-395`, `lib/sandbox.sh:615`, `lib/sandbox.sh:649-665`).
- **Confiance sans révocation** : clés personnelles auto-trustées, génération auto-ajoutée à la confiance, pas d’expiration ni de révocation (`lib/crypto.sh:124`, `lib/crypto.sh:374-391`) ; signature sans séparation de domaine entre paquets, index et signatures détachées (`lib/crypto.sh:240-249`, `lib/crypto.sh:447-471`).

---

## Architecture, qualité, tests

- **Croissance mal contenue** : `lib/manage.sh` 1 485 lignes, `install.sh` 1 206, `lib/utils.sh` 1 042 ; `cmd_install` ≈ 349 lignes (`lib/manage.sh:532-880`). Modules sourcés dans un même espace de noms (`bin/ulpm:115-123`), dépendances implicites testées par `declare -F`.
- **Duplications** : journalisation ×4, chemins recalculés partout, intégration desktop et complétion en double entre `install.sh` et les bibliothèques, liste des modules/commandes répétée. C’est le principal facteur de dérive docs/code.
- **Effets de bord au démarrage** : `--version`/`--help` créent toute l’arborescence d’état (`bin/ulpm:96-129`) ; l’intégration desktop peut être écrite lors de commandes de lecture (`bin/ulpm:131-146`). Les variables `ULPM_*_HOME` documentées sont écrasées (`bin/ulpm:96-99` vs `docs/cli-reference.md:428`).
- **`make check` cassé** : cible `ci` inexistante (`Makefile:17`), non exercée en CI.
- **Tests partiels et saut silencieux** : 26 tests passent ici, le bloc end-to-end est sauté sans avertissement si `mksquashfs`/`unsquashfs` manquent (`tests/run.sh:147`) ; la CI installe `squashfs-tools` (`.github/workflows/ci.yml:30`) mais ne couvre qu’Ubuntu x86_64, sans `make check` ni installation en `DESTDIR`.
- **Installateur fragile** : arbre local détecté depuis le répertoire courant (`install.sh:666-700`), checksums optionnels absents du dépôt (`install.sh:728-752`), confirmation implicite hors terminal (`install.sh:92-109`), désinstallation pouvant supprimer un `LIB_DIR` d’environnement en `rm -rf` privilégié (`install.sh:349-377`) et un binaire APT (`install.sh:328-332`).
- **`ulrm` en retrait** : placeholders de publication, paquet manquant non bloquant, détection de signature par `grep` de sortie humaine, `git pull || true` (`bin/ulrm:23-27`, `bin/ulrm:72-92`, `bin/ulrm:147-155`).
- **Documentation parfois survendue** : « zero overhead », « any Linux », « 100% rootless », format v6 annoncé contre v5 réel, suite de tests décrite plus large qu’elle n’est (`README.md:6`, `README.md:38-44`, `README.md:76`, `docs/architecture.md:165`).

---

## Priorités recommandées

### P0 — avant toute distribution à des tiers

1. Confiner tous les chemins issus du manifest ; refuser les symlinks aux frontières du payload ; valider `runtime`/`app_id`.
2. Consentement utilisateur pour les permissions ; défauts de moindre privilège ; binds custom filtrés et modes stricts ; D-Bus fail-closed ; `--strict` uniforme, rootfs compris.
3. Plan de dépendances immuable et fidèle ; `--repo` appliqué à toute la chaîne.
4. WAL/snapshot durables hors cache ; récupération qui échoue bruyamment ; rollback prouvé avant suppression du snapshot.
5. Jeton GitHub restreint aux hôtes GitHub en HTTPS ; jamais persisté dans une URL de clone.
6. Fraîcheur des index : expiration, séquence monotone, politique de downgrade, révocation.

### P1 — produit utilisable

7. Validation complète du manifest ; comparaison index↔manifest étendue ; index signé seulement après vérification des paquets.
8. Corriger la détection rootfs ; rendre bloquants les échecs de conversion `.deb` et de bundling ELF, ou marquer le paquet comme non garanti avec provenance.
9. Réparer `make check`, rendre le saut de tests visible, étendre la CI (installation `DESTDIR`, non-Debian, ARM64 si possible).
10. Centraliser chemins, journalisation, complétion et intégration desktop ; découper `utils.sh`/`manage.sh` ; aucun effet de bord pour `--help`/`--version`/lecture.

### P2 — différenciation

11. Delta et déduplication mesurés, reprise de téléchargement, canaux et conservation de versions.
12. Provenance de construction/SBOM dans le manifest, séparation code/données/cache, migration et politique de rollback des données.
13. Comparaison publique honnête avec Flatpak/OSTree/Nix/OCI sur les mêmes cas, machines de référence à l’appui.

## Conclusion

Le socle est réel et l’architecture dépôt signé + LPK signé + sandbox + transaction avec snapshot n’est pas un slogan. Ce qui menace ULPM n’est pas un manque de fonctionnalités, mais l’inverse : la surface a grandi plus vite que les frontières de confiance, les tests d’échec et la documentation.

Le chantier le plus rentable n’est pas d’ajouter une commande. C’est de resserrer trois garanties — **permissions consenties, plan fidèle, retour arrière prouvé** — puis de ne promettre publiquement que ce que des tests d’injection d’échec démontrent.
