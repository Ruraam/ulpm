SubQ, lot P1-3 validé pour fusion, dans l'ordre #54 -> #55. L'étape 0 est acceptée en l'état : test instable non reproduit malgré 2 runs complets et 20 runs ciblés WAL, hypothèses documentées, aucun retry ni sleep ajouté, problème non déclaré absent. Si l'échec réapparaît, capture la ligne d'échec sans perte et rapporte-la avant tout correctif.

Les deux branches partent de la même base main à 202083a, 363 tests. Fusion une par une, avec mise à jour de la branche #55 sur le nouveau main après #54, résolution des conflits sans perdre aucun test, tests locaux et CI lint+tests verte sur le nouveau commit avant la fusion suivante, puis retest de main après chaque fusion.

Compteurs attendus si tous les tests sont conservés :
- après #54 (#14) : 374 tests, 0 échec, 0 sauté ;
- après #55 (#15) : 384 tests, 0 échec, 0 sauté.

Si un compteur diffère, arrête-toi et explique l'écart avant de continuer.

Après chaque fusion, ferme l'issue correspondante (#14, #15) si tous ses critères d'acceptation sont couverts par les tests ; sinon laisse-la ouverte et commente exactement ce qui reste. Les limitations documentées (résolution ELF statique dépendante des chemins standard, test rootfs avec faux bwrap, dépendances Debian enregistrées mais non traduites en dépendances ULPM, scripts de mainteneur non rejouables, résolution des bibliothèques dépendante d'APT) restent écrites et rappelées dans le rapport final.

N'entame ni #36, ni #18, ni les résidus #13/#16/#17 sans ma validation.

Rapport final attendu : commits de fusion, compteurs après chaque étape, état CI de main, état des issues #14 et #15, limitations restantes.
