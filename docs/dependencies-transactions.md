# Dependencies and transactions

ULPM resolves dependency graphs before installation and commits multi-package operations atomically.

## Declaring dependencies

Dependencies are declared in the manifest:

```json
{
  "dependencies": [
    "io.lpk.sdk",
    {"id": "io.lpk.runtime", "version": ">=2.0.0"},
    {"id": "io.lpk.locale", "version": "1.4.2"}
  ]
}
```

Three forms are accepted:

| Form | Meaning |
| :--- | :--- |
| `"io.lpk.sdk"` | Any installed version |
| `"io.lpk.sdk>=2.0.0"` | String constraint |
| `{"id": "...", "version": ">=2.0.0"}` | Object constraint |

For object constraints:

- `>=`, `<=`, `==`, `=`, `>`, `<` are supported.
- `==` is normalized to `=`.
- A version without an operator means equality (`1.4.2` becomes `=1.4.2`).
- An empty version means any version.

When packaging:

```bash
ulpm pack ./app app app_amd64.lpk 1.0.0 \
  --dependency io.lpk.sdk \
  --depends 'io.lpk.runtime>=2.0.0'
```

## Version comparison

ULPM defines one deterministic total order, identical on every host (no `dpkg`, `sort -V` or locale dependency):

1. Compare the Debian-style epoch numerically (`1:2.0` > `0:99`); a missing epoch is zero.
2. Tokenize the remainder into digit runs, letter runs and `~`; separators `.`, `-`, `+` and `_` are boundaries.
3. `~` sorts before end-of-string, which sorts before any other token.
4. Digit runs compare numerically; letter runs compare lexicographically with a fixed C locale.

Examples: `1.0~rc1 < 1.0 < 1.0a`, `1.0-2 > 1.0-1`, `1.10 > 1.9`, `1:0 > 0:99`, and `1.0+1 == 1.0_1`.

The same comparator is used by dependency resolution, index selection, revocation checks and downgrade policy. The test matrix lives in `tests/run.sh`.

For reproducible behavior across hosts, prefer simple versions such as `1.2.3`.

## Check installed dependencies

```bash
ulpm deps check <manifest.json|name|app_id>
```

Checks that every declared dependency is installed and version-compatible. Returns non-zero if anything is missing or mismatched.

Examples:

```bash
ulpm deps check ./meta/manifest.json
ulpm deps check io.lpk.firefox
```

`ulpm install` performs this check automatically for a package that declares dependencies. A missing dependency aborts the installation before any state change.

## Resolve an installation plan

```bash
ulpm deps resolve <app_id>
```

Reads verified repository indexes and prints a dependencies-first plan:

```text
Dependency installation plan (dependencies first):
  io.lpk.sdk 2.4.1 (arm64) from main [>=2.0]
  io.lpk.runtime 3.1.0 (all) from main [>=3.0,<=3.2]
  io.lpk.app 1.0.0 (all) from main [*]
```

Each plan entry is typed and immutable:

```text
(id, name, version, arch, repo, file, sha256, constraint,
 type, dependencies, runtime, runtime_abi)
```

Resolution behavior:

- Installed packages that satisfy every accumulated constraint are skipped.
- Every version constraint on the same ID is intersected; the newest version satisfying all of them is selected.
- An unsatisfiable intersection fails during resolution with a diagnostic listing the constraints, before anything is downloaded.
- Architecture must match the host or be `all`/`any`.
- A dependency cycle is reported and aborts resolution.
- Dependencies are ordered before their dependents.
- `--repo <name>` restricts every requested root and its whole dependency chain to that repository. A dependency available only elsewhere is an error, not a silent fallback.
- Without `--repo`, each root is resolved from the repository that provides it, and that repository is kept for its whole dependency chain. A repository added for one application does not silently supply its dependencies.

`deps resolve` is a planning command. Use `transaction install` or `repo install` to apply it.

## Transactions and recovery

```bash
ulpm transaction install [--repo <name>] <app_id> [app_id ...]
```

Example:

```bash
ulpm transaction install io.lpk.firefox io.lpk.vlc io.lpk.codecs
```

### What "atomic" means here

This is **not** a single state switch. Packages are committed sequentially, so an intermediate state is visible while the transaction runs. On failure, ULPM applies a compensating rollback from a durable snapshot and verifies the restored state. Call it *sequential commit with verified compensating rollback*, not strict atomicity.

### Phases

1. **Refresh**: update repository indexes unless `ULPM_SKIP_REPO_REFRESH=1`.
2. **Resolve**: build the complete dependencies-first plan (typed entries with version, repository, file, SHA-256 and intersected constraints) and detect cycles.
3. **Download**: fetch every package named by the plan into a cache workspace.
4. **Verify**: check SHA-256, signature/trust, and the signed manifest metadata (id, name, version, arch, type, dependencies, runtime, runtime_abi) against the plan entry and its constraint, plus installation-name collisions. The index is not consulted again to re-select a package.
5. **Snapshot**: copy the affected installed state into durable storage (see below) and record whether `installed.db` and the history directory existed.
6. **Journal**: write the snapshot metadata durably, validate it, then write the WAL entry.
7. **Commit**: install each package in order with `ULPM_TRANSACTION_ACTIVE=1`.
8. **Finalize**: make the committed state durable before removing the journal and snapshot.

Permission consent is not requested inside a transaction. Packages installed by a transaction keep no consent record; their first interactive run prompts, and a non-interactive run uses least privilege.

`SIGINT`, `SIGTERM` and `SIGHUP` trigger the same rollback path.

### Snapshot scope

The durable snapshot covers:

- Affected application directories under `ULPM_APPS_DIR`
- `installed.db`, including its **initial absence**
- 256px and 512px icons
- `.desktop` launchers
- The complete history directory, including files modified or deleted during the transaction
- Per-application consent records

Publisher pinning lives in `installed.db`, so it is covered by the database snapshot.

Explicitly outside this snapshot, with justification:

- `~/.var/app/<app_id>` application data: installation does not modify it.
- Permission overrides: installation does not modify them.
- Shared runtimes: they are installed by `ulpm runtime install`, not by this transaction.
- Repository indexes, trust stores and keys: not modified by package installation.

### `--repo`

`--repo <name>` constrains resolution of every requested root and its dependency chain to the named repository. It requires a valid repository name. Without it, each root's repository is kept for that root's dependency chain.

### After a crash

```bash
ulpm transaction recover
```

Recovery reads pending WAL entries and restores the recorded snapshot. Transactions also call recovery automatically before starting a new one.

Recovery is fail-closed:

- A missing, unreadable, out-of-root or corrupted snapshot/metadata is a loud error. The journal and snapshot are retained and new transactions are blocked.
- A rollback is only reported successful after the restored files have been compared with the snapshot.
- If rollback is interrupted, the snapshot survives and the next recovery repeats the idempotent restore.
- Journal and snapshot are removed only after a verified restore.
- An operator can explicitly abandon a journal (without rollback) with:

```bash
ulpm transaction abandon <journal.wal|txn-id>
```

Abandoned journals and snapshots are retained under `~/.local/state/ulpm/abandoned/` for inspection.

WAL location:

```text
~/.local/state/ulpm/wal/
```

Durable transaction snapshots:

```text
~/.local/state/ulpm/transactions/
```

Cache workspace (downloads only, safe to clean):

```text
~/.cache/ulpm/transactions/
```

Old journals that still point to a snapshot under the cache directory remain recoverable while that snapshot exists. New transactions never write snapshots there.

A rollback failure retains the snapshot and prints its path for manual recovery. Sync failures during snapshot, rollback or commit are errors, not silent success; if a journal removal cannot be made durable, ULPM warns and keeps the snapshot.

### Crash windows

Covered:

- Crash before the journal exists: no tracked state was mutated; an orphan snapshot can be discarded.
- Crash during commit: the journal and fully fsynced snapshot are recoverable; rollback is verified before the journal is removed.
- Crash during rollback: the snapshot survives and the next recovery repeats the idempotent restore.
- Crash after a verified rollback but before cleanup: recovery can run again without changing the restored result.

Not covered:

- Crash after the last package commit but before the journal is removed: recovery will roll back the whole transaction even though all packages were installed. This is fail-closed (no partial state is presented as valid) but can undo a logically completed install.
- Changes made to tracked directories by other processes or by hand during the transaction. Direct `ulpm install`/`ulpm remove` are refused while a recovery is pending, but ULPM cannot stop arbitrary external writers.
- Application data under `~/.var/app`, shared runtimes, repository indexes and permission overrides, which are outside the snapshot as listed above.

Snapshot files and directory entries are fsynced before the journal references them. `ulpm transaction abandon` runs under the same transaction lock as recovery and installation.

## Upgrade transactions

`ulpm upgrade` builds a transaction containing every repository-tracked application with a newer version. If the transaction fails, all upgrades are rolled back.

Standalone applications recorded with an HTTP(S) origin are re-fetched from their origin URL and installed individually.

## History and rollback

Before replacing an installed package, ULPM moves the old package into:

```text
~/.local/share/ulpm/history/
```

### List history

```bash
ulpm history
ulpm history io.lpk.firefox
```

History includes app ID, version, snapshot token and artifact name.

### Roll back

```bash
ulpm rollback <name|app_id>
```

Rollback:

1. Acquires the database lock.
2. Finds the newest snapshot for the app.
3. Verifies the historical package signature.
4. Enforces the publisher fingerprint pin.
5. Saves the current package as a new history entry.
6. Atomically replaces the installed LPK.
7. Updates `installed.db` and recreates the desktop launcher.

Because the current package is saved first, a rollback can itself be rolled back.

Rollback uses the most recent snapshot; there is no version selector. Repeated rollbacks walk backwards through retained history.

## Dependency troubleshooting

| Error | Meaning |
| :--- | :--- |
| `Missing dependency: <id>` | Dependency is not installed |
| `Dependency version mismatch` | Installed version does not satisfy the constraint |
| `Dependency '<id>' is neither installed nor available...` | No verified compatible repository provides it |
| `Dependency cycle detected at '<id>'` | Manifest graph is cyclic |
| `Resolve declared dependencies before installing...` | Use `deps resolve`/`transaction install` for the full chain |

## Related documents

- [CLI reference](cli-reference.md)
- [Repositories](repositories.md)
- [Configuration](configuration.md)
- [Troubleshooting](troubleshooting.md)
