SubQ, lot ULPM « reprises », issues #60, #61 et #62 issues du triage des brouillons #3 et #4.

Contexte : le lot « résidus » et son suivi doc #63 sont clôturés. Ce lot démarre depuis main à ec2846e, 424 tests, 0 échec, 0 sauté, CI verte sur les trois jambes (ubuntu-amd64, ubuntu-arm64, archlinux non-Debian) ; confirme ce point de départ et ne perds aucun test en route. #36 reste hors périmètre, en attente de la nouvelle clé APT de Rom. Les brouillons #3 et #4 ne sont ni fusionnés ni repris tels quels : chaque pièce est réécrite sur main actuel, sous les règles de durcissement en vigueur. À la clôture du lot, les brouillons seront fermés avec référence aux PR qui les remplacent.

Une PR par issue, dans cet ordre : #62, #61, #60. Le bug d'abord, parce qu'il est petit et confirmé ; le rootfs ensuite ; le plan transitif en dernier, parce que c'est le plus gros morceau.

1. #62 — L'application reçoit un -- littéral (lib/run.sh)
Bug confirmé dans main actuel par le triage : lib/run.sh passe encore -- entre la cible et les arguments d'application, lpk_run_isolated ne le consomme pas après la cible.
- Reproduction d'abord : application fixture lancée avec arguments, montrant le -- littéral reçu aujourd'hui.
- Correctif : les arguments d'application sont transmis exactement comme donnés, avec et sans séparateur -- explicite sur la ligne de commande ; aucun argument avalé, aucun argument ajouté.
- Tests : unitaire ciblé sur le parsing, bout en bout en mode app et en mode rootfs, arguments commençant par un tiret, argument -- voulu par l'utilisateur après le séparateur.

2. #61 — Mountpoints rootfs et ordre bwrap (lib/pack.sh, lib/run.sh, lib/sandbox.sh)
Manques du triage : préparation des mountpoints perdue, ordre des opérations bwrap, politique type.
- _pack_prepare_rootfs_mountpoints réécrit sur le pipeline actuel : création de /proc, /sys, /dev, /tmp, /run, /var, /var/tmp, /home, /media, /mnt dans le payload rootfs avant scellement SquashFS, après extraction et détection rootfs, avant normalisation des permissions et provenance. Aucun stub de scellement dans les tests : le pipeline réel de bout en bout.
- Ordre bwrap dans lpk_run_rootfs : --ro-bind rootfs / avant --proc, --dev, --tmpfs ; test prouvant l'ordre effectif des opérations, pas seulement la présence des options.
- Politique type, décision à appliquer : le type déclaré dans le manifest signé fait foi. Un paquet déclaré type: app dont la structure ressemble à un rootfs n'est pas reclassé en silence : refus explicite nommant le conflit, ou exécution strictement en mode app selon le type déclaré — choisis le refus si le mode app ne peut pas contenir la structure en sécurité, et documente la règle. L'inverse vaut aussi : type: rootfs sans structure rootfs refusé. Le consentement porte sur ce qui s'exécute réellement.
- Consentement : les mountpoints sont internes au payload ; les binds hôte correspondants restent soumis aux permissions (#37). Aucun bind inconditionnel réintroduit.
- Le test FUSE offline du brouillon peut revenir comme test manuel opt-in documenté, pas comme test CI par défaut ; sur les trois jambes CI, aucun skip silencieux.

3. #60 — Plan APT transitif borné (lib/deb.sh)
Manque du triage : résolution transitive réelle absente, _deb_download_direct_lib_deps ne prend que les dépendances directes lib*.
- Résolution transitive via simulation APT bornée : plan explicite listant chaque paquet, version exacte et architecture, avant tout téléchargement ; bornes sur le nombre de paquets et la taille totale, dépassement = refus nommé.
- Modèle de statut hôte explicite : ce que l'hôte fournit déjà est nommé dans le plan et la provenance, pas supposé ; le paquet produit déclare ses hypothèses sur l'hôte.
- Échec dur sur architecture incompatible : plus d'avertissement suivi d'une continuation.
- Provenance de chaque .deb téléchargé : origine, version exacte, hash, enregistrés dans la provenance de conversion existante.
- Interdits repris du triage : aucune suppression d'époque, aucun contournement du contrat de provenance obligatoire de cmd_pack, extraction uniquement par la politique bornée de #40.
- Tests portables, ou explicitement Debian-only déclarés et comptés comme tels sur la jambe Arch ; ULPM_REQUIRE_ALL_TESTS=1 reste actif, un skip non déclaré est un échec.
- Limitation qui reste vraie et doit rester écrite : les dépendances Debian sont téléchargées et provenancées, pas traduites en IDs de dépendances ULPM dans le manifest. La traduction reste un sujet distinct.

Contraintes générales, mêmes règles que les lots précédents :
- Reproduction ou test échouant avant chaque correctif, variantes incluses ; fail-closed partout.
- Compteur exact après chaque PR depuis la base 424, 0 échec, 0 sauté, ou écart expliqué, sur les trois jambes CI. Aucun test ne disparaît.
- Documentation mise à jour dans la même PR, sans survendre ; limitations restantes écrites honnêtement.
- Aucune fusion sans ma validation. Pour chaque PR : problème reproduit, correctif, décisions prises, compatibilité/migration, tests réels et résultats, limitations restantes.
- Après validation, fusions une par une dans l'ordre, mise à jour de la branche suivante sur le nouveau main, CI verte sur les trois jambes et retest de main après chaque fusion ; fermeture de chaque issue seulement si ses critères sont couverts par les tests. À la fin du lot, fermeture des brouillons #3 et #4 avec référence aux PR de remplacement, seulement si chaque pièce du triage est couverte ou explicitement abandonnée avec justification.

Objectif du lot : récupérer les deux fonctions réelles perdues de novembre — rootfs montable et dépendances transitives — réécrites sous les garanties actuelles, et fermer le dernier bug confirmé. Après ce lot, il ne restera d'ouvert que #36, qui attend une clé.
