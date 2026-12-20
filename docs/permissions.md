# Permissions and sandbox

ULPM runs applications with Bubblewrap (`bwrap`), unprivileged user namespaces, dropped capabilities and a declarative permission model.

## Isolation model

Every application gets:

- A new UTS, PID and (where possible) cgroup namespace
- `--cap-drop ALL`
- A read-only `/usr`, `/bin`, `/lib`, `/lib64` host base (or a shared runtime)
- A private `/tmp`, `/run` and `/var/tmp`
- A read-only `/sys`
- A filtered session D-Bus connection when `xdg-dbus-proxy` is available
- A dedicated persistent data directory under `~/.var/app/<app_id>`

Host paths are only exposed when the manifest or an explicit compatibility profile requests them and the user has consented. Least-privilege defaults are: no network, no GPU/audio/GUI, no input devices, an isolated home, no Downloads or removable-media access, no system D-Bus, a private `/dev/shm`, and no framebuffer.

If Bubblewrap is missing or user namespaces are disabled, ULPM refuses to execute the application. The explicit override is:

```bash
ULPM_UNSAFE_NO_SANDBOX=1 ulpm run <target>
```

This disables isolation and should only be used for trusted software.

## Effective permissions

The effective permissions are built in layers:

```text
package manifest
      ↓ deep merge
~/.config/ulpm/overrides/<app_id>.json
      ↓ normalize + optional named compatibility profile
requested permissions
      ↓ user consent (install prompt or first run)
granted permissions
      ↓ CLI kill switches (reduce only)
effective sandbox
```

Inspect the result:

```bash
ulpm permissions <app>
```

The output shows the requested set, the granted set (or none), the publisher fingerprint, the compatibility profile and whether local overrides are active.

### Consent

A manifest cannot grant itself permissions. The requested set is presented to the user:

- `ulpm install` prompts when it runs in an interactive terminal. `--accept-permissions` grants the requested set without prompting.
- Multi-package transactions never prompt; consent is deferred to the first run.
- At first run, if no matching consent exists, ULPM prompts in an interactive terminal. Without a terminal it runs with the least-privilege defaults, never with the manifest's requested set.
- Consent is tied to the application ID, the publisher fingerprint and a hash of the exact requested permission set. Changing the publisher or widening permissions requires a new consent.
- The prompt shows the publisher fingerprint, every requested capability (including D-Bus `talk` and `own` rules, default D-Bus grants, GUI/X11 implications), the resolved Downloads target and, for rootfs packages, the execution mode. Package-controlled strings are rendered with control characters escaped.
- Records live in `~/.config/ulpm/consents/<app_id>.json` (directory `0700`, files `0600`, atomic writes). They are outside an isolated application home and masked from an application that is granted the host home.

```bash
ulpm permissions grant <app>    # grant the current requested set
ulpm permissions revoke <app>   # remove consent; next run prompts or uses least privilege
ulpm permissions reset <app>    # reset permission overrides (not consent)
```

Applications installed before consent support keep working: their next interactive launch shows the prompt, and a non-interactive launch gets least privilege until consent is granted. Nothing is grandfathered silently.

## Manifest permissions

```json
{
  "permissions": {
    "network": false,
    "audio": false,
    "gui": false,
    "gpu": false,
    "filesystem": {
      "home": "isolated",
      "downloads": "none",
      "removable": "none",
      "custom": [
        {"path": "/data/projects", "mode": "read-write"},
        {"path": "/srv/shared-data", "mode": "ro"}
      ]
    },
    "devices": {
      "dri": false,
      "input": false,
      "hidraw": false,
      "usb": false,
      "kvm": false,
      "framebuffer": false
    },
    "dbus": {
      "session": {
        "talk": ["org.freedesktop.Notifications"],
        "own": ["org.example.App.*"]
      },
      "system": false
    },
    "ipc": {
      "shared_memory": false
    }
  }
}
```

Every key is optional. Missing keys mean denied (`false` / `none` / `isolated`). A manifest may also name a compatibility profile with `"compat_profile": "desktop-compat"`; the profile is shown to the user and still requires consent.

### Home directory

| Value | Behavior |
| :--- | :--- |
| `isolated` (default) | `$HOME` is `~/.var/app/<app_id>/home` |
| `read` / `ro` | Host `$HOME` is mounted read-only |
| `read-write` / `rw` | Host `$HOME` is mounted read-write |

Unknown values are rejected. Even when the host home is shared, `~/.config/ulpm` (keys, repositories, consent records) is masked inside the sandbox.

Even in isolated mode, these subdirectories are persistent:

```text
~/.var/app/<app_id>/home
~/.var/app/<app_id>/config    -> $HOME/.config
~/.var/app/<app_id>/data      -> $HOME/.local/share
~/.var/app/<app_id>/cache     -> $HOME/.cache
```

### Downloads

ULPM detects the host Downloads directory through `xdg-user-dir DOWNLOAD`, `~/.config/user-dirs.dirs`, then common localized names. It never falls back to the whole home directory: if no valid Downloads directory exists, no Downloads path is exposed. A symlinked Downloads target is resolved, checked against the sensitive-path denylist, and the resolved path is shown in the consent prompt.

| Value | Behavior |
| :--- | :--- |
| `none` (default) | No Downloads bind |
| `read-write` / `rw` | Read-write bind of the host Downloads directory |
| `read` / `ro` | Read-only bind |

In isolated home mode, ULPM creates `Downloads` and `Téléchargements` symlinks inside the guest home pointing to the exposed directory name.

### Custom filesystem binds

Each entry has:

```json
{"path": "/absolute/host/path", "mode": "read-write"}
```

- `mode: "ro"` or `"read"` mounts read-only.
- `mode: "rw"` or `"read-write"` mounts read-write.
- Any other mode is rejected; it never becomes read-write.
- The host path must exist.
- The destination is the same absolute path inside the sandbox.
- Destinations under system prefixes are rejected: `/proc`, `/sys`, `/dev`, `/run`, `/etc`, `/usr`, `/bin`, `/sbin`, `/lib*`, `/boot`, `/var`, `/root` and `/opt`.
- Paths containing `..` segments are rejected.
- The resolved source is refused if it is, contains or is inside a sensitive path. The denylist includes `~/.ssh`, `~/.gnupg`, keyrings, ULPM state (data, config, cache, state, apps, runtimes, keys, overrides, consent, database), `~/.var/app`, package-manager credentials and browser profiles. Descendants and ancestors are refused too, including through an innocently named symlink.
- Any source that resolves under `/proc`, `/sys`, `/dev` or `/run` is refused, including aliases such as `/var/run`.

### Devices

| Key | Device |
| :--- | :--- |
| `dri` | `/dev/dri` |
| `input` | `/dev/input`, `/dev/uinput`, joystick devices |
| `hidraw` | `/dev/hidraw*` |
| `usb` | `/dev/bus/usb` |
| `kvm` | `/dev/kvm` |
| `framebuffer` | `/dev/fb0` |

All device entries default to `false`. `/run/udev` is exposed read-only when present. `/dev/shm` is a private tmpfs unless `ipc.shared_memory` is granted.

GPU permission also exposes `/usr/share/vulkan`, `/usr/share/glvnd` and NVIDIA device nodes. Audio permission exposes `/dev/snd` and the PulseAudio/PipeWire sockets.

### Removable media

`filesystem.removable` controls `/media`, `/run/media` and `/mnt`:

| Value | Behavior |
| :--- | :--- |
| `none` (default) | Not exposed |
| `read` / `ro` | Read-only |
| `read-write` / `rw` | Read-write |

### D-Bus

Session D-Bus is only wired when GUI access is enabled; `--no-gui` leaves the application without a session bus. The system bus is only exposed when `permissions.dbus.system` is granted.

When `xdg-dbus-proxy` is installed and a session bus is available, ULPM starts a filtered proxy and grants:

- The application's own namespace (`<app_id>.*`), except for system namespaces such as `org.freedesktop*`, `org.gnome*`, `org.kde*`, `org.mpris*` and `com.canonical*`
- `org.mpris.MediaPlayer2.*`
- `org.freedesktop.Notifications`
- `org.freedesktop.ScreenSaver`
- `org.freedesktop.PowerManagement.Inhibit`
- `org.freedesktop.portal.Desktop`
- `org.freedesktop.portal.Documents`
- `org.kde.StatusNotifierWatcher`
- Additional `permissions.dbus.session.talk` and `own` rules
- Extra rules from `ULPM_DBUS_EXTRA`

Fail-closed behavior:

- Manifest `talk`/`own` rules are validated before the proxy starts. An invalid rule aborts the run; it never falls back to a wider bus.
- If the proxy is missing or fails to start, there is **no** session bus. The only exception is an explicit user opt-in to unfiltered access: `--dbus-unfiltered` or `ULPM_DBUS_UNFILTERED=1`.
- A manifest cannot select unfiltered access by itself. Session mode only exposes the host bus at a distinct path when the user explicitly opted in.
- `--strict` removes the session bus entirely, including the unfiltered opt-in.

## Runtime profiles

Named compatibility profiles are explicit and are part of the requested set (so they are shown and consented to). They are applied after manifest/override normalization and before individual kill switches.

| Profile | Effect |
| :--- | :--- |
| `desktop-compat` (`--desktop`) | Network, GPU, audio, GUI, DRI, input, Downloads read-write, removable media read-only |
| `gaming` (`--gaming`) | Network, GPU, audio, GUI, DRI, input, hidraw, USB, Downloads read-write |
| `strict` (`--strict`) | Ceiling applied to app and rootfs modes: no network, no session or system D-Bus, no custom binds, no `/media`, `/run/media`, `/mnt`, no shared `/dev/shm`, no audio, no input/hidraw/USB/KVM, no GPU/DRI, no framebuffer, home isolated, Downloads off; X11 off, Wayland allowed, IPC namespace unshared |

Use `--compat <profile>` to select a named profile explicitly. Unknown names are rejected.

Individual flags:

| Flag | Effect |
| :--- | :--- |
| `--offline`, `--no-net` | Network off |
| `--net` | Network on (still requires consent for network access) |
| `--no-gpu` | GPU and DRI off |
| `--no-audio` | Audio off |
| `--no-gui` | GUI off; IPC unshared |
| `--no-input` | Input devices off |
| `--dbus-unfiltered` | Explicitly allow an unfiltered session bus if no proxy is available (never in `--strict`) |

CLI flags take precedence over profiles. Kill switches can only reduce what was granted; they never add a permission. For example, `--gaming --no-audio` keeps gaming device access but disables audio.

## Seccomp

ULPM does not ship a seccomp BPF filter. In `--strict` mode it applies one only when you provide it at:

```text
~/.config/ulpm/seccomp/default.bpf
```

Override the path with `ULPM_SECCOMP_FILTER`. If the file is absent, no seccomp filter is applied; the other `--strict` restrictions still apply.

## Environment

ULPM clears the environment and re-exposes a whitelist:

```text
HOME USER LOGNAME LANG LANGUAGE LC_ALL TZ TERM COLORTERM
DISPLAY XAUTHORITY WAYLAND_DISPLAY
XDG_SESSION_TYPE XDG_CURRENT_DESKTOP XDG_SESSION_DESKTOP DESKTOP_SESSION
XDG_RUNTIME_DIR PULSE_SERVER PIPEWIRE_RUNTIME_DIR
GDK_BACKEND GDK_SCALE GDK_DPI_SCALE GTK_THEME
QT_QPA_PLATFORM QT_QPA_PLATFORMTHEME QT_SCALE_FACTOR QT_AUTO_SCREEN_SCALE_FACTOR
XCURSOR_THEME XCURSOR_SIZE SDL_VIDEODRIVER MOZ_ENABLE_WAYLAND
ELECTRON_OZONE_PLATFORM_HINT DRI_PRIME
__GLX_VENDOR_LIBRARY_NAME __NV_PRIME_RENDER_OFFLOAD__ VK_LAYER_NV_optimus
VK_ICD_FILENAMES VK_DRIVER_FILES LIBVA_DRIVER_NAME MESA_LOADER_DRIVER_OVERRIDE
RECALBOX_SYSTEM_DIR CONTROLLER_CONFIG SDL_JOYSTICK_DEVICE
```

Additional variables are set explicitly:

```text
PATH=/app/bin:/app/usr/bin:/app:/usr/bin:/bin
LD_LIBRARY_PATH=/app/lib:/app/usr/lib:/app/lib64:/app/usr/lib64:...
XDG_CONFIG_HOME=$HOME/.config
XDG_DATA_HOME=$HOME/.local/share
XDG_CACHE_HOME=$HOME/.cache
XDG_DATA_DIRS=/app/share:/app/usr/share:/usr/share:/usr/local/share
```

## Rootfs packages

A rootfs package (`type: rootfs|distro|os` or a detected `/etc` + `/usr` tree) uses a host-root namespace:

- The rootfs is mounted read-only at `/`
- `~/.var/app/<app_id>/home` is mounted at `$HOME`
- `~/.var/app/<app_id>/tmp` is mounted at `/tmp`
- The host Downloads directory is mounted only when granted
- `/media`, `/run/media`, `/mnt`, the system D-Bus socket, shared `/dev/shm` and `/dev/fb0` are exposed only when the corresponding capability is granted
- Network, GPU, audio, GUI and input can still be disabled with runtime flags

Rootfs execution is intended for complete desktop or retro-gaming environments and has a broader host integration surface than application mode. Treat rootfs bundles as high-trust software.

## Overrides

Overrides are small JSON fragments owned by the user. They never modify the package, and they are still subject to consent: widening an override changes the requested hash and triggers a new prompt.

```bash
ulpm override firefox --no-net
ulpm override blender --share-home
ulpm override retroarch --gaming
ulpm override myapp permissions.devices.kvm=true
ulpm permissions reset myapp
```

The override file is:

```text
~/.config/ulpm/overrides/<app_id>.json
```

Example content:

```json
{
  "permissions": {
    "network": false,
    "filesystem": {
      "downloads": "read"
    }
  }
}
```

Delete the file or run `ulpm permissions reset <app>` to return to package defaults.

## Security caveats

- X11 has no strong per-window isolation; `--no-gui` is the only reliable display boundary.
- GPU access and shared `/dev/shm` increase the attack surface.
- Unfiltered session D-Bus is available only with an explicit `--dbus-unfiltered` / `ULPM_DBUS_UNFILTERED=1` opt-in; it exposes the whole session bus.
- `read-write` home access, custom binds, USB and KVM access are powerful grants.
- Consent records are per user and per publisher fingerprint; they do not make an untrusted package trustworthy.
- Application data under `~/.var/app/<app_id>` survives removal unless `--purge` is used.
- ULPM is a user-space sandbox, not a virtual machine. A malicious application with granted kernel devices or host filesystem access may escape the intended security boundary.

See [Security model](security.md) for signature and trust details.
