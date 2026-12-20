# Repositories

A ULPM repository is a static directory containing signed index metadata and `.lpk` packages. There is no repository daemon or database service.

## Layout

```text
repository/
  index.json
  index.json.sig
  release_key.pub
  example_amd64.lpk
  other_arm64.lpk
```

The index lists packages by ID and architecture and includes each package's SHA-256. The signature is a detached Ed25519 signature over `index.json`.

The index also carries:

- `generated`: mandatory creation timestamp.
- `sequence`: monotone generation number, incremented by `ulpm repo index`.
- `expires` (optional): explicit expiry timestamp. Without it, indexes older than `ULPM_INDEX_MAX_AGE_DAYS` (default 30) are refused.
- `base_url` (optional): signed download base. It is validated against the repository's transport policy on every read (including cached indexes): HTTPS for remote repositories unless HTTP was explicitly opted into, and never a remote URL for a local repository. Otherwise ULPM uses the repository URL pinned in local configuration, never an unsigned cache file.
- `revocations`: signed key fingerprints and package versions to refuse.

A valid signature is not enough: an old signed index is rejected by the sequence check, and an expired index is refused by default. `generated` and `expires` must be strict absolute UTC timestamps (`YYYY-MM-DDTHH:MM:SSZ`); relative expressions are rejected. The validity window is capped by `ULPM_INDEX_MAX_VALIDITY_DAYS` (default 366, hard maximum 3650).

## Create a repository

### 1. Create a publisher key

```bash
ulpm keygen release_key
```

Keys are stored in:

```text
~/.config/ulpm/keys/release_key.priv
~/.config/ulpm/keys/release_key.pub
```

### 2. Sign packages

`ulpm pack` signs with the default key. To use the release key:

```bash
ulpm sign example_amd64.lpk ~/.config/ulpm/keys/release_key.priv
```

Every package in the repository must be signed. The repository index itself is signed separately.

### 3. Build the index

```bash
ulpm repo index ./repo-packages ~/.config/ulpm/keys/release_key.priv
```

This creates or replaces:

```text
repo-packages/index.json
repo-packages/index.json.sig
```

Rules:

- Only `*.lpk` files in the directory are indexed.
- Invalid or unreadable LPKs are skipped with a warning.
- The index must contain one version per `id|arch`.
- Packages are sorted by `id` and `arch` for deterministic output.
- Each rebuild increments `sequence` from the previous `index.json` (starting at 1). Keep the previous index: losing it restarts at 1 and clients that stored a higher sequence will reject the repository until re-added.
- `ULPM_REPO_BASE_URL` adds a signed `base_url`; `ULPM_REPO_INDEX_EXPIRES` adds a signed `expires`.
- A `revocations.json` file in the package directory is embedded in the signed index.
- The public key used to verify the repository must be distributed separately.

Copy the public key into the repository directory for convenience:

```bash
cp ~/.config/ulpm/keys/release_key.pub ./repo-packages/
```

## Add a repository

```bash
ulpm repo add <name> <url> <public-key.pub>
```

Examples:

```bash
ulpm repo add local ./repo-packages ./repo-packages/release_key.pub
ulpm repo add myrepo https://repo.example.com/ulpm ./release_key.pub
```

What `repo add` does:

1. Validates the repository name and Ed25519 public key.
2. Stores the public key at `~/.config/ulpm/repos/<name>.pub`.
3. Records its SHA-256 fingerprint in `~/.config/ulpm/repos/<name>.json`.
4. Downloads and verifies `index.json` and `index.json.sig` (signature, schema, freshness, sequence).
5. Adds the publisher key to the LPK trust store.
6. Updates the cached index and records its sequence.

A repository name must match `[A-Za-z0-9][A-Za-z0-9._-]{0,63}` and cannot contain `..`.

### HTTPS and local repositories

| URL form | Supported |
| :--- | :---: |
| `https://...` | Yes |
| `http://...` | Only with explicit `--allow-http` per repository |
| Absolute local directory | Yes |
| `./relative` or `../relative` | Yes |
| `file://...` | Yes |

Plain HTTP is refused unless the repository is added with:

```bash
ulpm repo add myrepo http://repo.example.com/ulpm ./release_key.pub --allow-http
```

The opt-in is stored per repository and a warning is printed. Local repositories must already contain `index.json` and `index.json.sig`. Missing files cause `repo add` to fail.

### Anti-replay and freshness

ULPM stores the last accepted `sequence` and index SHA-256 in the repository configuration. On every verify:

- a lower sequence is rejected as a possible replay;
- an equal sequence is accepted only with identical index bytes;
- an index without a sequence is rejected. One-time migration for an existing repository:

```bash
ulpm repo update <name> --adopt-legacy-index
```

This explicitly pins the current index as the baseline. Without it, old indexes are never accepted silently.

An index whose `generated` timestamp is in the future, older than the maximum age, or past its `expires` timestamp is refused.

### Revocation

Signed indexes may contain:

```json
{
  "revocations": {
    "keys": ["<sha256 fingerprint>"],
    "packages": [{"id": "io.lpk.example", "version": "1.0.0", "arch": "all"}]
  }
}
```

Every revocation is scoped to the fingerprint of the key that signed the index (the issuer). A repository can therefore revoke only packages published by that same issuer; an entry naming another publisher's key or package has no effect. Key revocations apply only when the issuer and the revoked key are the same fingerprint.

Revocations are merged into `~/.config/ulpm/revoked.json` (mode `0600`, format 2) and are monotone: a later index that omits an entry does not un-revoke it, and replaying an older index is rejected by the sequence check. Architecture aliases are normalized (`x86_64` = `amd64`) and versions are compared canonically, preserving epoch (`:`) and `~`. Installing or running a revoked key/version is refused. Already installed applications are not silently removed; their updates are blocked with an explicit message.

Inspect or locally cancel revocations:

```bash
ulpm revocations list
ulpm revocations clear --issuer <fingerprint>
ulpm revocations clear --all
```

Legacy unscoped entries from the old store format are retained for inspection but are **not enforced**, because their issuer is unknown. Re-publish them from an authorized index if they are still needed.

`repo remove` also revokes the trusted key copy it added, unless the same key is still used by another configured repository or exists as a personal key; in those cases it says what remains trusted.

## Manage repositories

```bash
ulpm repo list
ulpm repo update [name]
ulpm repo verify [name]
ulpm repo enable <name>
ulpm repo disable <name>
ulpm repo remove <name>
ulpm repo search <query>
ulpm repo install <app-id> [repository]
```

- `update` fetches and verifies indexes for enabled repositories. A failed repository keeps its previous cached index. `--adopt-legacy-index` is the explicit one-time migration for indexes without a sequence.
- `verify` re-checks cached indexes against pinned keys, freshness and sequence.
- `enable`/`disable` toggle participation in updates, searches, installs and upgrades. A disabled repository is skipped entirely (its cached index is kept but not used).
- `remove` deletes the configuration, pinned key and cached index, and revokes the trusted key copy it added (reporting anything that remains trusted).
- `search` refreshes indexes and searches cached metadata.
- `install` delegates to the transaction engine.

Top-level shortcuts:

```bash
ulpm update [name]
ulpm refresh [name]
```

## Install from a repository

```bash
ulpm install firefox
ulpm install io.lpk.firefox --repo myrepo
ulpm repo install io.lpk.firefox myrepo
```

Resolution behavior:

- The package ID or name is matched against enabled repository indexes.
- The highest compatible version wins across repositories.
- `--repo` restricts the search to one repository.
- The package is downloaded, its SHA-256 is checked against the index, then normal signature, dependency and publisher-pin checks run.

`ulpm upgrade` uses the same indexes to find newer versions of repository-tracked applications.

## Search output

```bash
ulpm repo search blender
```

Prints matching entries from cached indexes:

```text
ID                               NAME                   VERSION      ARCH     [REPO]
io.lpk.blender                   blender                4.2.1        amd64    [myrepo]
```

`ulpm search <query>` also queries GitHub releases and APT on Debian-like systems and offers an interactive installation menu.

## Repository key pinning

The repository key is pinned by fingerprint in `<name>.json`. On every update and verification:

- The presented public key must match the pinned file byte-for-byte.
- Its SHA-256 fingerprint must match `key_fingerprint_sha256`.
- The detached signature must verify over the exact `index.json` bytes.

To rotate a repository key:

```bash
ulpm repo remove myrepo
ulpm repo add myrepo https://repo.example.com/ulpm new_release_key.pub
```

This is intentionally explicit. Removing and re-adding trusts the new key.

This repository pin is separate from the per-application publisher pin stored in `installed.db`. Upgrading an installed app also requires the package signer to match the original publisher unless `ULPM_ALLOW_KEY_ROTATION=1` is set.

## Hosting

Any static HTTP server can host a repository. Example nginx location:

```nginx
location /ulpm/ {
    root /var/www;
    autoindex off;
    types {
        application/json json;
        text/plain sig;
        application/octet-stream lpk;
    }
}
```

Requirements:

- `index.json` and `index.json.sig` must be served unchanged.
- Package filenames must match the `file` field in the index.
- HTTPS is the default for remote repositories. HTTP requires an explicit per-repository `--allow-http` opt-in and a warning.
- Do not rewrite or compress `index.json` in a way that changes its bytes.
- Keep `index.json` fresh: clients reject expired or stale indexes and replayed sequences.

GitHub Pages works well: put the repository contents on a branch or in `/docs`, and use:

```text
https://<owner>.github.io/<repo>/
```

## `ulrm` repository manager

`ulrm` automates a local repository and publishing.

### Configuration

Set these environment variables as needed:

| Variable | Default |
| :--- | :--- |
| `REPO_NAME` | `myrepo` |
| `REPO_DIR` | `~/ulpm-repo` |
| `PACKAGES_DIR` | `$REPO_DIR/packages` |
| `KEY_NAME` | `release_key` |
| `KEY_DIR` | `~/.config/ulpm/keys` |
| `PUBLISH_METHOD` | `github` (`local`, `rsync`, `github`) |
| `REMOTE_PATH` | `user@server:/var/www/ulpm/` |
| `GITHUB_REPO` | `your-user/ulpm-packages` |
| `GITHUB_BRANCH` | `gh-pages` |
| `GITHUB_TOKEN` | empty (uses `gh`/git credentials otherwise) |

### Workflow

```bash
ulrm init
ulrm add ./example_amd64.lpk ./other_arm64.lpk
ulrm rebuild
ulrm publish
```

| Command | Description |
| :--- | :--- |
| `init` | Create the repository and generate the release key if missing |
| `add <files>` | Copy packages and sign unsigned ones with the release key (uses the structured `ulpm verify` verdict) |
| `rebuild`, `index` | Rebuild and sign `index.json`, refresh the public key |
| `publish` | Re-verify every package and the index, then publish using `PUBLISH_METHOD` |
| `help` | Show usage |

`publish` is fail-closed: it verifies the index signature, each indexed SHA-256, every package's structured `ulpm verify` verdict and target configuration before shipping. Placeholder targets (`your-user/...`, `user@server:...`) and option-like paths are refused. `KEY_NAME` must be a single safe path component, and `add` fails if no package was actually added.

Publishing modes:

- `local`: leaves the repository in `$PACKAGES_DIR` and prints the `ulpm repo add` command.
- `rsync`: mirrors the packages to `REMOTE_PATH` (validated, passed after `--`).
- `github`: publishes to a validated GitHub Pages branch and prints the public URL.

Manual equivalent:

```bash
ulpm repo index "$PACKAGES_DIR" "$KEY_DIR/$KEY_NAME.priv"
ulpm repo add "$REPO_NAME" "$PACKAGES_DIR" "$PACKAGES_DIR/$KEY_NAME.pub"
```

## Private repositories

A repository is just static files. For private HTTPS access, use your web server's authentication or a token-bearing proxy. ULPM's `curl` requests do not currently provide repository-specific authentication headers; for GitHub release downloads, `GITHUB_TOKEN` is used.

## Troubleshooting

| Error | Likely cause |
| :--- | :--- |
| `Repository index, signature, or pinned key missing` | Files absent or wrong URL |
| `Pinned repository key fingerprint mismatch` | Key changed without re-adding the repository |
| `Repository index signature verification failed` | `index.json` was modified after signing |
| `Repository index schema invalid` | Wrong format, duplicate `id|arch`, invalid fields, missing `generated` |
| `index has no sequence number` | Legacy index: run `ulpm repo update <name> --adopt-legacy-index` once |
| `index sequence ... older` / `reuses sequence` | Replayed or non-monotone index; re-publish a newer sequence |
| `index expired` / `older than ... day(s)` | Rebuild and publish a fresh signed index |
| `publisher key is revoked` / `version is revoked` | The signed index revoked this key or package version |
| `Could not update repository` | Network error; previous cached index is retained |
| `No matching packages found` | No enabled index contains the package |

See [Troubleshooting](troubleshooting.md).

## Related documents

- [Configuration](configuration.md)
- [Security model](security.md)
- [Packaging](packaging.md)
- [Dependencies and transactions](dependencies-transactions.md)
