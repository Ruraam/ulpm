SubQ, lot « résidus » validé pour fusion, dans l'ordre #56 -> #57 -> #58 -> #59.

Un point d'abord : le rapport de triage des brouillons #3 et #4 (étape 0 du lot) n'apparaît pas dans ton rapport. Il reste dû : pour chacune, ce qui est déjà dans main sous une autre forme, ce qui manque encore, ce qui est devenu faux ou dangereux depuis le durcissement. Aucune fusion telle quelle, aucune reprise de code sans ma validation ; si une pièce mérite d'entrer, issue et lot séparés. Donne ce rapport avec le rapport final des fusions, ou avant si tu l'as déjà.

Les quatre branches partent de la même base main à 741ff6a, 384 tests. Fusion une par une, avec mise à jour de la branche suivante sur le nouveau main, résolution des conflits sans perdre aucun test, tests locaux et CI verte sur le nouveau commit avant chaque fusion suivante, puis retest de main après chaque fusion. Attention : après #56, la CI comporte les jambes ubuntu-amd64, ubuntu-arm64 et archlinux non-Debian ; toutes doivent être vertes, ULPM_REQUIRE_ALL_TESTS=1 actif partout.

Compteurs attendus si tous les tests sont conservés :
- après #56 (#16) : 392 tests, 0 échec, 0 sauté ;
- après #57 (#13) : 412 tests, 0 échec, 0 sauté ;
- après #58 (#17) : 419 tests, 0 échec, 0 sauté ;
- après #59 (#18) : 424 tests, 0 échec, 0 sauté.

Si un compteur diffère, arrête-toi et explique l'écart avant de continuer.

Après chaque fusion, ferme l'issue correspondante (#16, #13, #17, #18) si tous ses critères d'acceptation sont couverts par les tests ; sinon laisse-la ouverte et commente exactement ce qui reste. Les dettes assumées et décisions différées documentées avec leurs critères de réouverture restent écrites et rappelées dans le rapport final.

N'entame ni #36, ni la reprise des brouillons #3/#4, sans ma validation.

Rapport final attendu : commits de fusion, compteurs après chaque étape, état CI de main sur les trois jambes, état des issues #13/#16/#17/#18, rapport de triage #3/#4, limitations et dettes restantes.
