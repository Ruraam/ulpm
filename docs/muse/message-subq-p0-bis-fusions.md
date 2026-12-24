SubQ, lot P0-bis validé pour fusion, dans l'ordre #43 -> #44 -> #45 -> #46 -> #47 -> #48.

Les six branches partent de la même base main à e8657a8, 263 tests. Fusion une par une, avec mise à jour de la branche suivante sur le nouveau main, résolution des conflits sans perdre aucun test, tests locaux et CI lint+tests verte sur le nouveau commit avant chaque fusion suivante, puis retest de main après chaque fusion.

Compteurs attendus si tous les tests sont conservés :
- après #43 (#30) : 275 tests, 0 échec, 0 sauté ;
- après #44 (#31) : 278 tests, 0 échec, 0 sauté ;
- après #45 (#32) : 284 tests, 0 échec, 0 sauté ;
- après #46 (#33) : 293 tests, 0 échec, 0 sauté ;
- après #47 (#34) : 301 tests, 0 échec, 0 sauté ;
- après #48 (#35) : 317 tests, 0 échec, 0 sauté.

Si un compteur diffère, arrête-toi et explique l'écart avant de continuer.

Après chaque fusion, ferme l'issue correspondante (#30 à #35) si tous ses critères d'acceptation sont couverts par les tests ; sinon laisse-la ouverte et commente exactement ce qui reste. Les limitations que tu as documentées (denylist non exhaustive, type de enabled non validé, pas d'autorité de révocation globale, dépendance à installed.db, checksum self-update hors bande) doivent rester écrites dans la documentation et rappelées dans le rapport final, sans être survendues.

N'entame ni les P1 #36 à #41, ni #14, #15, #18, ni les résidus #13/#16/#17 sans ma validation.

Rapport final attendu : commits de fusion, compteurs après chaque étape, état CI de main, état des issues #30 à #35, limitations restantes.
