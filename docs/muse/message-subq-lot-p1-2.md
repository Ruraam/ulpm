SubQ, lot P1-2 ULPM « confiance complète », issues #36 à #41 issues de l'audit adversarial post-P0 du 2026-12-20.

Contexte : le lot P0-bis est clôturé et fusionné (PR #43 à #48, issues #30 à #35 fermées). Ce lot démarre depuis main à d0c7a68, 317 tests, 0 échec, 0 sauté, CI verte ; confirme ce point de départ dans ton premier rapport et ne perds aucun test en route. L'audit était statique : chaque constat doit d'abord être reproduit par un test qui échoue sur le code actuel, variantes incluses. Si une reproduction échoue à confirmer un constat, arrête-toi sur ce point et rapporte-le au lieu de corriger à l'aveugle.

Une PR par issue, dans cet ordre : #38, #37, #40, #39, #36, #41. L'ordre suit les frontières de confiance : d'abord ce qu'on accepte (index), puis ce qu'on montre (consentement), puis ce qu'on extrait, puis ce qu'on récupère, puis comment on s'installe et publie.

1. #38 — Index : base_url, dates, candidats par dépôt (lib/repo.sh, lib/deps.sh)
base_url non validé et relu dans le cache sans revérification (contournement --allow-http, SSRF GET bornée) ; dates relatives acceptées par date -d (generated:"now", expires:"+100 years") rendant la fraîcheur rejouable ; candidat = version la plus haute tous dépôts confondus et --repo première racine seulement. Décisions à appliquer : base_url validé contre la politique de transport du dépôt à chaque lecture, cache compris ; dates absolues strictes avec fenêtre de validité maximale dure ; --repo contraint toute la chaîne de dépendances ; politique de sélection des candidats par dépôt explicite, documentée et testée — un dépôt ajouté pour une application ne doit pas fournir ses dépendances en silence.

2. #37 — Consentement exhaustif, aucun bind inconditionnel (lib/permissions.sh, lib/sandbox.sh)
Règles D-Bus own et règles par défaut invisibles au prompt, empreinte éditeur non affichée, injection terminal par ESC dans les chaînes contrôlées par le paquet, /recalbox/share bindé RW sans permission y compris --strict, IPC X11 partagée en strict alors que le prompt reste muet, incohérences rootfs non annoncées. Décisions à appliquer : toute capacité accordée est affichée avant consentement, éditeur compris ; aucun bind sans permission correspondante ; chaînes du paquet rendues inertes à l'affichage ; comportement --strict conforme à sa documentation, ou documentation corrigée avec le risque résiduel écrit.

3. #40 — Extraction bornée partout (lib/pack.sh, lib/manage.sh)
Le chemin zip est bien durci ; le tar Python et les fallbacks ne le sont pas : extraction sans limites, symlinks non contrôlés, manifest/icône/AppImage sans plafond, DoS dès inspect. Décisions à appliquer : une seule politique d'extraction partagée (limites fichiers/octets, règles de liens, nœuds spéciaux) sur tous les chemins, fallbacks compris, aucun chemin plus faible ; plafonds explicites et documentés, assez larges pour les paquets légitimes ; tests de bombe d'archive, liens et manifest/icône surdimensionnés refusés avec ressources bornées.

4. #39 — Durabilité WAL et récupération (lib/transaction.sh)
Snapshot non fsyncé avant journalisation : la vérification post-rollback peut valider une copie tronquée après coupure de courant. Mutation directe après crash annulée silencieusement par un rollback ultérieur. abandon sans verrou. Décisions à appliquer : données et entrées de répertoire du snapshot fsyncées avant que le journal ne le référence, échecs de sync rapportés jamais masqués ; install/remove direct refusé avec message clair pendant une récupération en attente ; abandon sérialisé par le verrou ; documentation des fenêtres de crash couvertes et non couvertes.

5. #36 — Chemin APT : empreinte épinglée, confirmation (install.sh)
Clé GPG téléchargée sans empreinte épinglée (confiance root TOFU), --apt sans confirmation. Décisions à appliquer : empreinte attendue épinglée dans l'installateur et montrée à l'utilisateur, clé différente refusée avant toute confiance, procédure de rotation documentée ; --apt exige une confirmation explicite nommant ce qui sera approuvé, usage non interactif seulement par opt-in explicite. Si l'empreinte officielle ne peut pas être établie depuis une source fiable, arrête-toi et rapporte-le au lieu d'épingler une valeur devinée.

6. #41 — ulrm publish re-vérifié, provenance des conversions (bin/ulrm, lib/manage.sh, lib/deb.sh, lib/pack.sh)
publish sans re-vérification, placeholders actifs, injections d'options via config, KEY_NAME en traversée, add manquant = retour 0. AppImage/.deb téléchargés sans checksum puis signés par la clé par défaut sans marquage d'origine : blanchiment de confiance. Décisions à appliquer : publish re-vérifie chaque paquet et l'index livré, fail-closed, refuse placeholders et options injectées ; le manifest d'un paquet converti enregistre URL d'origine, hash amont et provenance de conversion ; un paquet converti est visiblement distinguable d'un paquet signé première partie à l'inspect, à l'installation et au consentement.

Contraintes générales, mêmes règles que les lots précédents :
- Aucune autre issue traitée dans ce lot : pas de #14, #15, #18, pas de résidus #13/#16/#17, pas de refactor général.
- Reproduction ou test échouant avant chaque correctif, variantes incluses ; fail-closed partout.
- Compteur exact après chaque PR depuis la base 317, 0 échec, 0 sauté, ou écart expliqué. Aucun test ne disparaît.
- Documentation mise à jour dans la même PR, sans survendre ; limitations restantes écrites honnêtement.
- Aucune fusion sans ma validation. Pour chaque PR : problème reproduit, correctif, décisions prises, compatibilité/migration, tests réels et résultats, limitations restantes.
- Après validation, fusions une par une dans l'ordre, mise à jour de la branche suivante sur le nouveau main, CI verte sur le nouveau commit et retest de main après chaque fusion ; fermeture de chaque issue seulement si ses critères sont couverts par les tests, sinon commentaire exact de ce qui reste.

Objectif du lot : après les contournements de politique fermés par le P0-bis, fermer les zones grises de confiance — ce qu'on accepte, ce qu'on montre, ce qu'on extrait, ce qu'on récupère, comment on s'installe et publie — pour qu'ULPM puisse dire, preuves à l'appui : rien n'entre, rien n'est accordé et rien n'est publié sans vérification explicite et traçable.
