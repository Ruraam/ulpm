SubQ, lot P0-3 ULPM « durabilité et fraîcheur », dernier lot P0.

Contexte : les lots P0-1 et P0-2 sont clôturés et fusionnés. main est à a1a1f1b, 176 tests, 0 échec, 0 sauté, CI verte. Il reste deux P0, à traiter dans cet ordre, une PR par issue.

1. Issue #10 — Récupération transactionnelle durable
https://github.com/Ruraam/ulpm/issues/10

Objectif : un échec, un crash ou un nettoyage de cache ne doit jamais laisser un état partiellement installé présenté comme valide, ni faire disparaître les moyens de récupérer.

- Les snapshots de transaction vivent dans l'état durable, jamais dans le cache. Un ancien WAL pointant vers un snapshot en cache doit encore pouvoir être récupéré s'il existe ; les nouvelles transactions n'écrivent plus jamais là.
- Snapshot absent, invalide ou métadonnées corrompues : échec bruyant, journal et snapshot conservés, nouvelles transactions bloquées jusqu'à résolution. Jamais de suppression silencieuse du journal, jamais de rollback déclaré réussi sans restauration prouvée. L'abandon d'une récupération ne doit être possible que par une action explicite de l'opérateur, documentée, jamais par défaut.
- meta.json validé strictement avant usage. Si la liste des applications ne peut pas être établie, le rollback échoue au lieu de réussir à vide.
- Restaurer l'état antérieur complet, y compris l'absence initiale de installed.db et l'historique dans son intégralité. Inventorie tous les effets qu'une installation peut produire (applications, base, icônes, lanceurs .desktop, historique, consentements/permissions, épinglage d'éditeur, runtimes le cas échéant) : chaque effet est soit couvert par le snapshot, soit explicitement documenté comme hors périmètre avec sa justification.
- La récupération doit être idempotente et survivre à un crash pendant le rollback lui-même : tant que la restauration n'est pas vérifiée, le snapshot survit et une nouvelle récupération peut reprendre.
- Les échecs de synchronisation disque (fsync/sync) ne doivent plus être masqués en succès : soit la durabilité est réelle, soit la dégradation est signalée explicitement.
- Documentation honnête sur l'atomicité : si le mécanisme reste un commit séquentiel avec rollback compensatoire, dis-le tel quel. Ne promets une atomicité stricte que si un basculement d'état complet la démontre, tests à l'appui.
- Tests d'injection d'échec obligatoires : crash pendant le commit, crash pendant le rollback, cache nettoyé entre crash et récupération, meta.json corrompu, installed.db initialement absent, historique modifié ou supprimé pendant la transaction.

2. Issue #12 — Fraîcheur, anti-rejeu et révocation des index
https://github.com/Ruraam/ulpm/issues/12

Objectif : une signature valide ne suffit pas ; encore faut-il qu'elle soit fraîche, monotone et révocable. Un ancien index signé rejoué ne doit jamais faire revenir les utilisateurs vers d'anciennes versions.

Décisions à appliquer, sauf objection argumentée avant de figer le format :

- generated obligatoire et validé, avec une durée de validité explicite dans l'index ou un âge maximal configurable. Par défaut, un index périmé est refusé, pas seulement signalé.
- Numéro de séquence monotone par dépôt, conservé localement : un index de séquence inférieure est rejeté ; une séquence égale avec un contenu différent est rejetée aussi. C'est l'anti-rejeu principal, l'expiration est le filet de sécurité.
- Politique de downgrade explicite : refus par défaut ; un retour à une version antérieure n'est possible que par opt-in explicite pour l'opération concernée, jamais par un réglage global silencieux.
- Révocation : mécanisme signé permettant de révoquer une clé d'éditeur et une version de paquet précise. Une révocation ne doit pas pouvoir être annulée par le rejeu d'un index antérieur. Précise le sort des applications déjà installées et épinglées à une clé révoquée : pas de désinstallation silencieuse, mais blocage des mises à jour signées par cette clé et message explicite.
- repo remove révoque la confiance qu'il avait ajoutée, ou rapporte explicitement ce qui reste approuvé. Retirer un dépôt ne doit pas laisser sa clé approuvée en silence.
- Index et signature remplacés atomiquement comme une génération : un crash entre les deux ne doit pas détruire l'ancien index valide en cache. base-url signé ou dérivé de données signées, jamais lu depuis un fichier non signé du cache.
- HTTPS par défaut pour les dépôts distants ; HTTP uniquement par opt-in explicite par dépôt, avec avertissement. Les dépôts locaux/fichiers restent possibles.
- Compatibilité : les anciens index sans séquence ni date ne doivent pas être acceptés silencieusement. Propose une migration explicite (par exemple ré-ajout du dépôt avec épinglage de la séquence initiale) et documente-la. Si le format d'index doit changer de version, dis-le clairement dans la PR avec les conséquences pour les dépôts existants.

Tests obligatoires : index rejoué, index expiré, séquence inférieure, séquence égale à contenu différent, tentative de downgrade, clé révoquée, version révoquée, crash entre index et signature, repo remove laissant une clé approuvée, dépôt HTTP sans opt-in.

Contraintes générales du lot, mêmes règles que les lots précédents :

- Une PR séparée par issue, dans l'ordre #10 puis #12. Ne pas traiter les P1 (#13 à #17) ni la P2 (#18) dans ce lot.
- Commence chaque issue par une reproduction ou un test qui démontre le problème actuel. Un correctif sans test qui échouait avant ne sera pas validé.
- Fail-closed partout : en cas de doute, refuser et expliquer, plutôt qu'installer, restaurer à moitié ou faire confiance.
- Point de départ : 176 tests. Annonce le compteur exact après chaque PR, 0 échec, 0 sauté, ou explique chaque écart. Aucun test ne doit disparaître.
- Documentation mise à jour dans la même PR, sans survendre : ne promets que ce que les tests démontrent, limitations restantes écrites honnêtement.
- Aucune fusion sans ma validation. Pour chaque PR : problème reproduit, correctif, décisions de conception prises, compatibilité/migration, tests réels et résultats, limitations restantes.
- Après validation, fusions une par une dans l'ordre, avec mise à jour de la seconde branche sur le nouveau main, CI verte sur le nouveau commit et retest de main après chaque fusion, comme pour le lot P0-2.

Objectif du lot : fermer les deux dernières P0. Après ce lot, ULPM devra pouvoir dire, preuves à l'appui : ce qui est installé est ce qui avait été décidé, par un éditeur identifié, depuis un index frais et non rejoué, et un échec ramène à l'état antérieur ou bloque bruyamment au lieu de faire semblant.
