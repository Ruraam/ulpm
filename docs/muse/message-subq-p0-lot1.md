SubQ, nouveau chantier ULPM, lot P0-1.

Contexte : un audit complet du code de Ruraam/ulpm a été réalisé au commit 0ed0747. Les constats sont maintenant suivis dans les issues GitHub #5 à #18. On ne traite pas tout d'un coup : ce lot concerne uniquement les trois premières garanties à resserrer, dans cet ordre.

1. Issue #5 — Confiner les chemins contrôlés par le manifest
https://github.com/Ruraam/ulpm/issues/5

- Refuser les symlinks aux frontières du payload (root, manifest, point d'entrée), ou prouver après résolution qu'ils restent confinés dans le montage du paquet. En particulier, un SquashFS contenant root -> /home/<user> ne doit plus exposer le home hôte dans le sandbox.
- Valider runtime et runtime_abi comme des identifiants simples : rejeter .., / et tout chemin absolu.
- Éliminer la fenêtre TOCTOU entre vérification de signature et montage/exécution : copie privée, descripteur épinglé ou re-vérification après montage. Les octets vérifiés doivent être les octets exécutés.
- Tests de régression obligatoires : symlink root vers un répertoire hôte, traversée via runtime, manifest symlink, substitution du fichier entre vérification et montage.

2. Issue #6 — Permissions consenties et défauts de moindre privilège
https://github.com/Ruraam/ulpm/issues/6

- Le manifest ne doit plus s'accorder lui-même ses permissions : présentation et consentement à l'installation ou au premier lancement, permissions stockées par application, visibles après coup et révocables.
- Défauts de moindre privilège. Tout profil de compatibilité large doit être explicite et nommé, par exemple desktop-compat, jamais silencieux. Cela vaut aussi pour les permissions intégrées par ulpm pack.
- Binds custom : contrôler la source réelle résolue contre une denylist (au minimum ~/.ssh, ~/.gnupg, clés et configuration ULPM, profils navigateur). Rejeter tout mode inconnu ; seuls les modes énumérés sont acceptés, un mode inconnu ne doit jamais devenir lecture-écriture.
- Downloads ne doit jamais retomber sur tout le home, et la cible réelle d'un Downloads symlinké doit être validée.
- Supprimer les expositions inconditionnelles (/media, /run/media, /mnt en lecture-écriture, D-Bus système, /dev/shm partagé, /dev/fb0) ou les rattacher à une capacité explicite consentie.
- Si le modèle de consentement exige un choix UX structurant ou une migration des applications déjà installées, propose-moi les options et leurs conséquences avant de figer le format. Ne casse pas silencieusement les LPK existants : documente la compatibilité et la migration.

3. Issue #9 — Plan de dépendances immuable et fidèle
https://github.com/Ruraam/ulpm/issues/9

- Le plan résolu doit être immuable et typé, par exemple (id, version, arch, repo, file, sha256, contrainte), et constituer la seule entrée du téléchargement et du commit. Supprimer toute resélection pendant la transaction.
- Plusieurs contraintes sur un même ID doivent être intersectées ; une intersection insatisfiable échoue pendant la résolution avec un diagnostic clair, pas tardivement pendant l'installation.
- --repo doit contraindre la racine et toute sa chaîne de dépendances, comme la documentation l'affirme déjà.
- Tests obligatoires : dépendance <= avec une version plus récente disponible, version épinglée exacte, deux contraintes sur un même ID, --repo avec une dépendance qui n'existe que dans un autre dépôt.

Contraintes générales du lot :

- Une PR séparée par issue, dans l'ordre #5, #6, #9. Ne pas traiter les autres issues dans ce lot, même si tu croises leurs problèmes au passage : signale-les, ne les corrige pas en douce.
- Commence chaque issue par un test ou une reproduction qui démontre le problème actuel, puis corrige. Un correctif sans test qui échouait avant ne sera pas validé.
- Fail-closed partout : en cas de doute, refuser plutôt qu'élargir un accès ou installer autre chose que le plan résolu.
- Préserve les tests existants et annonce le nombre exact de tests exécutés, y compris ceux éventuellement sautés et pourquoi. Attention, la suite peut sauter silencieusement le bloc end-to-end sans squashfs-tools : ne présente pas un total partiel comme une couverture complète.
- Mets à jour la documentation touchée dans la même PR, sans survendre : ne promets que ce que les tests démontrent.
- Aucune fusion sans ma validation. Présente pour chaque PR : problème reproduit, correctif, tests réels exécutés avec leurs résultats, compatibilité/migration, et limitations restantes honnêtement.
- Ne pas disperser le chantier : pas de refactor général, pas de nouvelle fonctionnalité, pas d'optimisation prématurée. On resserre trois garanties : confinement, permissions consenties, plan fidèle.

Objectif du lot : qu'ULPM ne vérifie plus seulement qui a publié un paquet, mais aussi ce que le paquet a le droit de faire, et que ce qui est installé est exactement ce que le résolveur avait décidé.
