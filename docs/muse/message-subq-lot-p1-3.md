SubQ, lot P1-3 ULPM « packaging honnête », issues #14 et #15, précédé d'une traque de test instable.

Contexte : le lot P1-2 est clôturé (PR #49 à #53 fusionnées, issues #37 à #41 fermées, #36 en attente de la nouvelle clé APT de Rom). Ce lot démarre depuis main à 202083a, 363 tests, 0 échec, 0 sauté, CI verte ; confirme ce point de départ et ne perds aucun test en route. #36, #18 et les résidus #13/#16/#17 restent hors périmètre.

Étape 0 — Test instable (avant toute autre PR)
Juste après la fusion #52, un run a affiché 352 tests avec 1 échec, non reproduit ensuite, ligne d'échec perdue par le buffering de sortie. Un test instable est une garantie qui clignote : le jour où il échouera pour de vrai, on le prendra pour du bruit.
- Reproduis et identifie le test : boucle de runs complets et ciblés (notamment les tests touchés par #52, WAL/durabilité, et tout test sensible au timing, au parallélisme ou à l'état partagé), capture de la sortie sans perte (redirection fichier, pas de buffering qui avale la ligne d'échec).
- Corrige la cause racine, pas le symptôme : pas de retry silencieux, pas de sleep allongé sans justification écrite, pas de test désactivé. Si la cause est dans le code produit (course, fsync, verrou), corrige le code ; si elle est dans le test (hypothèse de timing, état partagé), corrige le test en gardant la propriété vérifiée.
- Preuve attendue : nombre de runs consécutifs verts annoncé, avant/après. Si le test reste introuvable après un effort raisonnable et documenté, rapporte-le avec les hypothèses testées au lieu de déclarer le problème absent.
- Une PR séparée pour cette étape si un correctif est nécessaire ; si aucun correctif n'est nécessaire, rapport documenté sans PR.

1. #14 — Packaging rootfs et échecs bloquants (lib/pack.sh)
Constats de l'audit initial : détection rootfs du mode assemblage effectuée avant extraction, donc normalement toujours fausse ; bundling ELF pouvant produire un paquet incomplet sans faire échouer le packaging ; erreurs avalées. Hypothèse C12 de l'audit post-P0 à trancher : le bundling ELF invoque le loader hôte sur chaque binaire du payload (pack.sh, ldd/--list) — si cela déclenche les IFUNC ou tout code du binaire, packer un arbre non fiable exécute son code sur la machine de packaging.
- Tranche C12 par un test contrôlé : binaire de test dont l'exécution laisse une trace observable (fichier marqueur), packaging de l'arbre, vérification que la trace n'existe pas. Si l'exécution est confirmée, remplace l'invocation du loader par une lecture statique des dépendances (readelf/objdump sur l'en-tête, jamais d'exécution du payload) ; si elle est infirmée, documente la preuve et la borne exacte de ce qui est exécuté.
- Détection rootfs après extraction, sur l'arbre réel, testée avec un rootfs de fixture.
- Tout échec de bundling, de copie de bibliothèque ou de résolution de dépendance ELF fait échouer le packaging avec message nommant le fichier et la cause ; aucun paquet partiel produit, aucun artefact laissé en cas d'échec.
- Le manifest du paquet produit reflète ce qui a été réellement inclus ; test de bout en bout : pack d'un rootfs de fixture, inspect, installation, exécution.

2. #15 — Conversion .deb fidèle, provenancée, fail-closed (lib/deb.sh)
Constats : conversion perdant une grande partie de la sémantique Debian, échecs avalés, époque Debian supprimée, provenance amont insuffisamment conservée. Le lot P1-2 (#41) a ajouté la provenance signée des conversions ; ce lot rend la conversion elle-même fidèle.
- Époque et version Debian conservées intégralement dans le manifest et l'ordre des versions ; test avec une version à époque (ex. 1:2.0-1) contre 2.0-1.
- Dépendances Debian traduites explicitement ou refusées nommément : aucune dépendance silencieusement abandonnée ; la liste de ce qui n'est pas traduisible est documentée et affichée à la conversion.
- Scripts de mainteneur (preinst/postinst/prerm/postrm) : jamais exécutés, jamais silencieusement perdus — leur présence est enregistrée dans le manifest et signalée à la conversion et à l'inspect, car le paquet converti ne les rejouera pas.
- Tout échec d'extraction, de lecture du control ou de traduction fait échouer la conversion sans artefact partiel.
- Provenance #41 vérifiée de bout en bout sur un .deb de fixture : origine, hash amont, marquage visible à l'inspect et au consentement.

Contraintes générales, mêmes règles que les lots précédents :
- Une PR par étape, dans l'ordre : étape 0, puis #14, puis #15.
- Reproduction ou test échouant avant chaque correctif, variantes incluses ; fail-closed partout.
- Compteur exact après chaque PR depuis la base 363, 0 échec, 0 sauté, ou écart expliqué. Aucun test ne disparaît, aucun test instable nouveau toléré.
- Documentation mise à jour dans la même PR, sans survendre ; limitations restantes écrites honnêtement.
- Aucune fusion sans ma validation. Pour chaque PR : problème reproduit, correctif, décisions prises, compatibilité/migration, tests réels et résultats, limitations restantes.
- Après validation, fusions une par une dans l'ordre, mise à jour de la branche suivante sur le nouveau main, CI verte sur le nouveau commit et retest de main après chaque fusion ; fermeture de chaque issue seulement si ses critères sont couverts par les tests, sinon commentaire exact de ce qui reste.

Objectif du lot : après la confiance dans ce qu'on accepte, montre, extrait, récupère et publie, la confiance dans ce qu'on fabrique — un paquet produit par ULPM contient exactement ce que son manifest déclare, ou le packaging échoue bruyamment.
