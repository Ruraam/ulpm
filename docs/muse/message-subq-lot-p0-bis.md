SubQ, lot P0-bis ULPM « contournements de politique », issu de l'audit adversarial post-P0 du 2026-12-20.

Contexte : les 8 P0 initiales sont fermées, le lot P1-1 est clôturé et fusionné (PR #27, #28, #42, #29). Ce lot démarre depuis main à e8657a8, 263 tests, 0 échec, 0 sauté, CI verte ; confirme ce point de départ dans ton premier rapport et ne perds aucun test en route. L'audit était statique : chaque faille ci-dessous doit d'abord être reproduite par un test qui échoue sur le code actuel, variantes incluses. Si une reproduction échoue à confirmer un constat, arrête-toi sur ce point et rapporte-le au lieu de corriger à l'aveugle.

Une PR par issue, dans cet ordre : #30, #31, #32, #33, #34, #35.

1. #30 (A1) — Denylist contournée par les descendants (lib/permissions.sh)
~/.ssh est refusé mais ~/.ssh/id_ed25519 est accepté ; les données ULPM (~/.local/share/ulpm, ~/.var/app) ne sont pas dans la liste ; /var/run/user/1000 expose tout le runtime dir en RW. Correctif attendu : égalité, ancêtre ET descendant sur chemins résolus ; répertoires d'état ULPM effectifs dérivés de la configuration réelle ; toute source résolue sous /proc, /sys, /dev, /run refusée y compris via alias ; destinations custom sous préfixes système refusées ; XDG_DOWNLOAD_DIR soumis aux mêmes règles avec chemin résolu affiché au consentement. Tests de variantes obligatoires : descendant direct, descendant profond, symlink vers descendant, alias /var/run, données ULPM, ~/.var/app, keyrings. Les tests actuels ne couvrent que le répertoire exact : c'est ce qui a laissé passer la faille.

2. #31 (A2) — Dépôt désactivé toujours utilisé (lib/repo.sh, lib/deps.sh)
jq '.enabled // true' vaut true quand enabled=false, aux quatre occurrences. Un dépôt désactivé continue d'alimenter résolution, update et upgrade. Test de reproduction : dépôt désactivé offrant la version la plus haute, il ne doit pas être sélectionné. Vérifie par grep qu'il ne reste aucune occurrence du motif.

3. #32 (A3) — ULRM « déjà signé » par grep (bin/ulrm)
La décision repose sur un grep de la sortie d'inspect, qui imprime le manifest : une description contenant « Signature status: valid » fait sauter la signature, et une clé non fiable passe aussi. Remplace par un verdict structuré « valide ET fiable » (code de retour ou sortie machine), fail-closed. Tests : paquet non signé à description piégée, paquet signé par clé non fiable.

4. #33 (A5+B2) — Révocations scopées et non contournables (lib/repo.sh, lib/permissions.sh, lib/manage.sh)
Aujourd'hui tout dépôt ajouté peut révoquer définitivement la clé ou les versions d'un autre éditeur, sans annulation possible ; et le contrôle se contourne par alias d'architecture (amd64 vs x86_64) et transformation de version (':' et '~' supprimés). Décisions à appliquer : chaque révocation est scopée à l'empreinte émettrice et ne s'applique qu'aux paquets de cet émetteur ; commande locale explicite d'inspection et d'annulation des révocations ; comparaisons sur architecture normalisée et version canonique partout (transaction, install direct, run) ; migration du store existant documentée.

5. #34 (B1) — Collision de nom en install direct (lib/manage.sh)
Un id différent de même name écrase l'application installée d'un autre éditeur sans contrôle d'épinglage ; la transaction refuse, pas install <fichier>. Décision : la propriété du nom est épinglée comme celle de l'app_id, sur tous les chemins d'installation ; remplacement légitime par le même éditeur toujours possible ; message d'erreur nommant les deux éditeurs.

6. #35 (A4) — self-update non signé (lib/utils.sh)
Dépôt arbitraire via argument ou ULPM_GITHUB_REPO, tarball sans signature ni checksum, downgrade accepté, avertissement après application, symlinks d'archive non rejetés, rollback rm -rf sans garde. Décisions à appliquer : dépôt officiel épinglé par défaut, tout écart exige une confirmation explicite par opération nommant la cible ; signature ou checksum épinglé vérifié avant extraction ; version strictement supérieure exigée ; archives contenant symlinks/hardlinks refusées ; chemins de rollback gardés. En attendant ce correctif, la documentation ne doit pas présenter self-update comme un canal vérifié.

Contraintes générales, mêmes règles que les lots précédents :
- Aucune autre issue traitée dans ce lot : pas de P1 restantes, pas de #14/#15/#18, pas de refactor général.
- Reproduction ou test échouant avant chaque correctif, variantes incluses ; fail-closed partout.
- Compteur exact après chaque PR, 0 échec, 0 sauté, ou écart expliqué. Aucun test ne disparaît.
- Documentation mise à jour dans la même PR, sans survendre ; limitations restantes écrites honnêtement.
- Aucune fusion sans ma validation. Pour chaque PR : problème reproduit, correctif, décisions prises, compatibilité/migration, tests réels et résultats, limitations restantes.
- Après validation, fusions une par une dans l'ordre, mise à jour de la branche suivante sur le nouveau main, CI verte sur le nouveau commit et retest de main après chaque fusion.

Objectif du lot : fermer les contournements de politique trouvés par l'audit, pour qu'ULPM puisse dire, preuves à l'appui : ce qui est refusé l'est aussi par ses descendants et ses alias, un dépôt désactivé est réellement désactivé, une signature est vérifiée structurellement, et aucune confiance ne peut être révoquée, remplacée ou mise à jour par quelqu'un qui n'en a pas l'autorité.
