# Security model

ULPM applies defense in depth: signed packages, pinned publishers, verified repository metadata, durable state changes and a Bubblewrap sandbox.

## Threat model

ULPM is designed to reduce the impact of:

- A tampered package or repository index
- A compromised package host or mirror
- An untrusted publisher key
- A malicious upgrade replacing a trusted application
- An interrupted or failed installation corrupting state
- An application accessing files or devices it did not declare

It is **not** a virtual machine, a kernel isolation boundary, or a defense against a compromised kernel, `bubblewrap`, or the host user account. Applications still run as your user; a kernel or sandbox escape can reach your data.

## Package signatures

### Trailer format

Every signed LPK ends with a 104-byte trailer:

```text
"ULPM_SIG"            8 bytes
Ed25519 public key   32 bytes
Ed25519 signature    64 bytes
```

The signature covers the SHA-256 digest of the entire package payload (everything before the trailer). The public key is embedded so packages are self-describing.

The legacy `LPK_SIG\0` trailer is still recognized for compatibility.

### Verification outcomes

| Result | Meaning | Default behavior |
| :--- | :--- | :--- |
| Valid + trusted | Signature verifies and key is in `trusted_keys/` | Accepted |
| Valid + untrusted | Signature verifies but key is not trusted | Rejected |
| Unsigned | No trailer | Rejected |
| Invalid | Corrupted or tampered | Rejected |

Strict mode is enabled by default (`ULPM_STRICT_SIGNATURES=1`). Only a deliberate combination of:

```bash
export ULPM_STRICT_SIGNATURES=0
export ULPM_ALLOW_UNSIGNED=1
```

allows unsigned packages. This is intended for local development, never for distribution.

Trust a publisher key explicitly:

```bash
ulpm trust release_key.pub
```

The trust store is:

```text
~/.config/ulpm/trusted_keys/
```

### Publisher pinning

The first successful installation records the package signer's fingerprint in `installed.db`:

```text
id|name|version|timestamp|origin|fingerprint
```

On upgrade and rollback, the new package's signer must match the pinned fingerprint. A mismatch aborts the operation with a supply-chain warning.

To accept an intentional key rotation:

```bash
ULPM_ALLOW_KEY_ROTATION=1 ulpm install new-version.lpk
```

Use this only after independently verifying the new key. It bypasses an important protection.

### App identity and direct-run

An `app_id` belongs to the publisher that installed it first. `installed.db` stores the signer fingerprint, and both installation and direct execution compare it:

- A different signer claiming an installed `app_id` is refused with an explicit publisher-conflict message.
- An installation name is owned by the `app_id` and publisher that installed it first. A different `app_id` or publisher cannot claim the same name; the error names both owners. The same `app_id` and publisher can replace its own installation, and an explicit `ULPM_ALLOW_KEY_ROTATION=1` rotation remains possible.
- Direct-run of a package whose `app_id` is not installed uses a temporary, isolated data directory that is removed on exit. It never touches `~/.var/app/<app_id>`.
- Direct-run of an installed `app_id` uses the persistent data directory only when both the `app_id` and the signer fingerprint match.
- An installed entry without a pinned fingerprint (legacy database) is refused for direct-run until it is reinstalled with a publisher.

### Trust model decisions

- **Generated keys are auto-trusted.** `ulpm keygen` and the default keypair add their public key to the local trust store. This is a local convenience: whoever owns the private key can sign, so it is not a statement about a remote publisher.
- **Personal keys count as trusted.** Verification accepts public keys from `trusted_keys/` and from the local `keys/` directory. The latter is the user's own key material, not a third-party trust decision.
- **Signed revocation, no expiry.** Repository indexes can revoke a publisher key or an exact package version; entries are scoped to the index signer and merged monotonically into a local store. There is still no CRL, online revocation service or key expiry. Manual removal of a `.pub` file from `trusted_keys/` (and `keys/` if applicable) also remains possible. Already installed applications stay pinned to their recorded fingerprint and are not uninstalled; updates signed by a revoked key or to a revoked version are blocked with an explicit message. Rotation is the explicit `ULPM_ALLOW_KEY_ROTATION=1` path above.
- **Signature domains are separated by verification path, not by a cryptographic tag.** Package signatures are a fixed 104-byte trailer over the payload digest; repository indexes use a detached signature file over `index.json`. The two verifiers are distinct and neither accepts the other's artifact. There is no shared "sign anything" command. A future format could add an explicit domain prefix, but that would require a new signature version.
- Repository keys are pinned by fingerprint when a repository is added; trusting a key for packages does not automatically trust it for a repository.

## Repository security

- `repo add` pins the Ed25519 public key by SHA-256 fingerprint.
- Every `repo update` verifies:
  - The pinned key file bytes and fingerprint
  - The detached signature over `index.json`
  - The index schema and package metadata
  - The mandatory `generated` timestamp, expiry/maximum age and monotone `sequence`
  - That a lower sequence, or an equal sequence with different bytes, is not a replay
- Signed revocations for publisher keys and exact package versions are merged into a monotone local store.
- Downloads are checked against the SHA-256 in the index.
- The downloaded manifest's ID and version must match the index entry.
- The package signature is verified before commit.
- Index and signature are published as one generation; a crash keeps the previous generation recoverable.
- The download base URL comes from the signed index or the locally pinned repository URL, never an unsigned cache file.
- HTTPS is required for remote repositories unless HTTP is explicitly opted into per repository with `--allow-http`.
- A failed update keeps the previous verified cached index.
- `repo remove` revokes the trusted key copy it added, or reports what remains trusted.

## Installation pipeline

`ulpm install` and transactions perform, in order:

1. Resolve the target and download/copy it to a private staging file.
2. Verify the package signature and trust.
3. Extract and validate the JSON manifest.
4. Validate app ID, name, version, executable path and architecture.
5. Check declared dependencies.
6. Check the publisher fingerprint pin.
7. Refuse symlinked app directories, package files, icons and launchers.
8. Stage the package, update the database through an atomic rename, then move the old package to history.
9. Sync data and release the lock.

Failures restore the previous package and database entry. Multi-package transactions commit packages sequentially and use a durable WAL plus a verified compensating snapshot rollback; they are not a single atomic state switch. Recovery refuses to proceed when the snapshot or metadata is missing or corrupt, and only removes the journal after the restore has been verified.

## Sandbox

Application and rootfs execution use Bubblewrap. When Bubblewrap is unavailable or user namespaces are disabled, ULPM refuses to run rather than silently degrading.

```bash
ULPM_UNSAFE_NO_SANDBOX=1 ulpm run app
```

This override prints a warning and runs without isolation. Use it only for debugging.

### Default isolation (app mode)

| Resource | Default |
| :--- | :--- |
| User, PID, UTS, cgroup namespaces | New |
| Capabilities | All dropped |
| `/usr`, `/lib`, `/bin`, `/sbin` | Read-only host bind (or shared runtime) |
| `/sys` | Read-only |
| `/proc`, `/dev` | Fresh instances; private `/dev/shm` unless granted |
| `/tmp`, `/run`, `/var/tmp` | Private tmpfs |
| Application payload | Read-only at `/app` |
| Home | `~/.var/app/<app_id>/home` mapped to `$HOME` |
| `~/.config`, `~/.local/share`, `~/.cache` | Per-app directories |
| Network | Shared only if `permissions.network` is true |
| GPU/audio/input | Per permissions |
| Removable media, system D-Bus, framebuffer | Only when explicitly granted |
| Session D-Bus | Filtered by `xdg-dbus-proxy` when available |
| Seccomp | Applied with `--strict` when a filter is present |
| Environment | Whitelist only |

Manifest permissions are requests, not grants: the user consents at install (interactive) or first run, and non-interactive runs without consent get the least-privilege defaults. Consent records live under `~/.config/ulpm/consents/`.

### Package path confinement

Paths taken from a package or its manifest are confined to the mounted payload:

- The manifest must be a regular file inside the package mount; a symlinked manifest is refused.
- `root` must be a real directory, not a symlink, and must resolve inside the package mount. A SquashFS containing `root -> /home/<user>` is rejected instead of exposing the host home.
- The selected entry point must resolve inside the payload directory.
- `runtime`, its version and `runtime_abi` are single path components. Values containing `/`, `..` or an absolute path are rejected rather than used to build a runtime path.

Verification and execution use the same bytes: ULPM copies the package to a private file, verifies that copy, then mounts or extracts that copy. Substituting the original package path after verification does not change what is executed.

These checks do not defend against a process running as the same user that can modify ULPM's private cache directory; that is inside the trust boundary described above.

### Rootfs mode

Rootfs packages mount their image as `/` inside the sandbox, bind the app data home, a private `/tmp`, and selected host sockets/devices only when consented. The host filesystem is not visible except for explicit binds (Downloads, removable media, input, GPU, audio, system D-Bus).

### Environment whitelist

Only display, locale, theme, audio, GPU and desktop-session variables are forwarded. Arbitrary host environment variables, including secrets and tokens, are not exposed to applications.

### Filesystem permissions

```json
{
  "permissions": {
    "filesystem": {
      "home": "isolated",
      "downloads": "read-write",
      "custom": [
        {"path": "/home/user/Projects", "mode": "read"}
      ]
    }
  }
}
```

- `home`: `isolated` (default), `read`, `read-write`
- `downloads`: `none` (default), `read`, `read-write`
- `removable`: `none` (default), `read`, `read-write`
- `custom[].path`: absolute host path, resolved and checked against a sensitive-path denylist (equality, ancestors and descendants, ULPM state, `~/.var/app`, keyrings); sources under `/proc`, `/sys`, `/dev` or `/run` are refused
- `custom[].mode`: `read`/`ro` or `read-write`/`rw`; anything else is rejected

`--bind <host>:<dest>` adds an ad-hoc bind. Destinations are validated, and the resolved source is subject to the same denylist. Unknown modes never become read-write.

## Network

Network isolation is on when `permissions.network` is false. When enabled, the sandbox shares the host network and binds only resolver and CA files needed for TLS.

Rootfs mode uses the same rule. `--offline`/`--no-net` forces isolation; `--net` re-enables it for the run.

## D-Bus

When `xdg-dbus-proxy` is available:

- A private proxy socket is created per run.
- Only namespaces in `permissions.dbus.session.talk` are allowed to be talked to.
- Names in `permissions.dbus.session.own` may be owned.
- The proxy socket replaces the session bus in the sandbox.

When the proxy is unavailable, there is no session bus unless the user explicitly opts in with `--dbus-unfiltered` or `ULPM_DBUS_UNFILTERED=1`. A manifest cannot select that mode itself, and invalid manifest `talk`/`own` rules abort the run rather than widening access. `--strict` removes the session bus entirely.

The system bus socket is bind-mounted only when `permissions.dbus.system` is granted. System services still enforce their own PolicyKit and D-Bus policies; the sandbox does not grant additional system privileges.

## Graphics, audio and devices

| Permission | Exposes |
| :--- | :--- |
| `gpu` | `/dev/dri`, NVIDIA devices, Vulkan/GLVND data |
| `audio` | `/dev/snd`, PulseAudio/PipeWire sockets |
| `gui` | X11/Wayland sockets and display environment |
| `devices.input` | `/dev/input`, `/dev/uinput`, joysticks |
| `devices.hidraw` | `/dev/hidraw*` |
| `devices.usb` | `/dev/bus/usb` |
| `devices.kvm` | `/dev/kvm` |

X11 does not provide per-window isolation: an application with the X11 socket can observe or inject input into other X11 clients. Prefer Wayland where possible.

Electron/Chromium applications are started with their internal sandbox disabled flags (`--no-sandbox`, `--disable-setuid-sandbox`) because nested sandboxing is unreliable under Bubblewrap. Bubblewrap still provides the outer isolation boundary.

## Seccomp

ULPM does not ship a precompiled BPF filter. `--strict` applies one only if you provide it:

```text
~/.config/ulpm/seccomp/default.bpf
```

Override with `ULPM_SECCOMP_FILTER`. Without a readable filter, no seccomp filter is applied; `--strict` still enforces its full capability ceiling (no network, D-Bus, audio, input, GPU, media, shared memory or custom binds, X11 off, Wayland allowed).

## Secrets

- `ulpm.conf` is mode `0600`.
- `installed.db` and private keys are mode `0600`.
- Key and trust directories are mode `0700`.
- `GITHUB_TOKEN` is read from the environment or `ulpm.conf`.
- GitHub credentials are only attached to HTTPS GitHub hosts (and `*.githubusercontent.com`). Redirects are followed one hop at a time, so a redirect to another host is requested without the credential. Tokens are passed to `curl` through a private config file, not on the command line.
- `ulrm` uses ephemeral git configuration from the environment for GitHub pushes. It never writes the token into `.git/config`, git arguments or logs, and it resets a token-bearing remote URL left by older versions.
- Application sandboxes do not inherit tokens or arbitrary environment variables.

## Recommendations

1. Keep strict signatures enabled.
2. Distribute publisher keys through a separate trusted channel.
3. Use one release key per publisher and keep it offline.
4. Serve repositories over HTTPS.
5. Install `xdg-dbus-proxy` and `bubblewrap`; optionally provide a seccomp profile.
6. Prefer Wayland over X11 for graphical applications.
7. Review `ulpm permissions <app>` after installing.
8. Use `--offline` for applications that do not need the network.
9. Do not set `ULPM_UNSAFE_NO_SANDBOX=1` or `ULPM_ALLOW_KEY_ROTATION=1` in your shell profile.
10. Rebuild repository indexes and verify signatures before publishing.

## Reporting vulnerabilities

Do not open a public issue for a security vulnerability. Follow the process in [SECURITY.md](../SECURITY.md).

## Related documents

- [Permissions](permissions.md)
- [LPK format](lpk-format.md)
- [Repositories](repositories.md)
- [Configuration](configuration.md)
