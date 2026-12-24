# Procédure — nouvelle clé de signature du dépôt APT ULPM (#36)

Contexte : l'ancienne clé privée du dépôt APT (ruraam.github.io/ulpm) est perdue. Le dépôt est figé, l'ancienne clé ne peut pas être révoquée sans certificat. On crée une nouvelle identité, sauvegardée et épinglée dès le premier jour. La clé privée ne quitte jamais la machine de Rom : ni SubQ, ni Muse ne la voient.

## 1. Générer la clé (sur ta machine, pas sur le téléphone)

```bash
gpg --quick-generate-key "ULPM Repository (Official APT Repository Signing Key) <ulpm@ruraam.dev>" ed25519 sign 2y
```

- Même identité que l'ancienne clé (uid relevé sur la page du dépôt) pour la continuité, si tu contrôles toujours `ruraam.dev` ; sinon mets une adresse que tu contrôles durablement. L'ancienne clé : rsa4096, empreinte `4E43 841C 8D0A BF27 F40C 7DB1 FD3F AD46 F663 2183`, expire le 2028-10-12.
- Phrase de passe forte, conservée dans ton gestionnaire de mots de passe.
- Expiration 2 ans : une clé qui expire force une rotation planifiée plutôt qu'une perte silencieuse. Note la date d'expiration dans ton calendrier avec un rappel 1 mois avant.

## 2. Sauvegarder avant tout usage

```bash
# Clé privée (à chiffrer et stocker hors ligne : clé USB, coffre)
gpg --export-secret-keys --armor "ULPM Repository" > ulpm-apt-private.asc

# Certificat de révocation : GnuPG l'a déjà créé à la génération,
# copie-le hors ligne, séparément de la clé privée
cp ~/.gnupg/openpgp-revocs.d/<EMPREINTE>.rev ulpm-apt-revocation.asc
```

(Pas besoin de `gpg --gen-revoke` : le certificat automatique suffit, et la commande interactive est pénible à rediriger proprement. Vérifié en local le 2026-12-20 dans un trousseau isolé.)

Deux copies hors ligne, dans deux endroits différents. Sans ça, on recommencera exactement cette procédure.

## 3. Exporter la clé publique et relever l'empreinte

Le dépôt publie **deux** fichiers de clé, les deux sont à remplacer (vérifié sur la page du dépôt le 2026-12-20) :

```bash
gpg --export --armor "ULPM Repository" > KEY.gpg   # armored, celui que lit install.sh
gpg --export "ULPM Repository" > ulpm.gpg          # binaire
gpg --show-keys --with-fingerprint KEY.gpg
```

L'empreinte affichée (40 caractères hexadécimaux) est la valeur à épingler dans install.sh via SubQ. Elle vient de ta génération, pas d'un téléchargement : c'est la racine de confiance.

## 4. Republier le dépôt APT signé avec la nouvelle clé

Structure réelle relevée le 2026-12-20 : suite `stable`, composant `main`, seul `main/binary-all/Packages(.gz)` est référencé dans `dists/stable/InRelease` (daté du 2026-10-13, champ Version 4.0.0). Les paquets eux-mêmes ne changent pas ; seules les métadonnées sont re-signées :

```bash
# depuis la racine du dépôt APT (branche gh-pages)
apt-ftparchive release dists/stable > dists/stable/Release
gpg --clearsign -o dists/stable/InRelease dists/stable/Release
gpg -abs -o dists/stable/Release.gpg dists/stable/Release
```

- Remplacer `KEY.gpg` **et** `ulpm.gpg` par les nouveaux exports, et mettre à jour le bloc « Key fingerprint & details » de la page (nouvelle empreinte, ancienne mentionnée comme perdue/non révoquée). Au passage, l'étape 2 de la page duplique la commande de clé au lieu de la ligne `deb [signed-by=...]` : à corriger dans le même commit.
- Vérifier depuis une machine ou un conteneur propre : ajout du dépôt avec la nouvelle clé, `apt-get update` sans avertissement, installation d'ulpm réussie.

## 4bis. Ordre de bascule (important)

1. Générer la clé, sauvegarder, relever l'empreinte.
2. SubQ prépare la PR #36 avec l'empreinte épinglée, **sans la fusionner**.
3. Basculer le dépôt APT (nouveaux `KEY.gpg`/`ulpm.gpg` + métadonnées re-signées, même commit).
4. Fusionner la PR #36 juste après, puis vérifier `install.sh --apt` de bout en bout.

Si l'épinglage fusionne avant la bascule du dépôt, `install.sh --apt` refusera la clé encore en ligne (ancienne) et cassera l'installation pour tout le monde. Dans l'autre sens, la fenêtre entre bascule et fusion est l'état actuel (clé acceptée sans comparaison) : la garder courte.

## 5. Migration des installations existantes

Les machines ayant l'ancien trousseau (/usr/share/keyrings/ulpm.gpg) verront apt refuser les nouvelles métadonnées signées par une autre clé. C'est le comportement voulu : pas de remplacement silencieux d'identité. Documenter la migration explicite :

```bash
curl -fsSL https://ruraam.github.io/ulpm/KEY.gpg | gpg --dearmor | sudo tee /usr/share/keyrings/ulpm.gpg >/dev/null
# puis vérifier l'empreinte affichée contre celle publiée dans le dépôt ulpm
gpg --show-keys --with-fingerprint /usr/share/keyrings/ulpm.gpg
```

## 6. Ce qui reste vrai et doit être écrit

- L'ancienne clé n'est pas révoquée (impossible sans la privée ni certificat) : elle reste techniquement valide pour qui l'a déjà approuvée, mais elle ne signera plus rien de nouveau puisque personne ne la détient. À documenter dans le dépôt.
- La nouvelle empreinte épinglée dans install.sh est la référence ; toute rotation future est un changement de code relisible, jamais un remplacement silencieux côté serveur.
