# Audit de sécurité ULPM — post-P0, avant fusion du lot P1-1

Date : 2026-12-20. Demandé par Rom : « Fais un audit du code stp pour révéler des failles ou non si rien ».

Périmètre : `main` à `d29d5fd` (223 tests annoncés, 8 P0 fermées) et les diffs des PR ouvertes #27 (`6dde291`, issue #16), #28 (`1d7885a`, issue #13) et #29 (`3f534a6`, issue #17), toutes basées sur `d29d5fd`. Audit adversarial par quatre domaines (sandbox/permissions ; confiance index/clés/token ; transactions/plan/manifest ; installateur/ulrm/extraction), synthèse et revérification des constats majeurs par le coordinateur. Aucune issue GitHub créée, rien poussé, dépôt distant inchangé.

**Limite d'exécution, à lire avant le verdict** : le contenu récupéré a déclenché un contrôle de risque d'exécution côté outillage ; l'audit a donc été mené en **lecture statique uniquement**. Aucun code du dépôt n'a été exécuté : ni la suite de tests (le compteur 223 reste celui rapporté par SubQ et la CI, non revérifié localement), ni reproductions dynamiques. Chaque constat est classé « démontré par lecture de code » (chemin complet dans les sources) ou « hypothèse à confirmer » (dépend d'une sémantique d'outil externe ou d'un vecteur préalable). Les reproductions par tests échouants restent à faire par SubQ, selon le protocole habituel, avant correctif.

## Verdict

**Oui, il y a des failles nouvelles — et deux d'entre elles contournent directement des correctifs P0.**

Les lots P0 tiennent sur leurs cas nominaux et testés : copie privée vérifiée avant montage, D-Bus fail-closed, `--strict` uniforme app/rootfs, identité `app_id`/éditeur, plan figé, token scopé dans `stream`, séquence anti-rejeu, WAL hors cache. Mais l'audit adversarial trouve :

1. **La denylist des chemins sensibles ne couvre pas les descendants** : `~/.ssh` est refusé, `~/.ssh/id_ed25519` est accepté. Et les données ULPM elles-mêmes (`~/.local/share/ulpm`, `~/.var/app`) ne sont pas dans la liste : un bind custom en lecture-écriture permet de réécrire l'épinglage d'éditeur et de remplacer un `.lpk` installé. C'est le contournement le plus grave, car il casse par l'intérieur la liaison app_id/éditeur du lot P0-2.
2. **Un dépôt désactivé reste utilisé partout** : `jq '.enabled // true'` vaut `true` quand `enabled` vaut `false`. Désactiver un dépôt compromis ne change rien à la résolution, à l'update ni à l'upgrade. Un geste de sécurité explicite est annulé en silence.
3. **ULRM décide « déjà signé » par grep sur la sortie d'`inspect`**, qui imprime le manifest : un paquet non signé dont la `description` contient « Signature status: valid » n'est pas signé par la clé du dépôt, et un paquet signé par une clé non fiable passe aussi. L'index signé atteste alors un paquet que les clients stricts rejetteront.
4. **`self-update` installe un tarball non signé depuis un dépôt arbitraire** (`ULPM_GITHUB_REPO` ou argument), accepte un downgrade, et n'avertit qu'après application.
5. **Les révocations sont globales et non scopées à l'émetteur** : n'importe quel dépôt ajouté peut révoquer définitivement la clé ou les versions d'un autre éditeur, sans dé-révocation possible.

Aucune faille critique d'exécution de code non signé en configuration par défaut n'a été trouvée : la signature avant mutation, l'épinglage et le sandbox de base tiennent. Les failles sont des contournements de politique (denylist, disable, révocation, consentement), des fuites locales et des dénis de service permanents — exactement la classe que les tests nominaux ne voient pas.

**Recommandation de fusion : fusionner #27 → #28 → #29, avec réserves.** Aucune des trois PR n'introduit de faille grave nouvelle ; #28 et #29 renforcent nettement. Trois petits correctifs, directement sur la promesse de chaque PR, mériteraient d'être amendés avant fusion ou traités en lot « P1-1bis » immédiat : champs requis + `has("launch.session_cmd")` mort dans #28 ; échec de lecture de `confirm()` valant « oui » et `XDG_BIN_HOME` non validé en désinstallation dans #29. En revanche, les constats 1 et 2 ci-dessus (préexistants dans `main`, non aggravés par les PR) devraient former un **lot P0-bis prioritaire avant #14/#15 et avant toute distribution à des tiers**.

## Tableau des failles nouvelles

Sévérité = impact × accessibilité (qui contrôle l'entrée). « Démontré » = démontré par lecture de code.

| # | Sévérité | Faille | Où | Statut |
|---|---|---|---|---|
| A1 | **Élevée** | Denylist : descendants des chemins sensibles acceptés ; données ULPM/`~/.var/app` absentes de la liste ; alias `/var/run` → runtime dir complet ; custom `/etc`, `/usr`, `/tmp` RW | `main/lib/permissions.sh:157-205`, `sandbox.sh:1410-1433,1635-1649` | Démontré |
| A2 | **Élevée** | Dépôt désactivé toujours utilisé (`.enabled // true`) | `main/lib/repo.sh:533,691,912`, `deps.sh:273` | Démontré |
| A3 | **Élevée** | ULRM « déjà signé » par grep sur sortie contenant le manifest ; clé non fiable acceptée | `main/bin/ulrm:80`, `lib/pack.sh:773-787` | Démontré |
| A4 | **Élevée conditionnelle** | `self-update` : dépôt arbitraire, aucune signature, downgrade accepté, avertissement après coup, symlinks d'archive non rejetés, rollback `rm -rf` sans garde | `main/lib/utils.sh:914-1035` | Démontré (écriture via symlink tar : hypothèse) |
| A5 | Moyenne-haute | Révocations globales non scopées à l'émetteur, permanentes, sans dé-révocation | `main/lib/repo.sh:204-222` | Démontré |
| B1 | Moyenne-haute | Collision de nom en install direct : remplacement d'app par autre éditeur sans contrôle d'épinglage (la transaction refuse, pas `install <fichier>`) | `main/lib/manage.sh:~733,772,99` | Démontré |
| B2 | Moyenne-haute | Révocation contournable par alias d'arch (`amd64` vs `x86_64`) et transformation de version (`:`/`~` supprimés) | `main/lib/permissions.sh:238-241`, `manage.sh:753` | Démontré |
| B3 | Moyenne | Consentement incomplet : règles D-Bus `own` et règles par défaut invisibles, empreinte éditeur non affichée, injection terminal via `talk`/chemins custom (ESC non filtré avant affichage) | `main/lib/permissions.sh:15-121,298-332`, `sandbox.sh:239-263` | Démontré |
| B4 | Moyenne | `/recalbox/share` bindé RW sans permission, y compris `--strict` (rootfs : share/roms/saves/bios/system) | `main/lib/sandbox.sh:744-752,1529` | Démontré |
| B5 | Moyenne | `base_url` d'index non validé et relu dans le cache sans revérification : contournement `--allow-http`, SSRF GET (`file://`, LAN) | `main/lib/repo.sh:16-26,271,708` | Démontré |
| B6 | Moyenne | Fraîcheur contournable : `generated:"now"`, `expires:"+100 years"` acceptés par `date -d`, plafond d'âge désactivé par `expires` lointain | `main/lib/repo.sh:126-168,269-270,406` | Démontré |
| B7 | Moyenne | Confusion de dépendances entre dépôts : version la plus haute tous dépôts confondus ; `--repo` seulement sur la première racine | `main/lib/deps.sh:266-310,440,455-458` | Démontré |
| B8 | Moyenne | PR #28 : aucun champ manifest requis (`{}`, `id:""` valides — régression pack vs main), `has("launch.session_cmd")` mort, second mode non validé, dépendances objet non typées, bornes absentes | `pr28/lib/manifest.sh:19-44,118,120,155,204` | Démontré |
| B9 | Moyenne | WAL : snapshot non fsyncé avant journal ; la vérification post-rollback peut valider une copie tronquée après coupure de courant | `main/lib/transaction.sh:469,484,655,741,819` | Démontré |
| B10 | Moyenne | Récupération contournable : install/remove direct après crash mute l'état, puis le rollback annule silencieusement l'intervention ; `abandon` sans verrou | `main/lib/transaction.sh:308,344,411` | Démontré |
| B11 | Moyenne | Extraction tar Python sans limites ni contrôle de symlinks (bombe = DoS RAM/disque) ; fallbacks `tar`/`unzip` plus faibles ; `unsquashfs`/manifest/icône sans plafond | `main/lib/pack.sh:233,253,261-268,302-331,759`, `manage.sh:495,826` | Démontré (sémantique tar/unzip : hypothèse) |
| B12 | Moyenne | PR #29 : `confirm()` — échec de lecture (EOF, pas de terminal de contrôle) retombe sur le défaut « oui » pour sudo/desktop | `pr29/install.sh:99-115` | Démontré (préexistant, #29 corrige le cas nominal) |
| B13 | Moyenne | PR #29 : confusion de source installateur — mode pipe = arbre local du `$PWD`, `--ref` ignoré si arbre local, symlink du script non résolu | `pr29/install.sh:18-23,670-705` | Démontré (améliore main, reste incomplet) |
| B14 | Moyenne | Injection shell via `BIN_DIR` (`$(…)`, `"`, `;` non bloqués) écrit dans `.bashrc`/fish/`.desktop` | `pr29/install.sh:596-604,819,833,1025` | Démontré |
| B15 | Moyenne | Désinstallation : `XDG_BIN_HOME=/usr/bin` supprime `/usr/bin/ulpm` — rouvre la porte que #29 ferme ; `lib_dirs` via symlink traversé par `rm -rf` | `pr29/install.sh:311,319-327` | Démontré (préexistant dans main) |
| B16 | Moyenne | Chemin APT : clé GPG téléchargée sans empreinte épinglée (confiance root TOFU), `--apt` sans confirmation | `main/install.sh:139-165,233` | Démontré — plus grave que le résidu connu |
| B17 | Moyenne | ULRM `publish` sans re-vérification, placeholders actifs, injections d'options rsync/git via config, `KEY_NAME` traversée, `add` manquant = retour 0 | `main/bin/ulrm:17-27,54,74,101,117-197` | Démontré |
| B18 | Moyenne | Blanchiment de confiance : AppImage/.deb téléchargés sans checksum puis signés par la clé par défaut auto-approuvée, origine non marquée | `main/lib/manage.sh:1462`, `deb.sh:321-330`, `pack.sh:411-412` | Démontré |
| C1 | Faible-moyenne | `--strict` partage encore l'IPC hôte si `DISPLAY` présent ; `gui:true` = tous les sockets X11 + `XAUTHORITY` (documenté, mais prompt muet) | `main/lib/sandbox.sh:326-338,675-677,1436-1438` | Démontré |
| C2 | Faible-moyenne | Incohérences rootfs : GPU sans `devices.dri`, home/custom/devices ignorés, bascule rootfs par structure non annoncée au consentement | `main/lib/sandbox.sh:462-489,558-566,610-619,718-782` | Démontré |
| C3 | Faible-moyenne | Écritures hôte suivant des symlinks plantés dans les données d'app (provisioning Firefox déclenché par motif dans app_id/exec ; `~/.var/app/<id>` non vérifié) | `main/lib/sandbox.sh:68-82,582-587,1125-1150,1228-1255` | Mécanisme démontré, impact borné |
| C4 | Faible-moyenne | Token GitHub en argv curl (`fetch_github_api`, self-update) et `ulpm token [PAT]`, contrairement à la doc | `main/lib/utils.sh:664-676,756,965` | Démontré |
| C5 | Faible-moyenne | Redirections HTTPS→HTTP acceptées partout sauf `stream` (pas de `--proto-redir`) | `repo.sh:71`, `manage.sh:677,1462`, `deb.sh:327`, `utils.sh:968`, `install.sh:146,704-728` | Hypothèse sémantique curl |
| C6 | Faible-moyenne | Adoption legacy en impasse : l'index adopté échoue ensuite à toute vérification | `main/lib/repo.sh:180-184,769-773` | Démontré |
| C7 | Faible-moyenne | Séquence sans borne (2^53/2^63), mutations de dépôt sans verrou (course update/remove) | `main/lib/repo.sh:190-196,270,772` | Absence de verrou démontrée, débordement hypothèse |
| C8 | Faible-moyenne | Environnement `ULPM_*` : `ULPM_LIB_DIR` sourcé avant tout dispatch, chemins relatifs acceptés, `PATH` préfixé par `~/.local/bin`, `ULPM_CONFIG_FILE` chmod/réécriture | `pr29/bin/ulpm:43-63,95-108`, `main/lib/utils.sh:91-92,140-187,687` | Démontré, portée = contrôle de l'environnement |
| C9 | Faible-moyenne | Écritures install direct suivant symlinks (icône, `.desktop`), icône extraite avant les refus, sans plafond | `main/lib/manage.sh:184,830` | Démontré |
| C10 | Faible-moyenne | Snapshots orphelins avant WAL jamais purgés ; lockfile symlink tronqué ; nom de snapshot prédictible | `main/lib/transaction.sh:425,511`, `utils.sh:585` | Démontré / hypothèse locale |
| C11 | Faible-moyenne | Résolution : récursion non bornée, revérification d'index par candidat (quadratique), unicité `(id,arch)` interdisant deux versions, alias `noarch` insélectionnables | `main/lib/deps.sh:274-282,374`, `repo.sh:280` | Démontré |
| C12 | Faible-moyenne | Bundling ELF : loader hôte invoqué sur chaque binaire du payload (`--list`), IFUNC/RUNPATH — mécanisme précis du résidu #14 | `main/lib/pack.sh:102,108,121` | **Hypothèse à confirmer** par test contrôlé |
| D1 | Faible | Divers : consentement `unknown` réutilisable ; runtime partagé sans intégrité au run ; env whitelist trop large (`XAUTHORITY`, `PULSE_SERVER`…) ; D-Bus lu depuis `effective_json` ; `--strict --gaming` perd le strict ; branche morte `_ulpm_check_signature` ; révocation fail-open si store corrompu, rollback sans contrôle de révocation ; `repo remove` supprime aussi une clé approuvée manuellement ; séparation de domaine contredite par fallback legacy ; clés privées sans contrôle de mode ; cache API périmé sans limite ; aucun plafond de taille de téléchargement ; `repo verify` inconnu retourne 0 ; PR #27 : pas de `permissions:` CI, credentials checkout persistés, `make check` sans ShellCheck silencieux ; PR #29 : commandes lecture seule oubliées (`ls`, `inspect`, `search`…) et `permissions grant` classée lecture seule | voir détail par domaine | Démontrés sauf mention |

## Détail des failles majeures

### A1 — Denylist contournée par les descendants (élevée, démontré)

`lib/permissions.sh:179-191` promet « is, contains **or is contained in** » mais ne teste que l'égalité et l'ancêtre :

```bash
if [[ "$real" == "$real_s" || "$real_s" == "$real"/* ]]; then return 0; fi
```

Il manque `"$real" == "$real_s"/*`. Les tests ne couvrent que le répertoire exact et un symlink vers lui (`tests/run.sh:369-386`). Scénarios, paquet hostile signé par un tiers — le chemin custom est affiché au consentement, ce qui borne la gravité, mais la denylist est précisément censée refuser *malgré* le consentement (`docs/permissions.md:157`) :

- `custom = [{path:"/home/user/.ssh/id_ed25519", mode:"read"}]` passe et est bindé en lecture. Idem `~/.gnupg/private-keys-v1.d/…`, `~/.aws/credentials`, profils navigateur.
- Les données ULPM sont absentes de la liste (`permissions.sh:157-176`) : `~/.local/share/ulpm` (installed.db, `.lpk`, runtimes), `~/.var/app` (données des autres apps), keyrings, `~/.password-store`, `~/.docker`, `~/.config/gcloud`. Un custom RW d'apparence anodine sur `~/.local/share/ulpm` permet de réécrire le pin éditeur et de remplacer un paquet installé : exécution au prochain lancement sous l'identité de la victime.
- Alias de destination : `_ulpm_valid_bind_dest` (`utils.sh:217-230`) ne bloque que `/proc|/sys|/dev|/run` littéraux. `path:"/var/run/user/1000"` expose tout le runtime dir (D-Bus, Wayland, ssh-agent, gpg-agent) en RW, contournant le proxy D-Bus filtré. Même famille : `/tmp`, `/etc`, `/usr`, `/var` en RW, home d'un autre utilisateur.
- Downloads : la même fonction valide `XDG_DOWNLOAD_DIR` ; un descendant de `~/.ssh` ou `~/.local/share/ulpm` est accepté et bindé RW si consenti, alors que le prompt n'affiche que « downloads: read-write ».

Correctif minimal : ajouter le test descendant ; étendre la liste aux répertoires d'état ULPM effectifs, `~/.var/app`, keyrings, password-store, gcloud, docker ; refuser toute source résolue sous `/proc /sys /dev /run` ; restreindre les destinations custom (refuser préfixes système) ou allowlist de préfixes utilisateur. Tests de variantes obligatoires : descendant direct, descendant profond, alias `/var/run`, données ULPM.

### A2 — Dépôt désactivé toujours utilisé (élevée, démontré)

`repo.sh:533,691,912` et `deps.sh:273` lisent l'état par `jq -r '.enabled // true'`. En jq, `false // true` vaut `true` : le `disable` (qui écrit bien `enabled:false`) est sans effet sur l'affichage, l'update d'index, la sélection de candidats et l'upgrade. Scénario : Rom désactive un dépôt compromis, la transaction suivante continue d'y puiser, signature d'index valide à l'appui. Correctif : `jq -r 'if .enabled == false then false else true end'` aux quatre occurrences, avec test de reproduction (dépôt désactivé fournissant la version la plus haute).

### A3 — ULRM « déjà signé » par grep (élevée, démontré)

`bin/ulrm:80` : `ulpm inspect "$dest" | grep -qiE 'Signature status: (valid|signature valid)'`, alors que `cmd_inspect` (`lib/pack.sh:773-787`) imprime le manifest complet après le statut. Un paquet non signé dont la `description` contient « Signature status: valid » n'est pas signé par la clé du dépôt ; un paquet signé par une clé non fiable produit « signature valid, publisher key not trusted », qui matche aussi. L'index signé du dépôt atteste ensuite un paquet que les clients stricts rejetteront. Correctif : code de retour structuré (0 = valide *et* fiable) au lieu d'un grep sur une sortie contenant des données du paquet. À noter : PR #28 corrige le pendant côté `repo index` (refus des LPK sans signature valide et approuvée, `pr28/lib/repo.sh:357-362`), mais pas `ulrm add`.

### A4 — `self-update` non signé, dépôt arbitraire (élevée conditionnelle, démontré)

`lib/utils.sh:914-1035` : cible depuis l'argument ou `ULPM_GITHUB_REPO`, aucun dépôt officiel épinglé, tarball de la « latest release » extrait et copié sur `ULPM_LIB_DIR`/`bin/ulpm` sans signature ni checksum, avertissement émis après application (l.1035). Downgrade accepté (seul test d'égalité de tag, l.945). Symlinks d'archive non rejetés (traversées et nœuds spéciaux rejetés l.976-991, pas les liens) : un `lib` symlinké est suivi par les tests et `cp -a` ; l'écriture pendant extraction via symlink de répertoire dépend de GNU tar (hypothèse). Rollback `rm -rf -- "$ULPM_LIB_DIR"` sans garde (l.1027). Scénario : wrapper ou environnement hérité avec `ULPM_GITHUB_REPO=attaquant/x`, ou utilisateur convaincu de lancer `ulpm self-update attaquant/x` → remplacement persistant du moteur, signé par personne. Correctif : dépôt par défaut épinglé, refus si différent sans confirmation explicite, signature/checksum avant extraction, version strictement supérieure, rejet symlink/hardlink, garde avant `rm -rf`.

### A5 — Révocations globales non scopées (moyenne-haute, démontré)

`lib/repo.sh:204-222` fusionne les révocations de n'importe quel index signé dans un store monotone global, sans lier l'entrée au dépôt ni à la clé émettrice, sans annulation. Un petit dépôt tiers (ou sa clé compromise) peut révoquer l'empreinte de l'éditeur principal ou une version précise d'une autre app : installations et exécutions refusées, `repo remove` ne purge pas, aucune commande de dé-révocation — blocage permanent sauf édition manuelle de `revoked.json`. Plus grave que le résidu connu « store local » : le problème est l'autorité globale, pas le stockage. Correctif : scoper chaque révocation à l'empreinte émettrice et ne l'appliquer qu'aux paquets de cet émetteur ; commande d'inspection/annulation locale explicite.

### Autres constats, en bref

- **B1 collision de nom** : l'épinglage n'est vérifié que si l'id existe ; un id différent de même `name` écrase `apps/<name>/<name>.lpk` et l'entrée DB, le `.desktop` de la victime pointe sur le nouveau contenu. La transaction refuse ce cas, pas l'install direct. Atténuant : clé de confiance requise par défaut.
- **B2 révocation par alias** : comparaison d'arch en chaîne exacte sans normalisation, version transformée (`:`/`~` supprimés) avant contrôle en install direct.
- **B3 consentement** : `own` invisible (wildcard terminal autorisé, ex. `org.freedesktop.secrets.*`), règles par défaut non montrées, éditeur non affiché, injection terminal par ESC dans `talk`/chemins avant validation ; PR #28 imprime aussi les noms de champs inconnus bruts.
- **B4 Recalbox** : bind RW inconditionnel, strict compris, contraire à la doc ; impact borné aux hôtes où le chemin existe.
- **B5/B6 index** : `base_url` non validé relu sans revérification (contournement `--allow-http`, SSRF GET bornée par SHA+signature) ; dates relatives acceptées par `date -d` rendant la fraîcheur rejouable indéfiniment si un tel index a été signé une fois.
- **B7 dépôts** : candidat = version la plus haute tous dépôts confondus, `--repo` première racine seulement ; un dépôt ajouté pour une app peut fournir ses dépendances, signé par sa clé déjà approuvée globalement.
- **B8 PR #28** : validateur sans champ requis (`{}` valide, régression pack), `has("launch.session_cmd")` clé littérale jamais vraie, second mode non validé, dépendances objet non typées (`{"id":true}` passe), `description`/`exec` sans bornes ni contrôle ESC, manifest lu sans plafond mémoire. Le progrès reste réel : champs inconnus refusés partout, lecture unique, recoupement nom/arch en transaction.
- **B9/B10 transactions** : snapshot non fsyncé (preuve de restauration possiblement fausse après coupure), mutation directe après crash annulée silencieusement par un rollback ultérieur, `abandon` sans verrou.
- **B11 extraction** : tar Python sans limites ni contrôle de symlinks, contrairement au zip bien durci ; fallbacks plus faibles ; manifest/icône/AppImage sans plafond (DoS dès `inspect`).
- **B12-B15 installateur** : `confirm()` EOF = oui par défaut ; source locale du `$PWD` en mode pipe et `--ref` ignoré ; injection `BIN_DIR` dans les fichiers de démarrage ; `XDG_BIN_HOME` non validé rouvre la suppression `/usr/bin` en désinstallation. Plusieurs points préexistent dans `main` ; #29 améliore le nominal sans fermer les variantes.
- **B16/B17/B18** : clé APT TOFU sans empreinte et `--apt` sans confirmation (confiance root durable, plus grave que le résidu « téléchargements non vérifiés ») ; `ulrm publish` sans re-vérification avec placeholders actifs et injections d'options ; AppImage/.deb blanchis par signature de la clé par défaut sans marquage d'origine.
- **C12 bundling ELF** : le loader hôte est invoqué sur chaque binaire du payload ; si `--list` déclenche les initialiseurs IFUNC sur ce système, packer un arbre non fiable exécute son code hors sandbox. **Hypothèse à confirmer par test contrôlé** — c'est le mécanisme précis du résidu #14, à trancher avant de le classer.

## Résidus connus, séparés (non re-signalés comme découvertes)

CI ARM64/non-Debian et actions non épinglées (#16) ; ordre des versions non unifié et `dependencies`/`runtime`/`type` non transportés dans le plan (#13 — noter que le `type` ajouté à l'index par #28 est perdu dans l'émission du plan, `deps.sh:465`) ; vérification des téléchargements `install.sh` et layouts non unifiés (#17, mais voir B16 plus grave) ; packaging/rootfs #14 (mais voir C12) ; conversion `.deb` #15 ; doc/duplication #18 ; atomicité non stricte documentée (mais voir B9) ; fraîcheur dépendante de l'horloge et store de révocations local (mais voir A5/B6) ; snapshots d'historique volumineux.

## Ce qui est solide

- **Sandbox** : copie privée 0700/0600 vérifiée puis montée (TOCTOU source fermé), `root`/manifest symlink refusés et contenus, entrypoints résolus dans le payload, identité/éphémère corrects, consentement lié à app_id + éditeur + hash exact, modes inconnus rejetés, D-Bus fail-closed, strict uniforme, base bwrap saine (`--clearenv`, `--cap-drop ALL`, `--die-with-parent`, `/proc` frais, payload RO, arguments en tableaux).
- **Confiance** : signature d'index vérifiée avant schéma/fraîcheur/séquence, clé épinglée par octets et empreinte, séquence égale à contenu différent rejetée, publication par génération avec récupération de crash, SHA-256 + signature + recoupement manifest avant mutation, crypto Ed25519 stricte par défaut, token `stream` exemplaire (hôtes HTTPS GitHub, auth recalculée par redirection, config curl 0600), `ulrm` token hors argv/`.git/config`.
- **Transactions/plan** : WAL hors cache, journal conservé tant que restauration et vérification n'ont pas réussi, rollback idempotent, restauration complète (db y compris absence initiale, historique, icônes, lanceurs, consentements, pin), plan figé, downgrade refusé y compris via dépendance, cycles détectés.
- **PR #28** : validation autoritative, champs inconnus refusés à tous les niveaux, lecture unique réutilisée, recoupement nom/arch, `repo index` exige une signature de confiance.
- **PR #29** : lectures sans état (nominal), suppression `/usr/bin` et `LIB_DIR` hérité en désinstallation (nominal), refus non-interactif sans `-y` (nominal), arbre localisé par le script.
- **PR #27** : `make check` exercé en CI, skips explicites comptés, `ULPM_REQUIRE_ALL_TESTS=1` transforme les skips en échecs, aucune injection `${{ }}` dans le workflow.
- **Extraction zip** : limites fichiers/octets, rejet symlinks/spéciaux, strip setuid, `O_EXCL`. Aucun `eval` dans le code ; `jq --arg`, `printf '%s'` corrects ; `mktemp` partout.

## Couverture et limites

Lus intégralement ou quasi : `lib/sandbox.sh`, `lib/permissions.sh`, `lib/run.sh`, `lib/repo.sh`, `lib/crypto.sh`, `lib/stream.sh`, `lib/transaction.sh`, `lib/deps.sh`, `lib/manage.sh`, `lib/pack.sh`, `lib/deb.sh`, `bin/ulrm`, `pr29/install.sh`, `pr29/bin/ulpm`, `pr28/lib/manifest.sh`, diffs complets des trois PR, `Makefile`/CI #27, docs sécurité/permissions en sections ciblées. Partiels : `lib/utils.sh` (init, token, self-update, doctor, verrou), `bin/ulpm`, tests en grep ciblé seulement.

Limites : **aucune exécution** (contrôle de risque d'outillage, voir en tête) — suite de tests non relancée, reproductions non effectuées, sémantiques externes (bwrap ordre de montage, GNU tar/unzip, loader glibc, curl redirections, `date -d`, débordement bash, `hidepid`) classées hypothèses quand elles portent un constat. Non couverts en profondeur : contenu des tests, documentation au-delà des promesses de sécurité citées, comportement sur matériel réel (Recalbox, X11 multi-seat, sockets présents).

## Recommandation

1. **Fusionner #27 → #28 → #29 dans l'ordre, avec réserves** (compteurs attendus 225 → 248 → 256). Aucune PR n'aggrave l'existant ; #28/#29 renforcent. Idéalement, amender avant fusion les trois correctifs sur-promesse, petits et localisés : #28 champs requis + `has()` ; #29 `confirm()` sur échec de lecture + validation `XDG_BIN_HOME`. Sinon, lot « P1-1bis » immédiat après fusion, avant #14/#15. Ne pas fermer #16/#13/#17 en bloc (résidus documentés + B8/B12-B15 à commenter dans les issues).
2. **Lot P0-bis prioritaire, avant distribution à des tiers** : A1 (denylist descendants + données ULPM + alias), A2 (dépôt désactivé), A3 (ulrm grep), A5 (révocations scopées), B1/B2 (collision de nom, révocation par alias). Une PR par faille, reproduction/test échouant avant correctif, variantes incluses — les tests actuels ne couvrent que les cas nominaux, c'est précisément ce qui a laissé passer A1/A2.
3. **À trancher par test contrôlé** : C12 (loader ELF) ; si confirmé, il devient élevé et #14 change de nature.
4. `self-update` (A4) et chemin APT (B16) : durcir ou documenter comme non vérifiés avant de les recommander ; ne pas survendre.
