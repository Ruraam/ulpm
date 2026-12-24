# Grille d’évaluation ULPM / LPK

Préparée le 2026-12-19 pour Rom.

## Objet et limites

ULPM est, dans l’écosystème Ruraam, le mécanisme envisagé pour distribuer des applications et des systèmes au format LPK, notamment pour BubbleOS et, à terme, pour distribuer SPYK. DebAI et D-Droïd hébergeraient le runtime UML sous Android ; BubbleOS l’hébergerait sous son propre système Linux, avec ULPM et BubbleWM. Le protocole hôte-invité et les composants invités pourraient être communs, tandis que les ponts matériels resteraient spécifiques à chaque hôte.

Cette grille ne présume pas des internes actuels d’ULPM. Elle sert à distinguer ce qui est **déclaré**, **démontré**, **mesuré** et encore **inconnu**, dans l’esprit de la traçabilité des garanties défendue pour SPYK.

Question centrale :

> Qu’est-ce qu’un LPK garantit qu’un paquet `.deb`, un Flatpak, une image OCI, un système OSTree ou un paquet Nix ne garantit pas déjà, dans le contexte précis de Ruraam ?

La réponse attendue n’est pas nécessairement une fonctionnalité unique. Elle peut être une combinaison : contrat hôte-invité explicite, capacités négociées, portabilité entre hôtes, sobriété mesurée, provenance et retour arrière.

---

## 1. Méthode de notation

Pour chaque critère, remplir quatre champs :

| Champ | Valeurs |
|---|---|
| État | `INCONNU`, `DÉCLARÉ`, `PARTIEL`, `DÉMONTRÉ`, `MESURÉ` |
| Preuve | Spécification, manifest d’exemple, test automatisé, journal, mesure reproductible |
| Risque si absent | Faible, moyen, élevé, bloquant |
| Décision | À trancher, accepté, reporté avec justification, rejeté |

Notation indicative, à n’utiliser qu’avec les preuves :

- **0** — absent ou inconnu.
- **1** — intention ou spécification, sans démonstration.
- **2** — démontré sur un cas réel, avec limites connues.
- **3** — démontré, testé en échec et mesuré sur les machines de référence.

Ne pas calculer une moyenne globale trompeuse. Un critère bloquant à 0 — par exemple l’absence de vérification d’intégrité pour des LPK téléchargés — ne doit pas être compensé par d’excellentes performances.

### Niveaux de priorité

- **P0** — invariant à trancher avant de figer le format ou de distribuer des LPK à des tiers.
- **P1** — nécessaire pour un produit utilisable au quotidien.
- **P2** — différenciation ou confort, après validation du socle.

---

## 2. Identité et différenciation

| # | Critère | Question d’évaluation | Preuve attendue | Priorité |
|---|---|---|---|---|
| 1.1 | Unité distribuée | Un LPK peut-il représenter une application, un environnement de développement et un système complet sans trois formats incompatibles ? | Trois manifests d’exemple et règles communes/différentes | P0 |
| 1.2 | Différenciation | Quelle garantie ULPM apporte-t-il par rapport à `.deb`, Flatpak, OCI, OSTree et Nix ? | Tableau comparatif honnête, avantages et renoncements | P0 |
| 1.3 | Indépendance | ULPM tient-il debout sans BubbleOS, sans UML et sans DebAI ? | Installation et exécution ou inspection sur un Linux ordinaire, ou justification explicite du couplage | P0 |
| 1.4 | Périmètre | ULPM est-il un format, un gestionnaire de paquets, un magasin, un runtime, ou plusieurs de ces rôles ? | Frontières écrites entre LPK, ULPM, runtime et hôte | P0 |
| 1.5 | Relation à Debup | Quand utiliser Debup/APT plutôt qu’ULPM ? Les deux peuvent-ils coexister sans double source de vérité ? | Règle de décision et scénario de coexistence | P0 |
| 1.6 | Public visé | Le premier utilisateur est-il Rom, un développeur, ou un utilisateur final non technique ? | Parcours principal décrit pour chaque public | P1 |

**Signal d’alerte :** si ULPM ne se définit que comme « notre Flatpak » ou « notre format d’archive », la différenciation n’est pas encore établie.

---

## 3. Format LPK et manifest

| # | Critère | Question d’évaluation | Preuve attendue | Priorité |
|---|---|---|---|---|
| 2.1 | Manifest lisible | Identité, version, architecture, points d’entrée et dépendances sont-ils déclarés sans exécuter de code ? | Manifest d’exemple commenté | P0 |
| 2.2 | Version du format | Le format LPK et le protocole hôte-invité sont-ils versionnés séparément ? | Règles de compatibilité ascendante/descendante | P0 |
| 2.3 | Capacités | Le LPK déclare-t-il les capacités demandées : affichage, audio, réseau, fichiers, notifications, GPU, périphériques ? | Liste de capacités, obligatoires vs optionnelles | P0 |
| 2.4 | Ressources | RAM, stockage, CPU et durée de vie attendus sont-ils déclarés ou négociables ? | Champs du manifest et comportement si l’hôte ne peut pas les fournir | P1 |
| 2.5 | Dépendances | Les dépendances sont-elles exactes, bornées, partagées, ou embarquées ? | Graphe de dépendances d’un cas réel | P0 |
| 2.6 | Données persistantes | Code, configuration, caches et données utilisateur sont-ils séparés ? | Arborescence et règles de migration/suppression | P0 |
| 2.7 | Multi-architecture | x86-64 et ARM64 sont-ils deux LPK, un LPK multi-arch, ou un manifeste commun pointant vers des artefacts distincts ? | Exemple SPYK x86-64/ARM64 | P0 |
| 2.8 | Extensibilité | Un champ inconnu est-il ignoré, rejeté ou négocié selon son importance ? | Tests de manifests futurs/invalides | P1 |
| 2.9 | Inspection hors ligne | Peut-on inspecter un LPK sans l’installer ni l’exécuter ? | Commande d’inspection et sortie | P1 |
| 2.10 | Taille des métadonnées | Le manifest reste-t-il sobre et compréhensible par un humain et par une IA ? | Taille et exemple réel | P2 |

**Test décisif :** donner le manifest seul à quelqu’un qui ne connaît pas ULPM. Peut-il dire ce que le LPK contient, ce qu’il demande à l’hôte, où iront ses données et ce qui se passera lors d’une mise à jour ?

---

## 4. Confiance, provenance et sécurité

| # | Critère | Question d’évaluation | Preuve attendue | Priorité |
|---|---|---|---|---|
| 3.1 | Intégrité | Chaque artefact est-il vérifié par empreinte cryptographique avant installation/exécution ? | Test avec un octet modifié | P0 |
| 3.2 | Authenticité | Qui a publié le LPK, et comment l’hôte le vérifie-t-il ? | Modèle de signatures et de clés | P0 |
| 3.3 | Provenance | Peut-on savoir de quelles sources, avec quel compilateur et quelle configuration le LPK a été construit ? | Métadonnées de provenance | P1 |
| 3.4 | Reproductibilité | Deux constructions propres produisent-elles le même artefact ou des différences expliquées ? | Comparaison d’empreintes de deux builds | P1 |
| 3.5 | Révocation | Que se passe-t-il si une clé ou une version est compromise ? | Procédure et test de refus | P0 avant distribution publique |
| 3.6 | Permissions | Les capacités sont-elles accordées par l’utilisateur/hôte, révocables et visibles après installation ? | Parcours d’autorisation et de révocation | P0 |
| 3.7 | Isolation | Que peut faire un LPK malveillant ou défaillant à l’hôte et aux autres LPK ? | Modèle de menace écrit | P0 |
| 3.8 | Scripts d’installation | Un LPK peut-il exécuter du code arbitraire pendant l’installation ? Si oui, avec quels privilèges ? | Règle explicite et test | P0 |
| 3.9 | Mises à jour de sécurité | Une faille dans une bibliothèque partagée peut-elle être corrigée sans reconstruire tous les LPK ? | Scénario de correctif transversal | P1 |
| 3.10 | Chaîne d’approvisionnement | Les dépendances tierces sont-elles épinglées et auditables ? | Liste de dépendances avec versions/empreintes | P1 |

**Signal d’alerte :** « téléchargé depuis notre serveur » n’est pas un modèle de confiance. Il faut distinguer transport, intégrité, identité de l’éditeur et autorisation locale.

---

## 5. Installation, mise à jour et retour arrière

| # | Critère | Question d’évaluation | Preuve attendue | Priorité |
|---|---|---|---|---|
| 4.1 | Atomicité | Une coupure pendant l’installation laisse-t-elle l’ancien état intact ? | Test d’interruption à plusieurs étapes | P0 |
| 4.2 | Retour arrière | Peut-on revenir à la version précédente, données comprises ou avec limites explicites ? | Test de rollback après échec de démarrage | P0 |
| 4.3 | Versions multiples | Deux versions d’un même LPK peuvent-elles coexister ? | Installation parallèle et sélection | P1 |
| 4.4 | Delta | Une mise à jour ne télécharge-t-elle que ce qui a changé ? | Octets transférés pour une petite modification | P1 |
| 4.5 | Déduplication | Les fichiers/couches communs entre LPK sont-ils partagés sur disque ? | Taille réelle de deux LPK proches | P1 |
| 4.6 | Hors ligne | Installation, inspection et retour arrière fonctionnent-ils sans réseau si les artefacts sont présents ? | Test hors ligne | P1 |
| 4.7 | Reprise | Un téléchargement interrompu reprend-il sans tout recommencer ni corrompre l’état ? | Test de coupure réseau | P1 |
| 4.8 | Désinstallation | Que reste-t-il après désinstallation : données, caches, configurations, autorisations ? | Inventaire avant/après | P1 |
| 4.9 | Nettoyage | Les anciennes versions et objets orphelins sont-ils collectés sans supprimer ce qui est encore référencé ? | Test de garbage collection | P1 |
| 4.10 | Migration de données | Une nouvelle version peut-elle migrer les données, et que se passe-t-il si la migration échoue ? | Test aller-retour | P0 pour les systèmes |
| 4.11 | Politique de mise à jour | Manuel, automatique, canal stable/expérimental, épinglage de version ? | Politiques déclarées dans le manifest et par l’utilisateur | P1 |

**Test décisif :** installer v1, créer des données, mettre à jour vers une v2 volontairement cassée, couper le processus pendant l’opération, puis vérifier que v1 redémarre avec des données cohérentes ou que la limite est clairement annoncée avant la mise à jour.

---

## 6. Contrat hôte-invité et portabilité

| # | Critère | Question d’évaluation | Preuve attendue | Priorité |
|---|---|---|---|---|
| 5.1 | Négociation | L’hôte et le LPK négocient-ils les capacités avant le premier lancement ? | Journal de négociation réussi et refusé | P0 |
| 5.2 | Dégradation | Que se passe-t-il sans audio, sans GPU ou sans réseau ? | Matrice capacités présentes/absentes | P1 |
| 5.3 | Portabilité Android/Linux | Le même LPK peut-il viser DebAI sous Android et BubbleOS sous Linux ? | Même artefact ou variantes explicitement liées | P0 pour la vision Ruraam |
| 5.4 | Ponts matériels | Les différences d’hôte restent-elles hors du LPK ? | Liste de ce qui est commun vs spécifique | P0 |
| 5.5 | Cycle de vie | Démarrage à la demande, suspension, arrêt propre et reprise sont-ils définis ? | États et transitions | P1 |
| 5.6 | Intégration | Icônes, notifications, fichiers, presse-papiers et liens profonds sont-ils déclarés ? | Manifest et démonstration | P1 |
| 5.7 | Compatibilité du runtime | Que se passe-t-il si le runtime UML est trop ancien ou trop récent pour le LPK ? | Message d’erreur et règle de version | P0 |
| 5.8 | Échec explicite | Un refus de capacité produit-il un diagnostic compréhensible plutôt qu’un crash ? | Cas d’erreur testés | P1 |

**Signal d’alerte :** si chaque hôte exige des hacks non déclarés dans le LPK, le format ne porte pas encore le contrat ; il ne fait que transporter une image.

---

## 7. Sobriété et performances mesurables

Machines de référence proposées, cohérentes avec la philosophie Ruraam :

- i7-860 de 2009 pour le x86-64 et la sobriété logicielle ;
- Galaxy S24+ pour l’ARM64 et l’intégration Android/Debian.

À mesurer pour chaque scénario, sans extrapoler à partir d’un seul petit paquet :

| Mesure | Pourquoi |
|---|---|
| Taille du LPK téléchargé | Coût réseau et stockage initial |
| Taille installée réelle, déduplication comprise | Détecter l’obésité cachée |
| Octets d’une mise à jour mineure | Valider le delta |
| Temps d’installation à froid et à chaud | Expérience réelle |
| RAM maximale pendant installation et exécution | Sobriété |
| Temps de premier lancement et lancement à chaud | Coût du runtime |
| Temps de retour arrière | Confiance dans les mises à jour |
| Espace récupéré après nettoyage | Hygiène du stockage |
| Nombre d’objets/fichiers créés | Complexité et coût des sauvegardes |
| Comportement hors ligne | Autonomie |

### Seuils

Ne pas inventer les seuils après coup. Pour chaque mesure importante, écrire avant le test :

1. la valeur visée ;
2. la valeur qui serait considérée comme un échec ;
3. la référence de comparaison, par exemple `.deb`, Flatpak ou archive simple ;
4. la machine et les conditions exactes.

**Phrase de contrôle :** installer rapidement un petit LPK est une bonne performance ; ne pas retélécharger, réinstaller ni stocker inutilement ce qui n’a pas changé serait une excellente architecture.

---

## 8. Expérience développeur et publication

| # | Critère | Question d’évaluation | Preuve attendue | Priorité |
|---|---|---|---|---|
| 6.1 | Construction | Combien d’étapes pour transformer un projet en LPK ? | Parcours chronométré sur SPYK | P1 |
| 6.2 | Erreurs de manifest | Les diagnostics indiquent-ils le champ, la cause et la correction probable ? | Exemples d’erreurs | P1 |
| 6.3 | Test local | Peut-on tester le LPK avant publication, dans les mêmes conditions que l’utilisateur ? | Commande et scénario | P1 |
| 6.4 | Publication | Signature, envoi, canaux et retrait d’une version sont-ils définis ? | Procédure complète | P1 |
| 6.5 | Documentation | Un développeur externe peut-il publier sans lire le code d’ULPM ? | Guide minimal testé par un tiers ou une IA sans contexte | P2 avant ouverture |
| 6.6 | Automatisation | La construction est-elle intégrable à une CI et reproductible ? | Pipeline d’exemple | P1 |
| 6.7 | Débogage | Journaux, état interne et causes d’échec sont-ils inspectables ? | Outils de diagnostic | P1 |

---

## 9. Comparaison obligatoire

Comparer ULPM, sur les mêmes cas, avec au moins :

- **`.deb` / APT / Debup** — intégration Debian et dépendances système ;
- **Flatpak** — applications de bureau, runtimes partagés, permissions ;
- **OCI / conteneurs** — images, couches, registres ;
- **OSTree** — systèmes immuables, delta et retour arrière ;
- **Nix** — reproductibilité, dépendances exactes, versions multiples ;
- **AppImage ou archive simple** — portabilité minimale et coût d’entrée.

Pour chaque concurrent, noter :

1. ce qu’ULPM fait mieux ;
2. ce qu’il fait moins bien ;
3. ce qu’il refuse volontairement de faire ;
4. ce qu’il pourrait réutiliser au lieu de réinventer.

Le quatrième point est essentiel : réutiliser un mécanisme éprouvé pour le stockage adressé par contenu, les signatures ou les deltas ne diminuerait pas ULPM si sa valeur propre est le contrat LPK et l’intégration Ruraam.

---

## 10. Scénarios d’épreuve

### Scénario A — SPYK en LPK

Premier cas recommandé : petit, réel, mesurable.

- Construire SPYK en LPK x86-64 et ARM64.
- Installer sur l’i7-860 et, lorsque la chaîne le permet, sur le Galaxy S24+.
- Compiler et exécuter un programme SPYK depuis le LPK.
- Publier une version modifiée d’un seul composant et mesurer le delta.
- Casser volontairement la nouvelle version et revenir en arrière.
- Comparer avec un `.deb` et une archive simple : taille, installation, mise à jour, suppression.

### Scénario B — Application graphique

- Déclarer affichage, audio, fichiers et notifications.
- Lancer avec toutes les capacités, puis avec une capacité refusée.
- Vérifier icône, nom, cycle de vie et données persistantes.
- Mettre à jour sans perdre la configuration.

### Scénario C — Système BubbleOS

- Distribuer un système complet en LPK.
- Démarrer, créer des données, mettre à jour, simuler un échec de démarrage.
- Revenir à l’ancien système.
- Mesurer delta, temps, RAM et espace réellement consommé.

### Scénario D — Hostilité et accidents

- Modifier un octet dans l’artefact.
- Présenter une signature inconnue ou révoquée.
- Couper le réseau et le processus pendant l’installation.
- Remplir presque entièrement le stockage.
- Fournir un manifest futur, incohérent ou demandant une capacité interdite.
- Vérifier qu’aucun échec ne laisse un état moitié installé présenté comme valide.

### Scénario E — Portabilité réelle

- Prendre le même LPK, ou ses variantes explicitement liées, pour DebAI sous Android et BubbleOS sous Linux.
- Lister tout ce qui a dû changer.
- Classer chaque différence : déclarée dans le manifest, négociée avec l’hôte, ou hack à éliminer.

---

## 11. Portes de décision

### Porte 1 — Le format peut-il être figé provisoirement ?

Conditions minimales :

- unité LPK et frontières ULPM/runtime/hôte écrites ;
- manifest et versions définis ;
- capacités et données persistantes déclarées ;
- intégrité et authenticité définies ;
- atomicité et retour arrière démontrés sur un cas ;
- relation avec Debup clarifiée.

### Porte 2 — Peut-on distribuer à des testeurs ?

Conditions supplémentaires :

- signatures et révocation fonctionnelles ;
- diagnostics compréhensibles ;
- désinstallation et nettoyage propres ;
- mise à jour et rollback testés en échec ;
- documentation d’installation et de récupération ;
- limites connues écrites sans les minimiser.

### Porte 3 — Peut-on ouvrir aux développeurs tiers ?

Conditions supplémentaires :

- guide de publication testé sans aide orale ;
- politique de compatibilité du format ;
- modèle de menace et procédure d’incident ;
- canaux, retrait de version et correctifs de sécurité ;
- mesures de sobriété sur les machines de référence ;
- comparaison publique honnête avec les alternatives.

---

## 12. Fiche de synthèse à remplir

```markdown
# ULPM — synthèse d’évaluation

Date :
Version d’ULPM :
Version du format LPK :
Machine(s) de test :
Cas testé :

## Différenciation en une phrase

## Ce qui est démontré

## Ce qui est seulement déclaré

## Ce qui est mesuré
- Taille téléchargée :
- Taille installée réelle :
- Delta de mise à jour :
- Temps d’installation :
- RAM maximale :
- Temps de retour arrière :

## Risques bloquants

## Limites acceptées

## Décisions à trancher

## Verdict
[ ] Continuer
[ ] Continuer avec corrections P0
[ ] Réduire le périmètre
[ ] Réutiliser un mécanisme existant pour : …
[ ] Arrêter ou reporter, parce que : …
```

---

## 13. Avis de départ

ULPM mérite d’être évalué comme une **brique d’infrastructure**, pas comme un simple format d’archive. Sa promesse la plus forte est de distribuer des applications et des systèmes portables avec un contrat explicite envers l’hôte, dans un écosystème où le même socle peut vivre sous Android et sous BubbleOS.

Le risque principal n’est pas technique au sens étroit. Il est de reconstruire, avec moins de moyens, des mécanismes déjà éprouvés ailleurs, sans que la garantie propre aux LPK soit assez nette. La grille doit donc forcer trois réponses :

1. **Quelle garantie nouvelle le LPK apporte-t-il ?**
2. **Quelle preuve mesurée la soutient ?**
3. **Que réutilise-t-on au lieu de le réinventer ?**

Si ces trois réponses sont claires, ULPM peut devenir le mécanisme de distribution de tout Ruraam. Sinon, il vaut mieux réduire son périmètre avant que le format ne fige des choix coûteux.
