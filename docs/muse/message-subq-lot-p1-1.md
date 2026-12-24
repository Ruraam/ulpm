# Message à SubQ — lot ULPM P1-1 « fondations de confiance »

> Préparé par Muse le 2026-12-20 après clôture des 8 P0 (main à d29d5fd, 223 tests).
> Rien n'a été transmis à SubQ. Coller ce message vaut validation du lot et de son ordre.

---

Les 8 P0 sont fermées, main à d29d5fd, 223 tests verts. On passe aux P1, par lots validés comme d'habitude : une PR par issue, reproduction/test avant correctif, fail-closed, aucune fusion sans ma validation, compteurs exacts rapportés (tests, échecs, sautés) et retest de main après chaque fusion.

Lot P1-1 « fondations de confiance », dans cet ordre :

1. **#16 — make check et CI.** D'abord l'infrastructure qui prouve le reste : `make check` doit fonctionner (la cible `ci` manquante le fait échouer) et être exercé en CI ; les tests end-to-end conditionnels (squashfs-tools) ne doivent plus être sautés silencieusement — un skip doit être visible et compté comme tel dans le rapport, jamais absorbé dans le compteur de réussites.

2. **#13 — Validation complète du manifest.** Le manifest est la surface de confiance du LPK : validation exhaustive des champs, types et valeurs, rejet explicite de tout champ inconnu ou mal formé plutôt qu'ignoré, cohérence avec les permissions consenties du lot P0-1. Tout manifest accepté doit être exactement celui qui a été validé.

3. **#17 — Effets de bord au démarrage et install/désinstall sûrs.** `ulpm --version` ne doit créer aucune arborescence d'état ; les variables ULPM_*_HOME documentées doivent être honorées ; installation et désinstallation sans effets de bord non documentés, en cohérence avec les transactions durables du lot P0-3.

Hors périmètre pour ce lot : #14 (détection rootfs et échecs de packaging), #15 (conversion .deb) et #18 (documentation/duplications), qui formeront le lot suivant après validation.

Critères de clôture : les 223 tests préservés plus les nouveaux, 0 échec, sautés explicitement rapportés ; CI lint + tests verte sur chaque PR ; limitations restantes documentées honnêtement, sans survendre.
