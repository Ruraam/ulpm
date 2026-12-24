SubQ, lot P1-2 validé pour fusion pour les cinq PR prêtes, dans l'ordre #49 -> #50 -> #51 -> #52 -> #53. L'issue #36 reste bloquée en attendant ma décision sur l'empreinte APT : ne la traite pas dans ce lot de fusions.

Les cinq branches partent de la même base main à d0c7a68, 317 tests. Fusion une par une, avec mise à jour de la branche suivante sur le nouveau main, résolution des conflits sans perdre aucun test, tests locaux et CI lint+tests verte sur le nouveau commit avant chaque fusion suivante, puis retest de main après chaque fusion.

Compteurs attendus si tous les tests sont conservés :
- après #49 (#38) : 326 tests, 0 échec, 0 sauté ;
- après #50 (#37) : 334 tests, 0 échec, 0 sauté ;
- après #51 (#40) : 342 tests, 0 échec, 0 sauté ;
- après #52 (#39) : 352 tests, 0 échec, 0 sauté ;
- après #53 (#41) : 363 tests, 0 échec, 0 sauté.

Si un compteur diffère, arrête-toi et explique l'écart avant de continuer.

Après chaque fusion, ferme l'issue correspondante (#38, #37, #40, #39, #41) si tous ses critères d'acceptation sont couverts par les tests ; sinon laisse-la ouverte et commente exactement ce qui reste. Les limitations documentées (denylist non exhaustive, enabled non typé, pas d'autorité de révocation globale, dépendance à installed.db, checksum self-update hors bande, ordre de versions dépendant de l'hôte, transport du plan limité, extraction AppImage via outil externe non intégralement bornée, provenance déclarative non upstream-signée) restent écrites et rappelées dans le rapport final.

N'entame ni #36, ni #14, #15, #18, ni les résidus #13/#16/#17 sans ma validation.

Rapport final attendu : commits de fusion, compteurs après chaque étape, état CI de main, état des issues #37 à #41, limitations restantes.
