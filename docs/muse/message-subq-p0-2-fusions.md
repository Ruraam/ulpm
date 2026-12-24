SubQ, lot P0-2 validé pour fusion, dans l'ordre #22 -> #23 -> #24.

Les trois PR partent de la même base main et touchent des fichiers communs, notamment les tests et la documentation. On fusionne donc une par une, jamais les trois d'un bloc :

1. Fusionne #22, puis reteste main : attendu 119 tests, 0 échec, 0 sauté.
2. Mets à jour la branche de #23 avec le nouveau main, résous les éventuels conflits sans perdre aucun test, relance les tests locaux et attends la CI verte sur le nouveau commit avant de fusionner. Après fusion et retest de main : attendu 162 tests, 0 échec, 0 sauté.
3. Même protocole pour #24 : mise à jour avec main, conflits résolus sans perte, tests locaux, CI verte sur le nouveau commit, puis fusion. Après fusion et retest final de main : attendu 176 tests, 0 échec, 0 sauté.

Si un compteur diffère de l'attendu, arrête-toi et explique l'écart avant de continuer : aucun test ne doit disparaître silencieusement pendant une résolution de conflit.

Après la dernière fusion, vérifie que les issues #11, #7 et #8 sont bien fermées, puis rapporte : commits de fusion, compteurs de tests après chaque étape, état de la CI, et limitations restantes. N'entame pas #10 ni #12 sans ma validation.
