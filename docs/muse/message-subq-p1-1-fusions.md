SubQ, lot P1-1 validé pour fusion, dans l'ordre #27 -> #28 -> #29.

Les trois branches partent de la même base main à 223 tests. Fusion une par une, avec mise à jour de la branche suivante sur le nouveau main, résolution des conflits sans perdre aucun test, tests locaux et CI verte sur le nouveau commit avant chaque fusion suivante, puis retest de main après chaque fusion.

Compteurs attendus si tous les tests sont conservés :
- après #27 : 225 tests, 0 échec, 0 sauté ;
- après #28 : 248 tests, 0 échec, 0 sauté ;
- après #29 : 256 tests, 0 échec, 0 sauté.

Si un compteur diffère, arrête-toi et explique l'écart avant de continuer.

Point important sur la clôture des issues : les limitations restantes que tu as honnêtement documentées font partie des critères d'acceptation initiaux. On ne ferme donc pas #16, #13 et #17 en bloc après les fusions. Après chaque fusion, commente l'issue correspondante avec ce qui est livré et ce qui reste exactement :
- #16 : CI non-Debian/ARM64, actions épinglées par SHA, permissions minimales et timeouts ;
- #13 : ordre des versions unifié et défini par ULPM, transport de dependencies/runtime/type dans le plan pour comparaison complète index/manifest, décisions différées sur provenance/données/capacités ;
- #17 : vérification des téléchargements réseau de install.sh et unification des layouts d'installation.

Je déciderai ensuite si ces restes restent dans les issues actuelles ou partent en issues de suivi. N'entame pas #14, #15 ni #18 sans ma validation.

Rapport final attendu : commits de fusion, compteurs après chaque étape, état CI de main, état des issues #16/#13/#17 avec leurs restes, limitations restantes.
