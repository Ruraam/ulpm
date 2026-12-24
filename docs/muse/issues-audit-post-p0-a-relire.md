# Issues GitHub ULPM à relire — audit post-P0 du 2026-12-20

Source : `workspace/ulpm/audit-code-ulpm-2026-12-20-post-p0.md` (main `d29d5fd` + PR #27/#28/#29, lecture statique, reproductions à faire avant correctif).
État vérifié le 2026-12-20 : issues ouvertes #13 à #18 seulement. Rien n'a été créé sur GitHub : ce fichier est à relire et valider par Rom.

Regroupement proposé : **12 nouvelles issues** (6 P0-bis, 6 P1) + **5 rattachements** à des issues existantes pour éviter les doublons (B8→#13, B12-B15→#17, C12→#14, partie de B17→#18).

---

## P0-bis — à traiter avant #14/#15 et avant distribution à des tiers

### Issue 1 — A1 denylist descendants

**Résumé FR** : la denylist des chemins sensibles ne couvre pas les descendants (`~/.ssh/id_ed25519` accepté), les données ULPM sont absentes de la liste, l'alias `/var/run` expose le runtime dir complet. Contourne P0-1/P0-2.

**Title** : `[security] Deny descendants of sensitive paths and ULPM's own state in custom binds`

**Body** :

```markdown
### Summary

The sensitive-path denylist promises to refuse a path that "is, contains or is contained in" a sensitive directory, but only equality and the ancestor case are tested. Descendants are accepted, ULPM's own state is not listed at all, and system aliases expose the full runtime directory. This bypasses the P0 confinement and publisher-pinning guarantees from inside a consented custom bind.

### Findings (main `d29d5fd`, static audit 2026-12-20)

- `lib/permissions.sh:179-191` tests `[[ "$real" == "$real_s" || "$real_s" == "$real"/* ]]` — the descendant case `"$real" == "$real_s"/*` is missing. Tests only cover the exact directory and a symlink to it (`tests/run.sh:369-386`).
- `custom = [{path:"/home/user/.ssh/id_ed25519", mode:"read"}]` passes and is bound read-only. Same for `~/.gnupg/private-keys-v1.d/…`, `~/.aws/credentials`, browser profiles.
- ULPM state is absent from the list (`lib/permissions.sh:157-176`): `~/.local/share/ulpm` (installed.db, installed `.lpk` files, runtimes), `~/.var/app` (other apps' data), keyrings, `~/.password-store`, `~/.docker`, `~/.config/gcloud`. A read-write custom bind on `~/.local/share/ulpm` lets a package rewrite the publisher pin and replace an installed package: code execution at next launch under the victim app's identity.
- `_ulpm_valid_bind_dest` (`lib/utils.sh:217-230`) only blocks literal `/proc|/sys|/dev|/run`. `path:"/var/run/user/1000"` exposes the whole runtime dir (D-Bus, Wayland, ssh-agent, gpg-agent) read-write, bypassing the filtered D-Bus proxy. Same family: `/tmp`, `/etc`, `/usr`, `/var` read-write, another user's home.
- The same validator guards `XDG_DOWNLOAD_DIR`: a descendant of `~/.ssh` or of ULPM state is accepted and bound read-write while the consent prompt only shows "downloads: read-write".

The custom path is shown at consent time, which bounds severity — but the denylist exists precisely to refuse *despite* consent (`docs/permissions.md:157`).

### Acceptance criteria

- [ ] Failing tests first, for variants: direct descendant, deep descendant, symlink to a descendant, `/var/run` alias, ULPM state dirs, `~/.var/app`, keyrings/password-store/gcloud/docker.
- [ ] Denylist covers equality, ancestor and descendant on resolved paths; ULPM's effective state directories are derived from the actual configuration, not hardcoded guesses.
- [ ] Any resolved source under `/proc`, `/sys`, `/dev`, `/run` (including via aliases) is refused; custom destinations under system prefixes are refused or restricted to a documented user-prefix allowlist.
- [ ] `XDG_DOWNLOAD_DIR` validation uses the same rules and the consent prompt shows the resolved path.
- [ ] Documentation updated; no claim beyond what the variant tests demonstrate.
```

### Issue 2 — A2 dépôt désactivé

**Résumé FR** : `jq '.enabled // true'` vaut `true` quand `enabled=false` : désactiver un dépôt compromis ne change rien.

**Title** : `[security] A disabled repository must actually be disabled everywhere`

**Body** :

```markdown
### Summary

`repo disable` writes `enabled:false`, but every reader uses `jq -r '.enabled // true'`. In jq, `false // true` evaluates to `true`, so a disabled repository keeps being used for display, index update, candidate selection and upgrade. An explicit security action is silently annulled.

### Findings (main `d29d5fd`, static audit 2026-12-20)

- Occurrences: `lib/repo.sh:533,691,912` and `lib/deps.sh:273`.
- Scenario: the user disables a compromised repository; the next transaction still selects its packages, backed by a validly signed index.

### Acceptance criteria

- [ ] Failing test first: a disabled repository offering the highest version must not be selected; update/upgrade must not fetch from it; listing must show it disabled.
- [ ] All readers use an explicit test (e.g. `if .enabled == false then false else true end`); grep proves no `.enabled // true` remains.
- [ ] Re-enabling restores normal behaviour; migration of existing repo configs is a no-op or documented.
```

### Issue 3 — A3 ulrm grep signature

**Résumé FR** : ULRM décide « déjà signé » par grep sur la sortie d'`inspect` qui imprime le manifest ; une description piégée fait sauter la signature. (Recoupe partiellement #18, mais c'est une faille de confiance, pas de la doc.)

**Title** : `[security] ulrm must verify signatures structurally, not grep inspect output`

**Body** :

```markdown
### Summary

`ulrm add` decides a package is "already signed" by grepping human-readable `ulpm inspect` output, which also prints the full manifest. Package-controlled text can therefore forge the verdict, and a signature from an untrusted key also matches.

### Findings (main `d29d5fd`, static audit 2026-12-20)

- `bin/ulrm:80`: `ulpm inspect "$dest" | grep -qiE 'Signature status: (valid|signature valid)'`, while `cmd_inspect` (`lib/pack.sh:773-787`) prints the complete manifest after the status line.
- An unsigned package whose `description` contains "Signature status: valid" is not signed with the repository key; the signed index then attests a package strict clients will reject.
- A package signed by an untrusted key prints "signature valid, publisher key not trusted", which also matches.
- PR #28 fixes the equivalent path in `repo index` (refuses LPKs without a valid, trusted signature) but not `ulrm add`.

### Acceptance criteria

- [ ] Failing tests first: unsigned package with a forged description; package signed by an untrusted key; both must be signed with the repository key or refused.
- [ ] Structured verdict only: exit code / machine-readable status meaning "valid AND trusted", never a grep over output containing package data.
- [ ] `ulrm add` fails closed on any verification error; documentation updated.
```

### Issue 4 — A5+B2 révocations scopées et non contournables

**Résumé FR** : les révocations sont globales, permanentes, non scopées à l'émetteur ; et contournables par alias d'architecture et transformation de version.

**Title** : `[security] Scope revocations to their issuer and make them non-bypassable`

**Body** :

```markdown
### Summary

Revocations from any signed index are merged into a global, monotone store with no link to the issuing repository or key and no way back. Any added repository (or its compromised key) can permanently revoke another publisher's key or versions. Separately, revocation checks can be bypassed through architecture aliases and version-string transformation.

### Findings (main `d29d5fd`, static audit 2026-12-20)

- `lib/repo.sh:204-222` merges revocations without issuer scoping; `repo remove` does not purge them; no un-revoke/inspect command exists — permanent blockage short of hand-editing `revoked.json`.
- Architecture is compared as an exact string without normalisation (`amd64` vs `x86_64`), and the version is transformed (`:`/`~` stripped, `lib/manage.sh:753`) before the direct-install revocation check (`lib/permissions.sh:238-241`).

### Acceptance criteria

- [ ] Failing tests first: repository B revoking publisher A's key must not affect A's packages; revocation via arch alias and via `:`/`~` version forms must still be caught.
- [ ] Each revocation is scoped to the issuing fingerprint and only applies to that issuer's packages; store format migration documented.
- [ ] Explicit local inspect/undo command for revocations, with the same care as other trust operations (never silent).
- [ ] Revocation checks compare normalised architecture and canonical version everywhere (transaction, direct install, run).
```

### Issue 5 — B1 collision de nom en install direct

**Résumé FR** : un id différent de même `name` écrase l'app installée sans contrôle d'épinglage ; la transaction refuse, pas `install <fichier>`.

**Title** : `[security] Direct install must not replace another publisher's app by name collision`

**Body** :

```markdown
### Summary

Publisher pinning is only checked when the `app_id` already exists. A different id with the same `name` overwrites `apps/<name>/<name>.lpk` and the database entry; the victim's `.desktop` launcher then points at the new content. The transaction path refuses this case, direct `install <file>` does not.

### Findings (main `d29d5fd`, static audit 2026-12-20)

- `lib/manage.sh:~733,772,99`. Mitigating factor: a trusted key is required by default.

### Acceptance criteria

- [ ] Failing test first: install app A (publisher 1), then direct-install a different id with the same name (publisher 2): explicit refusal, A untouched.
- [ ] Name ownership is pinned like `app_id` ownership, on every install path; legitimate same-publisher replacement still works.
- [ ] Error message names both publishers; documentation updated.
```

### Issue 6 — A4 self-update non signé

**Résumé FR** : `self-update` installe un tarball non signé depuis un dépôt arbitraire, downgrade accepté, avertissement après coup.

**Title** : `[security] self-update must be pinned, verified and upgrade-only`

**Body** :

```markdown
### Summary

`ulpm self-update` takes its target from an argument or `ULPM_GITHUB_REPO`, downloads the "latest release" tarball and copies it over the engine with no signature or checksum, accepts downgrades, and only warns after applying. A wrapper or inherited environment pointing at an attacker repository replaces the engine persistently, signed by nobody.

### Findings (main `d29d5fd`, static audit 2026-12-20)

- `lib/utils.sh:914-1035`: no pinned official repository; warning emitted after application (l.1035); only an equality test on the tag, so downgrades pass (l.945).
- Archive symlinks are not rejected (traversals and special nodes are, l.976-991): a symlinked `lib` is followed by tests and `cp -a`. Write-through-symlink during extraction depends on GNU tar semantics (hypothesis to confirm).
- Rollback runs `rm -rf -- "$ULPM_LIB_DIR"` without a guard (l.1027).

### Acceptance criteria

- [ ] Failing tests first: non-default repository without explicit confirmation refused; downgrade refused; unsigned/checksum-mismatched tarball refused before extraction; archive containing symlinks/hardlinks refused.
- [ ] Default repository pinned; any deviation requires explicit per-operation confirmation naming the target.
- [ ] Signature or pinned checksum verified before extraction; strictly greater version required; guarded rollback paths.
- [ ] Until this lands, documentation must not recommend self-update as a verified channel.
```

---

## P1 — lot suivant

### Issue 7 — B16 chemin APT (confiance root TOFU)

**Résumé FR** : clé GPG APT téléchargée sans empreinte épinglée, `--apt` sans confirmation : confiance root durable, plus grave que le résidu connu de #17.

**Title** : `[security] Pin the APT repository key fingerprint and confirm --apt`

**Body** :

```markdown
### Summary

The APT install path downloads a GPG key with no pinned fingerprint (trust on first use) and `--apt` runs without confirmation. That grants durable root-level trust to whatever key the network serves first — more serious than the known "unverified installer downloads" residual in #17.

### Findings (main `d29d5fd`, static audit 2026-12-20)

- `install.sh:139-165,233`: key fetched and trusted without fingerprint comparison; `--apt` needs no explicit confirmation.

### Acceptance criteria

- [ ] Failing test first: a served key whose fingerprint differs from the pinned one is refused before any trust is granted.
- [ ] Expected fingerprint pinned in the installer and shown to the user; rotation procedure documented.
- [ ] `--apt` requires explicit confirmation naming what will be trusted; non-interactive use needs an explicit opt-in flag.
```

### Issue 8 — B3+B4+C1/C2 consentement et expositions sandbox

**Résumé FR** : règles D-Bus `own` invisibles au consentement, injection terminal, `/recalbox/share` bindé RW sans permission y compris `--strict`, IPC X11 partagée en strict.

**Title** : `[security] Consent prompt must show every granted capability; no unconditional binds`

**Body** :

```markdown
### Summary

Consent is only meaningful if it shows everything granted. D-Bus `own` rules and default rules are invisible in the prompt, the publisher fingerprint is not shown, terminal escapes in package-controlled strings reach the prompt unfiltered, and at least one host path is bound read-write with no permission at all — including under `--strict`.

### Findings (main `d29d5fd`, static audit 2026-12-20)

- `lib/permissions.sh:15-121,298-332`, `lib/sandbox.sh:239-263`: `own` rules (wildcards allowed, e.g. `org.freedesktop.secrets.*`) and default rules not displayed; publisher not shown; ESC sequences in `talk`/custom paths not filtered before display.
- `lib/sandbox.sh:744-752,1529`: `/recalbox/share` bound read-write unconditionally, `--strict` included (rootfs: share/roms/saves/bios/system), contrary to the documentation.
- `lib/sandbox.sh:326-338,675-677,1436-1438`: `--strict` still shares host IPC when `DISPLAY` is present; `gui:true` grants all X11 sockets plus `XAUTHORITY` while the prompt stays silent.
- `lib/sandbox.sh:462-489,558-566,610-619,718-782`: rootfs inconsistencies (GPU without `devices.dri`, home/custom/devices ignored, rootfs switch by structure not announced at consent).

### Acceptance criteria

- [ ] Failing tests first: prompt output for a manifest with `own` rules, defaults, gui and rootfs structure; ESC-bearing strings rendered inert.
- [ ] Every granted capability is displayed before consent, including publisher fingerprint; no bind exists without a corresponding permission.
- [ ] `--strict` behaviour matches its documentation on IPC/X11, or the documentation is corrected with the residual risk stated.
```

### Issue 9 — B5+B6+B7 index : base_url, fraîcheur, confusion de dépôts

**Résumé FR** : `base_url` non validé relu sans revérification (contournement `--allow-http`, SSRF GET bornée), dates relatives acceptées par `date -d` rendant la fraîcheur rejouable, candidat = version la plus haute tous dépôts confondus et `--repo` première racine seulement.

**Title** : `[security] Validate index base_url and dates strictly; scope dependency candidates per repository`

**Body** :

```markdown
### Summary

Three index-trust gaps: the signed index's `base_url` is not validated and is re-read from cache without re-verification; freshness dates accept relative expressions, making a once-signed index replayable forever; dependency candidates are chosen as the highest version across all repositories, and `--repo` only constrains the first root.

### Findings (main `d29d5fd`, static audit 2026-12-20)

- `lib/repo.sh:16-26,271,708`: unvalidated `base_url` bypasses the `--allow-http` policy and enables bounded SSRF GET (`file://`, LAN); impact bounded by SHA-256 + signature checks.
- `lib/repo.sh:126-168,269-270,406`: `generated:"now"` and `expires:"+100 years"` are accepted via `date -d`; a far-future `expires` disables the age ceiling.
- `lib/deps.sh:266-310,440,455-458`: highest version wins across repositories; `--repo` applies to the first root only. A repository added for one app can supply its dependencies, signed by a key already trusted globally.

### Acceptance criteria

- [ ] Failing tests first: http/file/LAN `base_url` without opt-in refused, including from cache; relative or far-future dates refused; `--repo` constrains the whole dependency chain.
- [ ] `base_url` validated against the repository's transport policy on every read, cache included.
- [ ] Dates parsed as strict absolute timestamps with a hard maximum validity window.
- [ ] Candidate selection policy per repository is explicit, documented and tested.
```

### Issue 10 — B9+B10 durabilité WAL et récupération

**Résumé FR** : snapshot non fsyncé avant journal (preuve de restauration possiblement fausse après coupure), mutation directe après crash annulée silencieusement par rollback ultérieur, `abandon` sans verrou.

**Title** : `[reliability] Fsync snapshots before journaling and block direct mutation during pending recovery`

**Body** :

```markdown
### Summary

The WAL recovery story has three holes: snapshots are not fsynced before the journal references them, direct install/remove after a crash mutates state that a later rollback silently undoes, and `abandon` runs without the lock.

### Findings (main `d29d5fd`, static audit 2026-12-20)

- `lib/transaction.sh:469,484,655,741,819`: snapshot not fsynced before journaling; post-rollback verification can validate a truncated copy after power loss.
- `lib/transaction.sh:308,344,411`: direct mutation while recovery is pending is silently reverted by the later rollback; `abandon` takes no lock.

### Acceptance criteria

- [ ] Failing tests first: simulated crash points around snapshot/journal writes; direct install during pending recovery refused with a clear message; concurrent `abandon` serialised by the lock.
- [ ] Snapshot data and directory entries fsynced before the journal points at them; sync failures reported, never masked.
- [ ] Documentation states exactly which crash windows are covered and which are not.
```

### Issue 11 — B11 extraction sans limites

**Résumé FR** : extraction tar Python sans limites ni contrôle de symlinks, fallbacks plus faibles, manifest/icône sans plafond (DoS dès `inspect`).

**Title** : `[security] Bound every extraction path like the hardened zip path`

**Body** :

```markdown
### Summary

The zip extraction path is well hardened (file/byte limits, symlink and special-node rejection, setuid stripping, O_EXCL). The tar path and several fallbacks are not: unbounded extraction, no symlink control, and manifest/icon/AppImage reads without size caps — denial of service as early as `inspect`.

### Findings (main `d29d5fd`, static audit 2026-12-20)

- `lib/pack.sh:233,253,261-268,302-331,759`, `lib/manage.sh:495,826`: Python tar extraction without limits or symlink checks (archive bomb = RAM/disk DoS); `tar`/`unzip` fallbacks weaker (exact semantics to confirm by test); `unsquashfs`, manifest and icon reads uncapped.

### Acceptance criteria

- [ ] Failing tests first: oversized member count/bytes, symlink and hardlink entries, oversized manifest/icon — all refused with bounded resource use on every path, fallbacks included.
- [ ] One shared extraction policy (limits, link rules, special nodes) applied everywhere; no weaker fallback.
- [ ] Caps documented; legitimate large packages still work within them.
```

### Issue 12 — B17+B18 ulrm publish et blanchiment de provenance

**Résumé FR** : `ulrm publish` sans re-vérification, placeholders actifs, injections d'options ; AppImage/.deb téléchargés sans checksum puis signés par la clé par défaut sans marquage d'origine.

**Title** : `[security] ulrm publish must re-verify; converted packages must carry their provenance`

**Body** :

```markdown
### Summary

Two trust-laundering paths: `ulrm publish` publishes without re-verifying what it ships (active placeholders, option injection through config), and AppImage/.deb payloads downloaded without checksums are signed with the default auto-trusted key with no origin marking — downstream, they look like first-party packages.

### Findings (main `d29d5fd`, static audit 2026-12-20)

- `bin/ulrm:17-27,54,74,101,117-197`: publish without re-verification, placeholder targets active, rsync/git option injection via config, `KEY_NAME` path traversal, missing package in `add` returns 0. (Placeholder/grep aspects already tracked in #18; this issue covers the trust side.)
- `lib/manage.sh:1462`, `lib/deb.sh:321-330`, `lib/pack.sh:411-412`: unverified downloads signed by the default key, origin unmarked.

### Acceptance criteria

- [ ] Failing tests first: publish refuses unverified/placeholder configuration and injected options; converted package manifest records origin URL, upstream hash and conversion provenance.
- [ ] Publish re-verifies every package and the index it ships, fail-closed.
- [ ] Converted packages are visibly distinguishable from first-party signed packages at inspect/install/consent time.
```

## Rattachements à des issues existantes (pas de nouvelle issue)

- **B8 → #13** : PR #28 accepte un manifest `{}` sans champ requis (régression pack), `has("launch.session_cmd")` mort, second mode non validé, dépendances objet non typées, bornes absentes. À commenter dans #13 ; correctif sur-promesse idéalement amendé dans #28 avant fusion, sinon lot P1-1bis.
- **B12-B15 → #17** : `confirm()` EOF = oui par défaut, source locale `$PWD` en mode pipe et `--ref` ignoré, injection `BIN_DIR` dans les fichiers de démarrage, `XDG_BIN_HOME=/usr/bin` rouvre la suppression `/usr/bin`. À commenter dans #17 ; `confirm()` et `XDG_BIN_HOME` idéalement amendés dans #29 avant fusion, sinon P1-1bis.
- **C12 → #14** : bundling ELF invoquant le loader hôte sur chaque binaire du payload ; hypothèse à trancher par test contrôlé avant classification. Si confirmé, #14 devient élevé.
- **B17 (partie placeholders/grep) → #18** : déjà mentionné dans #18 ; l'issue 12 ci-dessus ne garde que la partie confiance/provenance pour éviter le doublon.
- **C/D durcissement divers → #18** : constats faible/faible-moyenne restants (token en argv, redirections HTTPS→HTTP, adoption legacy en impasse, séquence sans borne, environnement `ULPM_*`, snapshots orphelins, résolution quadratique, divers D1 du rapport) à commenter dans #18 plutôt qu'en 13e issue, à traiter par petits correctifs testés.
