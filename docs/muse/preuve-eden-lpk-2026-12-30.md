# Preuve d'usage ULPM : Eden en LPK sur i7-860 + GTX 1050 Ti

Date : 2026-12-30
Statut : preuve d'usage rapportée par Rom, documentée par Muse ; mesure non
reproduite indépendamment par Muse.

## Résultat rapporté

Rom fait tourner l'émulateur Eden sur son PC de référence, empaqueté dans son
propre format LPK (ULPM). L'application tourne isolée, avec un accès direct à
la carte graphique. Le débit observé est de **40 à 60 fps selon les jeux et
les scènes**.

Configuration rapportée :

- Processeur : Intel Core i7-860 (2009), machine de référence
  anti-obésité logicielle de Ruraam Technologies.
- Carte graphique : NVIDIA GeForce GTX 1050 Ti, accès direct depuis le paquet.
- Format : LPK (ULPM), exécution isolée.
- Application : Eden (émulateur), charge lourde réelle, pas un programme de
  démonstration.

## Ce que cette preuve démontre

1. **Le format LPK porte une application lourde réelle.** Eden n'est pas un
   « hello world » : c'est un émulateur complet, avec ses dépendances, son
   rendu GPU et ses entrées. Le paquet fonctionne en usage quotidien.
2. **Isolation et performance ne s'excluent pas.** L'exécution est isolée,
   mais l'accès au GPU est direct : pas de couche de virtualisation graphique,
   pas de rendu logiciel de repli. Le débit de 40 à 60 fps est obtenu dans
   ces conditions.
3. **Le matériel ancien reste utile.** Un processeur de 2009 associé à une
   carte graphique d'entrée de gamme de 2016 fait tourner une charge moderne
   à un débit jouable, dès lors que le chemin logiciel est sobre. C'est la
   philosophie Ruraam appliquée : faire davantage avec les ressources
   existantes ; « la meilleure optimisation reste le calcul qu'on n'a pas
   besoin d'effectuer ».

## Limites de la preuve, énoncées honnêtement

- Les chiffres de 40 à 60 fps sont **rapportés par Rom** le 2026-12-30 ; Muse
  ne les a pas mesurés ni reproduits.
- Ne sont pas encore documentés : version d'Eden, version d'ULPM, jeux et
  scènes mesurés, résolution et réglages graphiques, taille du paquet LPK et
  son hash, mécanisme d'isolation exact du paquet (capacités déclarées,
  périphériques exposés), pilote NVIDIA et version du noyau de l'hôte.
- Aucune comparaison contrôlée (même jeu, même scène, Eden natif contre Eden
  en LPK) n'a encore été faite ; le surcoût propre d'ULPM n'est donc pas
  chiffré par cette preuve. Elle établit la viabilité en usage réel, pas un
  écart de performance mesuré.

## Mesures à ajouter pour en faire une preuve complète

À relever sur le PC, puis à consigner ici avec leurs valeurs exactes :

1. Versions : Eden, ULPM, pilote NVIDIA, noyau et distribution de l'hôte.
2. Paquet : taille du LPK, hash SHA-256, manifeste (capacités et accès GPU
   déclarés).
3. Protocole : jeu, scène ou sauvegarde utilisée, résolution, réglages,
   durée de mesure, fps minimum / médian / maximum.
4. Comparaison : même protocole avec Eden installé nativement, pour chiffrer
   le surcoût d'isolation.
5. Ressources : mémoire maximale du processus, temps de démarrage à froid du
   paquet.

## Contexte

Preuve consignée le jour où la Switch Lite de Rom a cessé de charger
(broche du port USB-C décollée, remplacement du port en microsoudure à
prévoir) : Eden en LPK sur le PC de 2009 est sa solution de repli, à
40–60 fps. La console récente attend une réparation ; le matériel ancien,
lui, continue de servir.
