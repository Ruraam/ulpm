SubQ, déblocage de l'issue #36 (empreinte APT épinglée).

Décision de Rom : l'ancienne clé privée du dépôt APT est perdue, le dépôt actuel est figé et l'ancienne clé ne peut pas être révoquée. Rom génère une nouvelle clé de signature de son côté ; la clé privée ne te sera jamais transmise. L'empreinte officielle de la nouvelle clé, relevée par Rom à la génération, est :

EMPREINTE_A_REMPLACER_PAR_ROM

Ta partie, une PR pour #36, après les fusions du lot P1-2 :

1. Épingle cette empreinte dans install.sh comme constante relisible, avec un commentaire indiquant qu'il s'agit de la clé de signature du dépôt APT officiel et que toute rotation est un changement de code explicite.
2. Avant toute confiance : télécharge KEY.gpg, calcule son empreinte, compare à la constante. Différence = refus sec avant écriture du trousseau et avant toute configuration APT, avec message montrant l'empreinte attendue et celle reçue. Aucun mode dégradé silencieux.
3. --apt exige une confirmation explicite nommant le dépôt, l'empreinte épinglée et le fait qu'une confiance root est accordée ; usage non interactif seulement par opt-in explicite documenté.
4. Tests : clé conforme acceptée ; clé différente refusée avant toute écriture (vérifier qu'aucun fichier de trousseau ni de source n'a été créé ou modifié) ; confirmation refusée = aucune écriture ; mode non interactif sans opt-in refusé.
5. Documentation : procédure de rotation de clé, migration explicite des installations ayant l'ancien trousseau (remplacement manuel de la clé + vérification d'empreinte, jamais silencieux), et limitation honnête : l'ancienne clé n'est pas révoquée faute de clé privée, elle ne signera plus rien de nouveau.
6. Reproduction d'abord : test échouant sur le code actuel montrant qu'une clé arbitraire est approuvée sans comparaison, puis correctif. Compteur exact depuis le main du moment, 0 échec, 0 sauté, aucun test perdu. Aucune fusion sans ma validation.

Hors périmètre : ne génère aucune clé, ne touche pas au dépôt APT lui-même, ne traite aucune autre issue.
