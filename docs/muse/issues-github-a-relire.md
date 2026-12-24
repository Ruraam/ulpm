# ULPM — brouillons d’issues GitHub à relire

Préparés le 2026-12-19 à partir de l’audit du commit `0ed0747` (`audit-code-ulpm-0ed0747.md`).
Dépôt cible : `Ruraam/ulpm`. Aucune issue existante trouvée au moment de la préparation, donc pas de doublon connu.
**Rien n’a été publié sur GitHub.** Ces brouillons sont à relire, amender, puis créer après validation.

Les titres et corps sont en anglais pour correspondre à la langue publique du dépôt ; chaque issue commence par un résumé en français pour ta relecture, à retirer avant publication si tu préfères.

## Index

| # | Priorité | Titre | Résumé |
|---|---|---|---|
| 1 | P0 | Confine manifest-controlled paths in the sandbox | Symlink `root`, traversée via `runtime`, TOCTOU |
| 2 | P0 | Require user consent for manifest permissions and use least-privilege defaults | Permissions auto-accordées, binds custom, Downloads |
| 3 | P0 | Make D-Bus fail-closed and `--strict` apply uniformly, including rootfs | Fallback D-Bus, strict partiel |
| 4 | P0 | Bind `app_id` to its publisher to prevent identity spoofing | Usurpation d’identité et de données |
| 5 | P0 | Make the dependency resolution plan immutable and faithful | Version/dépôt/contrainte perdus puis resélectionnés |
| 6 | P0 | Make transaction recovery durable and fail loudly | Snapshot en cache, rollback faussement réussi |
| 7 | P0 | Never send the GitHub token to non-GitHub hosts | Stream arbitraire, clone `ulrm` |
| 8 | P0 | Add index freshness, anti-replay and revocation | Ancien index signé rejouable |
| 9 | P1 | Validate the full manifest schema and index/manifest consistency | Schéma v5 peu validé, `noarch`, divergences |
| 10 | P1 | Fix rootfs detection and make packaging failures blocking | Rootfs assemblé, bundling ELF, sortie non atomique |
| 11 | P1 | Make `.deb` conversion faithful, provenanced and fail-closed | Sémantique Debian perdue, échecs avalés |
| 12 | P1 | Fix `make check`, make skipped tests visible, strengthen CI | Chemin développeur cassé, saut silencieux |
| 13 | P1 | Remove startup side effects and make install/uninstall safe | `--version` crée l’état, désinstallation risquée |
| 14 | P2 | Align documentation with demonstrated behaviour and reduce duplication | Docs survendues, `utils.sh`/`manage.sh`, `ulrm` |

Labels proposés à créer si absents : `security`, `bug`, `enhancement`, `dependencies`, `transactions`, `packaging`, `documentation`, `tech-debt`, `priority:P0`, `priority:P1`, `priority:P2`.

---
---

# Issue 1 — P0

**Title:** `[security] Confine manifest-controlled paths in the sandbox (payload symlink, runtime traversal, TOCTOU)`

**Labels:** `security`, `bug`, `priority:P0`

Résumé FR : un paquet signé hostile peut exposer le home hôte via un symlink `root`, traverser les chemins via `runtime`, et profiter d’une fenêtre entre vérification et montage.

## Body

### Summary

Several paths taken from the package or its manifest are followed without confinement to the mounted payload. A trusted-but-hostile LPK can therefore expose host directories inside the sandbox, which contradicts the stated threat model (`docs/security.md:14-16`).

### Findings

1. **Payload `root` symlink.** If `$mnt_dir/root` exists it becomes the application payload without checking that it is a real directory rather than a symlink (`lib/sandbox.sh:774-775`), then it is bind-mounted read-only on `/app` (`lib/sandbox.sh:1029`). A SquashFS containing `root -> /home/<user>` exposes the host home read-only inside the sandbox, including SSH/GPG keys and browser profiles.
2. **Runtime path traversal.** `runtime` / `runtime_abi` from the manifest are concatenated into a runtime path without validation (`lib/sandbox.sh:723-724`, `lib/sandbox.sh:220-228`), allowing `../` traversal to an arbitrary host directory containing `usr/`, later bind-mounted on `/usr` (`lib/sandbox.sh:916-920`).
3. **Manifest read through a possible symlink** (`lib/sandbox.sh:668-683`).
4. **TOCTOU between verification and mount.** The signature is verified by path (`lib/crypto.sh:328-395`), then the same path is mounted/extracted later (`lib/sandbox.sh:615`, `lib/sandbox.sh:649-665`) with no pinned file descriptor, private copy, or re-verification after mount. A concurrent process able to write the `.lpk` (for example another app with the default read-write Downloads access) can substitute content between verification and execution.

### Acceptance criteria

- [ ] Symlinks at payload boundaries (`root`, manifest, entry point) are refused, or resolved and proven to stay inside the payload mount.
- [ ] `runtime` and `runtime_abi` are validated as simple identifiers; any `..`, `/` or absolute path is rejected.
- [ ] The verified bytes are the executed bytes: private copy, pinned descriptor, or re-verification after mount.
- [ ] Regression tests cover: `root` symlink to a host directory, runtime traversal, manifest symlink, and substitution between verification and mount.
- [ ] `docs/security.md` describes the confinement rule and its limits.

---
---

# Issue 2 — P0

**Title:** `[security] Require user consent for manifest permissions and use least-privilege defaults`

**Labels:** `security`, `enhancement`, `priority:P0`

Résumé FR : le manifest s’accorde lui-même ses permissions ; les défauts sont larges ; les binds custom peuvent viser `~/.ssh` et tout mode inconnu devient lecture-écriture.

## Body

### Summary

The manifest currently grants itself permissions with no user consent step, and several defaults are permissive. The signature proves who published a package; it should not by itself decide what the package may access.

### Findings

- No consent step in the execution path: the manifest can grant itself `home: read-write`, custom binds, D-Bus and devices, and the sandbox obeys.
- Permissive defaults: network on without a `permissions` block; GPU, audio, GUI, DRI and input default to true; Downloads defaults to read-write (`lib/sandbox.sh:726-738`).
- Unconditional exposures: `/media`, `/run/media`, `/mnt` read-write, system D-Bus socket, shared `/dev/shm`, `/dev/fb0` (`lib/sandbox.sh:905-913`, `lib/sandbox.sh:1019-1021`).
- Custom binds: only the destination is validated; the resolved source has no denylist (`lib/sandbox.sh:946-962`). A manifest can request `~/.ssh`, `~/.gnupg` or the ULPM key directory, directly or through an innocently named symlink.
- Any custom-bind mode other than `ro`/`read` — including a typo such as `readonly` — becomes a read-write bind (`lib/sandbox.sh:955-958`), contrary to `docs/security.md:164-167`.
- Downloads can fall back to the whole host home, bind-mounted read-write (`lib/sandbox.sh:39-51`, `lib/sandbox.sh:941-944`); a `Downloads -> ~/.ssh` symlink is followed without validating the real target.
- Packages assembled by `ulpm pack` also get permissive defaults baked in: network, audio, GUI, GPU, `/dev/dri`, `/dev/input`, host Downloads read-write (`lib/pack.sh:695-718`).

### Acceptance criteria

- [ ] Permissions are presented and consented to at install time (or first run), stored per app, visible afterwards and revocable.
- [ ] Defaults are least-privilege; any compatibility profile is explicit and named (for example `desktop-compat`), never silent.
- [ ] Custom bind sources are checked against a denylist on the real resolved path (SSH/GPG keys, ULPM keys/config, browser profiles at minimum).
- [ ] Unknown bind modes are rejected; only an enumerated set is accepted.
- [ ] Downloads never falls back to `$HOME`; a symlinked Downloads target is validated.
- [ ] Unconditional exposures are removed or tied to an explicit capability.
- [ ] Tests cover each default, a sensitive custom bind, an unknown mode, and the Downloads fallback.

---
---

# Issue 3 — P0

**Title:** `[security] Make D-Bus fail-closed and make --strict apply uniformly, including rootfs packages`

**Labels:** `security`, `bug`, `priority:P0`

Résumé FR : sans proxy D-Bus, le bus complet est exposé ; un paquet peut provoquer ce repli ; `--strict` ne couvre ni le rootfs ni toutes les expositions.

## Body

### Summary

Two advertised protections do not hold: D-Bus filtering falls back to the unfiltered session bus, and `--strict` does not cap all capabilities, in particular for rootfs packages.

### Findings

- Without `xdg-dbus-proxy`, the full session bus is bind-mounted directly (`lib/sandbox.sh:1143-1147`).
- If the proxy fails to start — including because of an invalid `talk`/`own` rule supplied unvalidated by the manifest (`lib/sandbox.sh:1087-1099`) — the code also falls back to the direct socket (`lib/sandbox.sh:1133-1141`). A package can therefore trigger its own fallback.
- A manifest “session mode” removes the proxy and exposes the unfiltered host bus (`lib/sandbox.sh:1149-1156`); bind-mounting a Unix socket grants full connection access, despite the read-only comment.
- Rootfs packages ignore manifest permissions and force network on (`lib/sandbox.sh:699-704`); `--strict` is not passed to rootfs mode, so `ulpm run --strict <rootfs.lpk>` keeps network and devices.
- In app mode, `--strict` only cuts network/GPU/DRI/input/home/Downloads (`lib/sandbox.sh:744-745`); audio, GUI/X11, D-Bus, custom binds, media/mnt, system D-Bus and shared `/dev/shm` remain.
- Seccomp is only applied if a BPF file already exists; none is shipped (`lib/sandbox.sh:1181-1187`), while `SECURITY.md:74` recommends `--strict` for untrusted packages.

### Acceptance criteria

- [ ] D-Bus is fail-closed: no proxy means no session bus, unless the user explicitly consents to unfiltered access.
- [ ] Manifest D-Bus rules are validated before proxy startup; invalid rules reject the package or the capability, never widen access.
- [ ] Manifest cannot select an unfiltered session mode by itself.
- [ ] `--strict` is a capability ceiling applied uniformly to app and rootfs modes, with an exact documented list of what it cuts.
- [ ] Seccomp is either shipped and applied, or the claim is removed from the documentation.
- [ ] Tests cover missing proxy, invalid D-Bus rule, session mode request, and `--strict` on a rootfs package.

---
---

# Issue 4 — P0

**Title:** `[security] Bind app_id to its publisher to prevent identity and data spoofing`

**Labels:** `security`, `bug`, `priority:P0`

Résumé FR : en exécution directe, n’importe quel signataire de confiance peut revendiquer l’`app_id` d’une autre app et accéder à ses données persistantes.

## Body

### Summary

In the direct-run path, `app_id` is taken as-is from the manifest and determines both the persistent data directory and the D-Bus namespace, with no verified link between signer, `app_id` and publisher pinning.

### Findings

- `ulpm run` accepts any local file (`lib/run.sh:19-25`).
- After signature verification (`lib/sandbox.sh:615`), `app_id` comes from the manifest (`lib/sandbox.sh:676-683`) and selects the persistent data directory (`lib/sandbox.sh:758-759`) and the D-Bus `--own=<app_id>.*` namespace (`lib/sandbox.sh:1079-1084`).
- Any trusted signer can therefore claim another application’s identity and access its `~/.var/app/<id>` data.

Related trust-model gaps worth deciding in the same issue or a follow-up: generated keys are auto-trusted (`lib/crypto.sh:124`, `lib/crypto.sh:179`), personal keys are accepted alongside `trusted_keys/` (`lib/crypto.sh:374-391`), there is no key expiry/revocation, and signatures have no domain separation between packages, indexes and detached signatures (`lib/crypto.sh:240-249`, `lib/crypto.sh:447-471`).

### Acceptance criteria

- [ ] An `app_id` is bound to a pinned publisher; a different signer claiming the same `app_id` is refused or namespaced separately.
- [ ] Direct-run of a non-installed package cannot silently access an installed app’s data.
- [ ] The trust model (auto-trust, personal keys, revocation, domain separation) is documented with explicit decisions.
- [ ] Tests cover same `app_id` from two signers, in both install and direct-run paths.

---
---

# Issue 5 — P0

**Title:** `[dependencies] Make the resolution plan immutable and faithful to the installed packages`

**Labels:** `bug`, `dependencies`, `transactions`, `priority:P0`

Résumé FR : le résolveur perd version, dépôt et contrainte ; la transaction resélectionne ensuite, donc le plan installé peut différer du plan résolu.

## Body

### Summary

The dependency resolver produces only a list of IDs. The transaction then re-selects packages by different rules, so what gets installed is not necessarily what was resolved.

### Findings

- `_deps_resolve_visit` keeps only IDs; selected version, origin repository and motivating constraint are lost (`lib/deps.sh:350-376`).
- The transaction calls `_txn_select_row` per ID, which re-selects the newest version without the dependency constraint (`lib/transaction.sh:16-82`, `lib/transaction.sh:391-394`). A `<=2.0` or pinned `=1.4.2` dependency can be installed in another version, or fail late.
- An already-visited ID ignores a second, possibly stricter, requirement before its constraint is even examined (`lib/deps.sh:241-262`).
- `--repo` does not constrain the chain: the recursive resolution does not pass `preferred_repo` (`lib/deps.sh:364`) and the transaction applies it only to `roots[0]` (`lib/transaction.sh:391-394`), contrary to `docs/dependencies-transactions.md:115-117`. A user explicitly requesting one repository can receive dependencies from another.
- Final verification compares manifest ID/version to the re-selected index row, not to the original constraint (`lib/transaction.sh:460-468`).

### Acceptance criteria

- [ ] The plan is immutable and typed, e.g. `(id, version, arch, repo, file, sha256, constraint)`, and is the only input to download/commit; no re-selection.
- [ ] Multiple constraints on the same ID are intersected; unsatisfiable intersections fail during resolution with a clear diagnostic.
- [ ] `--repo` constrains the root and its whole dependency chain, as documented.
- [ ] Tests cover `<=` with a newer version available, an exact pin, two constraints on one ID, and `--repo` with an external dependency.

---
---

# Issue 6 — P0

**Title:** `[transactions] Make recovery durable and fail loudly instead of abandoning partial state`

**Labels:** `bug`, `transactions`, `priority:P0`

Résumé FR : snapshot dans le cache, journal supprimé sans rollback si le snapshot a disparu, échecs de récupération traités comme des succès.

## Body

### Summary

Transaction recovery can silently abandon a partially installed state, and a failed rollback can be reported as success. This undermines the “atomic transaction” claim: the current mechanism is sequential commit with compensating snapshot rollback, and the compensation itself is not guaranteed.

### Findings

- The snapshot lives under `~/.cache/ulpm/transactions`; the WAL only stores a path to it (`lib/transaction.sh:286-294`, `lib/transaction.sh:525-533`). If the cache was cleaned, recovery deletes the journal without rollback (`lib/transaction.sh:194-208`).
- If recovery rollback fails, no explicit failure code is returned (`lib/transaction.sh:198-214`), and a new transaction proceeds as if recovery succeeded (`lib/transaction.sh:276-284`).
- `_txn_rollback` reads the app list from `meta.json`; if it is missing/invalid the list is empty and rollback can succeed without restoring app directories (`lib/transaction.sh:112-166`), after which snapshot and journal are deleted.
- If `installed.db` did not exist before the transaction, a database created by the transaction is not removed on rollback (`lib/transaction.sh:144-150`), leaving entries pointing at removed apps.
- History is only partially restored (`lib/transaction.sh:152-163`); effects outside the snapshot scope are not covered.
- Commit installs packages sequentially (`lib/transaction.sh:561-574`), so intermediate state is visible; rollback deletes then recopies (`lib/transaction.sh:128-141`), so an interruption during rollback can leave an app absent or partial.

### Acceptance criteria

- [ ] Snapshots live in durable state, never in cache.
- [ ] Missing/invalid snapshot or metadata is a loud failure that blocks new transactions until resolved; journal and snapshot are never deleted on an unproven rollback.
- [ ] Rollback restores the prior absence of `installed.db` and the full inventoried set of effects.
- [ ] Documentation states precisely what “atomic” means here, or the claim is softened to match the mechanism.
- [ ] Failure-injection tests: crash during commit, crash during rollback, cache cleaned, corrupted `meta.json`, initially absent database.

---
---

# Issue 7 — P0

**Title:** `[security] Never send the GitHub token to non-GitHub hosts`

**Labels:** `security`, `bug`, `priority:P0`

Résumé FR : le stream peut envoyer le jeton GitHub à une URL arbitraire, y compris en HTTP ; `ulrm` persiste le jeton dans l’URL de clone.

## Body

### Summary

A GitHub authorization header is attached to a stream download without checking the target host, and the repository tool persists a token in a clone URL.

### Findings

- `cmd_stream` builds an `Authorization` header from the GitHub token and sends it to `target_url` without a host check in `lib/stream.sh:176-197`, while `resolve_stream_url` accepts any `http://` or `https://` URL (`lib/stream.sh:15-18`). Streaming from a third-party server can therefore disclose the token, in clear text over HTTP.
- For GitHub releases, if no asset matches the architecture, the code falls back to the first `.lpk` regardless of architecture (`lib/stream.sh:88-103`), contrary to its own error message.
- `ulrm` inserts the token into the clone URL (`bin/ulrm:141-145`); Git persists that URL in the clone’s `.git/config`, so the secret outlives the command on disk.

### Acceptance criteria

- [ ] The token is sent only to expected GitHub hosts, over HTTPS only; redirects to other hosts drop the header.
- [ ] No architecture fallback: an incompatible asset is an error.
- [ ] `ulrm` uses ephemeral authentication; no token is persisted in `.git/config` or logs.
- [ ] Tests cover a third-party stream URL, an HTTP URL, a redirect, and a release with only wrong-architecture assets.

---
---

# Issue 8 — P0

**Title:** `[repositories] Add index freshness, anti-replay, downgrade policy and revocation`

**Labels:** `security`, `enhancement`, `priority:P0`

Résumé FR : un ancien index signé peut être rejoué ; pas d’expiration, de séquence, de politique de downgrade ni de révocation.

## Body

### Summary

Repository indexes are signed and keys are pinned, which prevents modification — but nothing prevents replaying an old, validly signed index to roll users back to old package versions.

### Findings

- The index carries a `generated` field at creation (`lib/repo.sh:264-275`), but verification checks neither its presence, age, a sequence number, nor an expiry (`lib/repo.sh:149-176`).
- HTTP is accepted for repositories and downloads (`lib/repo.sh:46-56`, `lib/repo.sh:360-361`); signatures do not stop replay by a compromised server or HTTP intermediary.
- No revocation mechanism for keys or package versions was found; a compromised key remains valid until manual removal, and an old vulnerable signed version remains acceptable.
- Index and signature are replaced non-atomically as a pair (`lib/repo.sh:282-289`, `lib/repo.sh:513-519`); a crash between the two moves loses the previously valid cached index.
- `base-url` is written after the index and is not signed (`lib/repo.sh:520-525`), yet the transaction uses it to build download URLs (`lib/transaction.sh:397-407`).
- Removing a repository does not remove its key from the LPK trust store added by `repo add` (`lib/repo.sh:408-431`): removing a repo does not revoke trust in its publisher.

### Acceptance criteria

- [ ] `generated` is mandatory and validated; indexes expire or have a configurable maximum age.
- [ ] A monotone sequence number is stored locally; older indexes are rejected.
- [ ] Downgrade policy is explicit (refuse by default, opt-in per package/repo).
- [ ] Key and version revocation exist and are tested.
- [ ] Index+signature are swapped atomically as a generation; `base-url` is signed or derived from signed data.
- [ ] `repo remove` revokes the trust it added, or clearly reports what remains trusted.
- [ ] Tests cover replayed index, expired index, downgrade attempt and revoked key.

---
---

# Issue 9 — P1

**Title:** `[format] Validate the full manifest schema and index/manifest consistency`

**Labels:** `bug`, `packaging`, `priority:P1`

Résumé FR : la validation du manifest est bien plus faible que le schéma v5 documenté ; index et manifest peuvent diverger ; incohérences d’architecture.

## Body

### Summary

The documented LPK schema v5 is much stricter than what `validate_manifest` enforces, and several components disagree about architectures and dependency forms. Errors surface late — during resolution, installation or execution — instead of at packaging/inspection time.

### Findings

- `validate_manifest` mainly checks `format_version`, `id`, `name`, `exec`, `arch` and that `permissions` is an object (`lib/pack.sh:20-41`). It does not validate version format, dependency structure, `runtime`/`abi`/`shared` types, `type`/`kind` values, permission keys/values, custom filesystem paths, or unknown fields, although `docs/lpk-format.md:51-112` presents a structured schema.
- The transaction compares only `id` and `version` between manifest and index (`lib/transaction.sh:455-468`), while the snapshot name comes from the index (`lib/transaction.sh:391-433`). `name`, `arch`, dependencies, runtime and permissions can diverge between index and signed package.
- Index creation signs an index without verifying package signatures or full manifests (`lib/repo.sh:209-255`), contrary to `docs/repositories.md:33-41`.
- Architecture incoherence: the format documents `noarch`, `mips*`, `sparc64` (`docs/lpk-format.md:118-122`), but the index schema rejects them (`lib/repo.sh:158`) and resolution accepts `all`/`any` but not `noarch` (`lib/deps.sh:292-304`, `lib/transaction.sh:47-58`). `cmd_pack` derives architecture from the host even for payloads targeting another architecture (`lib/pack.sh:494-495`, `lib/pack.sh:677-688`).
- The index schema rejects a documented dependency form, `"io.lpk.runtime>=2.0.0"` (`lib/repo.sh:165-171` vs `docs/dependencies-transactions.md:19-25`).
- Version comparison depends on host tools (`dpkg` when present, internal comparator otherwise), so ordering can differ by distribution (`lib/deps.sh:18-52`).
- Missing normalized fields for the stated ambitions: code/config/data/cache separation, data migration, provenance/SBOM, host capability requirements, resource requirements, update channels, host-guest protocol compatibility. A missing runtime silently falls back to the host base (`docs/lpk-format.md:204`).

### Acceptance criteria

- [ ] One authoritative schema, validated completely at pack, inspect, index and install time, with diagnostics naming the field and expected form.
- [ ] Index creation verifies each package signature and manifest before signing the index.
- [ ] Transaction verifies manifest against index on at least `name`, `arch`, dependencies, runtime and package type.
- [ ] One architecture vocabulary everywhere; `noarch` either works end to end or is removed from the documentation.
- [ ] Version ordering is defined by ULPM, identical on every host, with test vectors.
- [ ] Decisions recorded for provenance, data separation/migration and host-capability fields, even if deferred.

---
---

# Issue 10 — P1

**Title:** `[packaging] Fix rootfs detection and make packaging failures blocking`

**Labels:** `bug`, `packaging`, `priority:P1`

Résumé FR : détection rootfs effectuée avant extraction, bundling ELF qui échoue en silence, sortie de `pack` non atomique, manifest racine illisible ensuite.

## Body

### Summary

Several packaging paths can produce a signed, apparently valid LPK that is incomplete or mis-typed, without failing.

### Findings

- **Rootfs detection before extraction:** `is_rootfs_payload` tests `etc/` and `usr/` in a freshly created empty staging directory; extraction happens afterwards (`lib/pack.sh:599-610`). The test is therefore normally always false in assembly mode: type stays `app`, `exec` is not made absolute, ELF bundling is not skipped, `launch.sh` detection does not apply (`lib/pack.sh:612-669`).
- **ELF bundling fails silently:** `bundle_elf_libraries` returns success on invalid directory, missing loader, iteration limit and other failures (`lib/pack.sh:49-118`); libraries are keyed by basename, so same-name variants collide (`lib/pack.sh:82-97`). Result: a signed LPK that may not start on another machine.
- **Non-atomic pack output:** `_pack_and_seal` deletes an existing output before creating the new SquashFS and deletes it again if signing fails (`lib/pack.sh:370-409`); a failed pack can destroy a previously valid LPK at the same path.
- **Root manifest accepted then unreadable:** `cmd_pack` accepts a pre-structured directory with `manifest.json` at the root (`lib/pack.sh:509-518`), but `read_package_manifest` only looks for `meta/manifest.json` then `lpk.json` (`lib/pack.sh:741-748`).
- **Dependency merge loses constraints:** pre-structured packaging merges dependencies with `unique_by(id)` (`lib/pack.sh:520-529`); conflicting constraints silently drop one entry.
- **Destructive normalization for rootfs payloads:** forced `0755`/`0644`, xattrs removed, everything owned by root (`lib/pack.sh:353-394`) loses setuid/sticky bits, file capabilities, ACLs and ownership that a full system may need.

### Acceptance criteria

- [ ] Rootfs detection runs on the extracted payload; assembly-mode rootfs produces `type: rootfs` with correct `exec` handling.
- [ ] Requested-but-incomplete ELF bundling fails the pack, or the manifest explicitly records the package as incomplete/unverified.
- [ ] Pack output is written to a temporary file and renamed; a failed pack never destroys an existing LPK.
- [ ] Every manifest location accepted at pack time is readable by inspect/index/transaction.
- [ ] Conflicting dependency constraints are a diagnostic, not a silent drop.
- [ ] Normalization is an explicit per-type choice, documented for rootfs payloads.
- [ ] Tests cover assembly rootfs, missing loader, basename collision, failed re-pack over an existing file, and root-manifest round-trip.

---
---

# Issue 11 — P1

**Title:** `[deb] Make .deb conversion faithful, provenanced and fail-closed`

**Labels:** `bug`, `packaging`, `security`, `priority:P1`

Résumé FR : la conversion `.deb` perd la sémantique Debian, avale ses échecs et signe localement sans provenance amont.

## Body

### Summary

`.deb` conversion is currently a file extraction with partial dependency handling. Several failures are swallowed, so ULPM can package incomplete content under a fresh local signature.

### Findings

- Downloaded dependencies are only direct dependencies whose name looks like a library, via `apt-cache depends`, without recommends/suggests (`lib/deb.sh:204-231`). Version constraints, alternatives, virtual packages, non-library and transitive Debian dependencies are not faithfully resolved.
- Failures are swallowed: library download failure ignored (`lib/deb.sh:228-231`), local `.deb` resolution `|| true` (`lib/deb.sh:353-356`), wrong-architecture package warned then continued (`lib/deb.sh:400-405`), extraction failure warned then continued (`lib/deb.sh:406-409`). If the main package fails but a dependency extracts, an incomplete payload can be packaged as long as the directory is non-empty (`lib/deb.sh:411-414`).
- Maintainer scripts, triggers, alternatives, conffiles, users and services have no LPK equivalent in this path.
- The Debian epoch is stripped from the version (`lib/deb.sh:394-396`), breaking Debian ordering (`2:1.0` vs `1:2.0`).
- A GitHub `.deb` is downloaded without verified hash/signature in `deb.sh`, extracted, repacked and signed with the local key (`lib/deb.sh:306-331`, `lib/deb.sh:464-465`). The LPK signature then attests the local repackaging, not the upstream origin — an accidental trust-laundering risk without explicit provenance.
- Archive extraction guarantees vary by fallback: Python ZIP is strict (`lib/pack.sh:131-213`), while `unzip`/TAR fallbacks and the `.deb` `ar`/`tar` path lack equivalent symlink, special-file and decompressed-size limits (`lib/pack.sh:214-324`, `lib/deb.sh:12-57`).

### Acceptance criteria

- [ ] Conversion failures are blocking by default; any tolerated incompleteness is recorded in the manifest as unverified.
- [ ] Dependency handling states exactly what is resolved (direct/transitive, constraints, alternatives, virtuals) and refuses or warns loudly outside that scope.
- [ ] Debian epoch and version ordering are preserved or mapped losslessly.
- [ ] Provenance is recorded in the manifest: upstream source, original hash/signature status, conversion tool and date.
- [ ] Extraction limits (symlinks, special files, count, total size) are identical regardless of fallback tool.
- [ ] Tests cover a failing main package, wrong architecture, epoch versions, and a hostile archive through each fallback.

---
---

# Issue 12 — P1

**Title:** `[quality] Fix make check, make skipped tests visible and strengthen CI`

**Labels:** `bug`, `tech-debt`, `priority:P1`

Résumé FR : `make check` est cassé et non exercé en CI ; les tests end-to-end sont sautés silencieusement ; CI limitée à Ubuntu x86_64.

## Body

### Summary

The documented developer path is broken and the test suite can silently run less than announced, so green results overstate coverage.

### Findings

- `make check` fails: `check: syntax whitespace ci` but no `ci` target exists (`Makefile:17`); the help text also promises ShellCheck while `lint` is not part of `check` (`Makefile:12`). CI never runs `make check`.
- `bash tests/run.sh` passes with 26 tests here because the end-to-end block is conditioned on `mksquashfs`/`unsquashfs` (`tests/run.sh:147`) and the skip is silent: no skipped counter, no warning. CI installs `squashfs-tools` (`.github/workflows/ci.yml:30`), but that is not verified from the test output.
- Coverage is narrow: only four modules are sourced (`tests/run.sh:30-37`); dispatch, most management commands, `ulrm`, `install.sh` and the `Makefile` are untested. Tests share global state in one shell, so order matters (`tests/run.sh:150-154`).
- CI is Ubuntu x86_64 only, although the project targets ARM64, PRoot/Termux and several package managers; actions are not pinned by SHA, no minimal `permissions`, no timeout; test dependencies are incompletely declared and masked by runner preinstalls; ShellCheck strictness differs between CI and Makefile.

### Acceptance criteria

- [ ] `make check` works and runs in CI; help text matches reality.
- [ ] Skipped tests are counted and reported; CI fails if required tools are missing.
- [ ] Tests cover argument errors, management commands, `make install` into a temporary `DESTDIR`, and `ulrm` with a fake `ulpm`.
- [ ] CI includes at least one non-Debian environment and, if feasible, ARM64; actions pinned, permissions minimal, timeouts set.
- [ ] Failure-injection tests from the transaction/security issues run in CI.

---
---

# Issue 13 — P1

**Title:** `[cli] Remove startup side effects and make install/uninstall safe and predictable`

**Labels:** `bug`, `security`, `priority:P1`

Résumé FR : `--version` crée tout l’état, les variables `ULPM_*_HOME` documentées sont ignorées, l’installateur et la désinstallation ont des comportements dangereux.

## Body

### Summary

Read-only commands mutate the environment, documented overrides are ignored, and install/uninstall paths can act on the wrong files.

### Findings

- `ulpm --version` creates the full state tree (data, config, cache, keys, overrides, history, WAL, `installed.db`) because `init_environment` runs before dispatch (`bin/ulpm:96-129`, `bin/ulpm:242-245`). Desktop/MIME integration can also be written during read commands, with errors swallowed (`bin/ulpm:131-146`).
- Documented `ULPM_DATA_HOME` etc. overrides are unconditionally overwritten from XDG variables (`bin/ulpm:96-99` vs `docs/cli-reference.md:428`); verified in an isolated `HOME`.
- Argument parsing: `shift 2` without checking a value follows (`lib/manage.sh:538-541`, `lib/manage.sh:1170-1173`, `install.sh:189-190`) exits silently; `cmd_install` ignores extra positional arguments (`lib/manage.sh:557`).
- Installer detects a local tree from the current directory, not the script location (`install.sh:666-700`): running a clone’s installer elsewhere downloads `main` instead, and `--ref` is silently ignored in local mode.
- Network install checksums are optional and absent from the repository, falling back to “unverified network mode” (`install.sh:728-752`); a checksum from the same origin is not a signature.
- Non-interactive `confirm` defaults to yes (`install.sh:92-109`), so a piped install can install system dependencies and desktop integration without explicit `-y`.
- Uninstall also removes `/usr/bin/ulpm`, potentially an APT package (`install.sh:328-332`), and adds an environment-inherited `LIB_DIR` to privileged `rm -rf` targets (`install.sh:349-377`) — a generic variable from another tool can turn uninstall into arbitrary deletion.
- Three install layouts coexist (`install.sh`, `Makefile`, APT/Debup) and `self-update` refuses symlink installs (`lib/utils.sh:989-993`), so `make install` users cannot self-update, undocumented.

### Acceptance criteria

- [ ] `--help`, `--version` and read commands create no state and no desktop integration.
- [ ] `ULPM_*_HOME` overrides work as documented, from one central path-resolution function.
- [ ] Missing option values and extra positionals are usage errors with messages.
- [ ] Installer locates its own tree, verifies downloads by signature or mandatory checksum, and requires explicit confirmation for system changes.
- [ ] Uninstall only removes files it installed, never environment-supplied paths or other packages’ binaries.
- [ ] One canonical install layout; `self-update` behaviour per layout documented and tested.

---
---

# Issue 14 — P2

**Title:** `[docs] Align documentation with demonstrated behaviour and reduce internal duplication`

**Labels:** `documentation`, `tech-debt`, `priority:P2`

Résumé FR : documentation parfois survendue, duplications entre installateur et moteur, modules devenus trop denses, `ulrm` en retrait.

## Body

### Summary

The functional surface grew faster than internal boundaries, tests and documentation. This issue tracks the reduction work: one source of truth per mechanism, and public claims limited to what tests demonstrate.

### Findings

- Oversold or false claims: “zero overhead”, “any Linux”, “100% rootless” (`README.md:6`, `README.md:38-44`) while eleven modules are sourced per invocation, GNU coreutils are assumed (`docs/architecture.md:171`) and system dependencies/privileged modes exist; format “v6.0” announced vs v5 in code (`README.md:76`, `bin/ulpm:9`); test suite described as covering repositories/dependencies/transactions with fakes (`docs/architecture.md:165`) beyond what `tests/run.sh` does; `--dry-run`, permissions syntax, exit codes and search semantics diverge from the CLI reference in places.
- Duplication: logging implemented four times (`bin/ulpm:11-28`, `lib/utils.sh:7-30`, `bin/ulrm:32-34`, `install.sh:18-38`); path fallbacks repeated per function, some producing `.../ulpm/ulpm/overrides`; desktop integration and completion duplicated between `install.sh` and libraries with different behaviour; module/command lists repeated in code, completions, README and reference.
- Density: `lib/manage.sh` 1,485 lines, `install.sh` 1,206, `lib/utils.sh` 1,042; `cmd_install` ≈ 349 lines (`lib/manage.sh:532-880`), `cmd_search` ≈ 250 lines. All modules share one global namespace (`bin/ulpm:115-123`) with implicit `declare -F` optional-dependency checks.
- Many masked failures: dozens of `|| true` and `2>/dev/null` in `lib/manage.sh` and `install.sh`; `sync_file`/`sync_dir` always report success (`lib/utils.sh:36-56`), weakening the durability story.
- `ulrm` is the least finished piece: placeholder publish targets (`bin/ulrm:23-27`), missing package not blocking (`bin/ulrm:72-92`), signature detection by grepping human output (`bin/ulrm:79-88`), `git pull || true` before publishing (`bin/ulrm:147-155`), unchecked `jq`/`rsync` dependencies.

### Acceptance criteria

- [ ] Public claims audited against tests; each guarantee in README/docs points to a test or is softened.
- [ ] Single implementations for logging, path resolution, desktop integration and completion; module/command lists defined once.
- [ ] `utils.sh` and `manage.sh` split by responsibility; `cmd_install`/`cmd_search` decomposed into testable steps.
- [ ] Masked failures reviewed: best-effort operations are named as such, durability failures are reported.
- [ ] `ulrm` refuses placeholder configuration, fails on missing packages, and uses a structured `ulpm` interface instead of grepping output.
- [ ] Scripts are executable in Git and formatting is homogeneous.
