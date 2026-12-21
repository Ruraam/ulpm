#!/usr/bin/env bash
# ==============================================================================
# lib/sandbox.sh - Concurrent-Safe Production Sandboxing Engine (App & RootFS)
# ULPM v6.1.1 — Session runtime (Xephyr / gamescope / weston / cage) aware
# ==============================================================================

ENV_WHITELIST=(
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
)

# ------------------------------------------------------------------------------
# Universal Host Downloads Discovery & Linking (Multi-Language Aware)
# ------------------------------------------------------------------------------

resolve_host_downloads_dir() {
    local candidate=""

    if command -v xdg-user-dir >/dev/null 2>&1; then
        candidate="$(xdg-user-dir DOWNLOAD 2>/dev/null || true)"
    fi

    if [[ -z "$candidate" || "$candidate" == "$HOME" ]] && [[ -f "$HOME/.config/user-dirs.dirs" ]]; then
        local raw
        raw="$(grep -E '^XDG_DOWNLOAD_DIR=' "$HOME/.config/user-dirs.dirs" 2>/dev/null | cut -d= -f2- | tr -d '"' || true)"
        raw="${raw/#\$HOME/$HOME}"
        [[ -n "$raw" && -d "$raw" ]] && candidate="$raw"
    fi

    if [[ -z "$candidate" || "$candidate" == "$HOME" ]]; then
        local name
        for name in "Téléchargements" "Downloads" "Descargas" "Download" "Scaricati"; do
            if [[ -d "$HOME/$name" ]]; then
                candidate="$HOME/$name"
                break
            fi
        done
    fi

    if [[ -z "$candidate" || "$candidate" == "$HOME" ]]; then
        candidate="$HOME/Downloads"
        mkdir -p -- "$candidate" 2>/dev/null || return 1
    fi

    [[ -d "$candidate" ]] || return 1
    local real
    real="$(realpath -e -- "$candidate" 2>/dev/null)" || return 1
    if [[ "$real" == "$HOME" ]]; then
        warn "Refusing to expose the whole home directory as Downloads: $candidate"
        return 1
    fi
    if _ulpm_path_is_sensitive "$real"; then
        warn "Refusing unsafe Downloads target: $candidate -> $real"
        return 1
    fi
    printf '%s\n' "$real"
}

setup_sandbox_downloads_links() {
    local target_home="$1"
    local host_dl="$2"
    local dl_basename
    dl_basename="$(basename -- "$host_dl")"

    mkdir -p "$target_home/$dl_basename" 2>/dev/null || true

    if [[ "$dl_basename" != "Downloads" ]]; then
        ln -snf "$dl_basename" "$target_home/Downloads" 2>/dev/null || true
    fi
    if [[ "$dl_basename" != "Téléchargements" ]]; then
        ln -snf "$dl_basename" "$target_home/Téléchargements" 2>/dev/null || true
    fi
}

_ulpm_allow_unsafe_exec() {
    [[ "${ULPM_UNSAFE_NO_SANDBOX:-0}" == 1 ]]
}

_ulpm_refuse_unsandboxed() {
    local app_id="${1:-application}"
    if _ulpm_allow_unsafe_exec; then
        warn "ULPM_UNSAFE_NO_SANDBOX=1: '$app_id' will run WITHOUT bubblewrap isolation."
        return 0
    fi
    error "Bubblewrap sandbox unavailable (bwrap missing or unprivileged user namespaces disabled)."
    error "Refusing to execute '$app_id' without isolation."
    error "Install bubblewrap / enable user namespaces, or set ULPM_UNSAFE_NO_SANDBOX=1 to explicitly override."
    return 1
}

# True when $1 resolves inside $2 (both are resolved first). Missing paths fail.
_ulpm_realpath_within() {
    local path="${1:-}" base="${2:-}" real base_real
    [[ -n "$path" && -n "$base" ]] || return 1
    real="$(realpath -e -- "$path" 2>/dev/null)" || return 1
    base_real="$(realpath -e -- "$base" 2>/dev/null)" || return 1
    if [[ "$base_real" == "/" ]]; then
        [[ "$real" == /* ]]
        return
    fi
    [[ "$real" == "$base_real" || "$real" == "$base_real"/* ]]
}

# Select the application payload directory, refusing any symlink at the
# payload root that could point outside the mounted package.
_ulpm_payload_root() {
    local mnt_dir="${1:-}" root
    [[ -n "$mnt_dir" && -d "$mnt_dir" ]] || {
        error "Package mount is missing: ${mnt_dir:-<empty>}"
        return 1
    }
    root="$mnt_dir/root"
    if [[ -L "$root" ]]; then
        error "Refusing symlinked payload root (possible escape from the package mount): $root"
        return 1
    fi
    if [[ -e "$root" ]]; then
        [[ -d "$root" ]] || {
            error "Payload root is not a directory: $root"
            return 1
        }
        _ulpm_realpath_within "$root" "$mnt_dir" || {
            error "Payload root escapes the package mount: $root"
            return 1
        }
        printf '%s\n' "$root"
    else
        printf '%s\n' "$mnt_dir"
    fi
}

# Locate the manifest without following symlinks outside the package mount.
# Returns 0 when found, 1 when absent, 2 when present but unsafe.
_ulpm_manifest_path() {
    local mnt_dir="${1:-}" candidate
    [[ -n "$mnt_dir" && -d "$mnt_dir" ]] || return 1
    for candidate in "$mnt_dir/meta/manifest.json" "$mnt_dir/lpk.json"; do
        [[ -e "$candidate" || -L "$candidate" ]] || continue
        if [[ -L "$candidate" ]]; then
            error "Refusing symlinked package manifest: $candidate"
            return 2
        fi
        if [[ ! -f "$candidate" ]]; then
            error "Package manifest is not a regular file: $candidate"
            return 2
        fi
        if ! _ulpm_realpath_within "$candidate" "$mnt_dir"; then
            error "Package manifest escapes the package mount: $candidate"
            return 2
        fi
        printf '%s\n' "$candidate"
        return 0
    done
    return 1
}

# Copy the package to a private file, verify that copy, and return its path.
# Callers must mount/execute this copy, never the original path.
_ulpm_private_verified_copy() {
    local src="${1:-}" parent="${2:-}" dest
    [[ -n "$src" && -f "$src" ]] || {
        error "Package not found: ${src:-<empty>}"
        return 1
    }
    [[ -n "$parent" ]] || return 1
    mkdir -p -- "$parent" || return 1
    chmod 700 -- "$parent" 2>/dev/null || true
    dest="$(mktemp "$parent/package.XXXXXX.lpk")" || return 1
    if ! cat -- "$src" > "$dest"; then
        rm -f -- "$dest"
        error "Could not copy package for verification: $src"
        return 1
    fi
    chmod 600 -- "$dest" 2>/dev/null || true
    if ! _ulpm_check_signature "$dest"; then
        rm -f -- "$dest"
        return 1
    fi
    printf '%s\n' "$dest"
}

# Runtime ids, versions and ABI names are single path components only.

# 0 = app_id is installed and the package signer matches its pinned publisher
# 1 = app_id is not installed (caller must use ephemeral data)
# 2 = installed app_id but signer missing/mismatched (caller must refuse)
_ulpm_run_identity_check() {
    local db_file="${1:-}" app_id="${2:-}" pkg_fp="${3:-}" pinned
    [[ -n "$app_id" ]] || return 1
    [[ -f "$db_file" && ! -L "$db_file" ]] || return 1
    _db_app_id_exists "$db_file" "$app_id" || return 1
    pinned="$(_db_get_publisher_by_id "$db_file" "$app_id" 2>/dev/null || true)"
    if [[ -z "$pinned" ]]; then
        error "Refusing to run '$app_id': it is installed without a pinned publisher. Reinstall it to establish a pin."
        return 2
    fi
    if [[ -z "$pkg_fp" || "$pkg_fp" != "$pinned" ]]; then
        error "Refusing to run '$app_id': installed publisher is '$pinned', this package signer is '${pkg_fp:-unsigned}'."
        error "An app_id belongs to its first publisher; use a different app_id or remove the installed application."
        return 2
    fi
    return 0
}

# D-Bus names accepted for xdg-dbus-proxy talk/own rules. A trailing .* is the
# only wildcard form allowed.
_ulpm_valid_dbus_rule() {
    local rule="${1:-}"
    [[ -n "$rule" && ${#rule} -le 255 ]] || return 1
    [[ "$rule" != *..* && "$rule" != *$'\n'* && "$rule" != *$'\r'* && "$rule" != *$'\t'* ]] || return 1
    [[ "$rule" =~ ^[A-Za-z0-9_][A-Za-z0-9_-]*(\.[A-Za-z0-9_-]+)*(\.\*)?$ ]]
}

_ulpm_dbus_rules_valid() {
    local effective_json="${1:-}" rules rule
    rules="$(jq -r '.permissions.dbus.session.talk[]?, .permissions.dbus.session.own[]?' \
        <<< "$effective_json" 2>/dev/null || true)"
    while IFS= read -r rule; do
        [[ -n "$rule" ]] || continue
        _ulpm_valid_dbus_rule "$rule" || return 1
    done <<< "$rules"
    return 0
}

_ulpm_dbus_proxy_args() {
    local app_id="$1" session_bus="$2" proxy_socket="$3" effective_json="$4"
    local rule
    printf '%s\n' xdg-dbus-proxy "$session_bus" "$proxy_socket" --filter
    case "$app_id" in
        org.freedesktop*|org.gnome*|org.kde*|org.mpris*|com.canonical*) ;;
        *) printf '%s\n' "--own=${app_id}.*" ;;
    esac
    while IFS= read -r rule; do
        [[ -n "$rule" ]] && printf '%s\n' "--talk=$rule"
    done < <(jq -r '.permissions.dbus.session.talk[]?' <<< "$effective_json" 2>/dev/null || true)
    while IFS= read -r rule; do
        [[ -n "$rule" ]] && printf '%s\n' "--own=$rule"
    done < <(jq -r '.permissions.dbus.session.own[]?' <<< "$effective_json" 2>/dev/null || true)
    printf '%s\n' \
        '--own=org.mpris.MediaPlayer2.*' \
        '--talk=org.freedesktop.Notifications' \
        '--talk=org.freedesktop.ScreenSaver' \
        '--talk=org.freedesktop.PowerManagement.Inhibit' \
        '--talk=org.freedesktop.portal.Desktop' \
        '--talk=org.freedesktop.portal.Documents' \
        '--talk=org.kde.StatusNotifierWatcher'
}

# --strict is a capability ceiling: it applies to app and rootfs modes and
# cannot be widened by consent. GUI remains for Wayland, but X11 is cut.
_ulpm_apply_strict_ceiling() {
    local granted="${1:-}"
    jq -c '
        .network = false
        | .gpu = false
        | .audio = false
        | .devices.dri = false
        | .devices.input = false
        | .devices.hidraw = false
        | .devices.usb = false
        | .devices.kvm = false
        | .devices.framebuffer = false
        | .filesystem.home = "isolated"
        | .filesystem.downloads = "none"
        | .filesystem.removable = "none"
        | .filesystem.custom = []
        | .dbus.system = false
        | .dbus.session.talk = []
        | .dbus.session.own = []
        | .ipc.shared_memory = false
    ' <<< "$granted"
}

session_bus_socket() {
    local run_user_dir="$1"
    local addr="${DBUS_SESSION_BUS_ADDRESS:-unix:path=$run_user_dir/bus}"
    if [[ "$addr" =~ ^unix:path=([^,]+) ]] && [[ -S "${BASH_REMATCH[1]}" ]]; then
        printf '%s\n' "${BASH_REMATCH[1]}"
        return 0
    fi
    if [[ -n "$run_user_dir" && -S "$run_user_dir/bus" ]]; then
        printf '%s\n' "$run_user_dir/bus"
        return 0
    fi
    return 1
}

# ------------------------------------------------------------------------------
# [ULPM v6.1] Session helpers — GUI binding factorization + context resolution
# ------------------------------------------------------------------------------

# Expose all host X11 sockets as read-only, create a writable /tmp/.X11-unix
# (isolated mode), bind the Wayland socket, and set ULPM_HOST_* / SESSION_*.
# $1 = "rootfs" | "isolated"  (how /tmp is mounted)
# $2 = run_user_dir
# $3 = nameref to bwrap_args array
_ulpm_bind_gui_sockets() {
    local mode="$1"
    local run_user_dir="$2"
    local -n _bw="$3"
    local allow_x11="${4:-true}"

    # Writable /tmp/.X11-unix for Xephyr.
    # - rootfs : /tmp == $app_data_dir/tmp, mkdir done host-side before the call
    # - isolated : /tmp == tmpfs, --dir creates the directory inside the tmpfs
    if [[ "$allow_x11" == "true" ]] && [[ "$mode" == "isolated" ]]; then
        _bw+=(--dir /tmp/.X11-unix)
    fi

    if [[ "$allow_x11" == "true" ]]; then
        # All host X11 sockets as read-only (X0..Xn).
        # Important: on a pure Wayland host, DISPLAY may be empty while
        # XWayland still exposes X0.
        shopt -s nullglob
        local xsock
        for xsock in /tmp/.X11-unix/X*; do
            [[ -S "$xsock" ]] && _bw+=(--ro-bind-try "$xsock" "$xsock")
        done
        shopt -u nullglob

        # Xauthority (needed by Xephyr to authenticate on the host)
        local xauth_file="${XAUTHORITY:-$HOME/.Xauthority}"
        [[ -f "$xauth_file" ]] && _bw+=(--ro-bind-try "$xauth_file" "$xauth_file")
    fi

    # Host Wayland socket, bound unconditionally if it exists
    if [[ -n "${WAYLAND_DISPLAY:-}" ]]; then
        local wayland_sock
        if [[ "$WAYLAND_DISPLAY" == /* ]]; then
            wayland_sock="$WAYLAND_DISPLAY"
        else
            wayland_sock="$run_user_dir/$WAYLAND_DISPLAY"
        fi
        [[ -S "$wayland_sock" ]] && _bw+=(--bind-try "$wayland_sock" "$wayland_sock")
    fi

    # Host context exposed to launch.sh
    if [[ "$allow_x11" == "true" && -n "${DISPLAY:-}" ]]; then
        _bw+=(--setenv ULPM_HOST_DISPLAY "$DISPLAY")
    fi
    [[ -n "${WAYLAND_DISPLAY:-}" ]] && \
        _bw+=(--setenv ULPM_HOST_WAYLAND_DISPLAY "$WAYLAND_DISPLAY")
    _bw+=(--setenv ULPM_HOST_XDG_RUNTIME_DIR "$run_user_dir")

    # Session mode if set (manifest/CLI/env)
    if [[ -n "${ULPM_SESSION_MODE:-}" ]]; then
        _bw+=(--setenv ULPM_SESSION_MODE "$ULPM_SESSION_MODE")
        [[ -n "${ULPM_SESSION_CMD:-}" ]] && \
            _bw+=(--setenv ULPM_SESSION_CMD "$ULPM_SESSION_CMD")
    fi
}

# Read .launch.mode / .launch.session_cmd from manifest if ULPM_SESSION_*
# are not already set (env or CLI). Idempotent, no-op if manifest absent.
_ulpm_resolve_session_context() {
    local manifest_json="${1:-}"
    [[ -n "$manifest_json" ]] || return 0
    if [[ -z "${ULPM_SESSION_MODE:-}" ]]; then
        local _mode
        _mode="$(jq -r '.launch.mode // .session.mode // empty' <<< "$manifest_json" 2>/dev/null || true)"
        [[ -n "$_mode" ]] && export ULPM_SESSION_MODE="$_mode"
    fi
    if [[ -z "${ULPM_SESSION_CMD:-}" ]]; then
        local _cmd
        _cmd="$(jq -r '.launch.session_cmd // empty
                        | if type == "array" then join(" ") else . end' <<< "$manifest_json" 2>/dev/null || true)"
        [[ -n "$_cmd" ]] && export ULPM_SESSION_CMD="$_cmd"
    fi
}

# ------------------------------------------------------------------------------
# Security & Cryptographic Validation Integration (v5.3 Permissive Fallback Engine)
# ------------------------------------------------------------------------------

_ulpm_check_signature() {
    local pkg_path="${1:-}"
    if declare -F check_package_signature >/dev/null 2>&1; then
        check_package_signature "$pkg_path"
    elif declare -F verify_package >/dev/null 2>&1; then
        local rc=0
        verify_package "$pkg_path" || rc=$?
        case "$rc" in
            0) return 0 ;;
            3)
                if [[ "${ULPM_STRICT_SIGNATURES:-0}" != 1 ]]; then
                    warn "Package signature is untrusted; running in compatibility mode."
                    return 0
                fi
                error "Untrusted package signature; rejected by strict mode."
                return 1
                ;;
            2)
                if [[ "${ULPM_ALLOW_UNSIGNED:-0}" == 1 && "${ULPM_STRICT_SIGNATURES:-0}" != 1 ]]; then
                    warn "Executing unsigned package (ULPM_ALLOW_UNSIGNED=1)."
                    return 0
                fi
                error "Package is unsigned; execution refused."
                return 1
                ;;
            *)
                error "Invalid or corrupted package signature."
                return 1
                ;;
        esac
    else
        return 0
    fi
}

# ------------------------------------------------------------------------------
# Shared Runtime Resolution (Four-Axis Matrix)
# ------------------------------------------------------------------------------

resolve_shared_runtime() {
    local runtime_id="$1" runtime_ver="${2:-latest}" runtime_abi="${3:-default}"
    local host_arch component
    for component in "$runtime_id" "$runtime_ver" "$runtime_abi"; do
        if ! _ulpm_valid_runtime_component "$component"; then
            error "Unsafe runtime component: '$component' (expected a simple identifier)."
            return 2
        fi
    done
    host_arch="$(detect_arch)"

    local runtimes_dir="${ULPM_RUNTIMES_DIR:-${ULPM_DATA_HOME:-$HOME/.local/share/ulpm}/runtimes}"
    local candidate_dir="$runtimes_dir/$runtime_id/$runtime_ver/$host_arch/$runtime_abi"

    if [[ -d "$candidate_dir" && -d "$candidate_dir/usr" ]]; then
        printf '%s\n' "$candidate_dir"
        return 0
    fi

    if [[ "$runtime_ver" == "latest" ]] && [[ -d "$runtimes_dir/$runtime_id" ]]; then
        local match
        match="$(find "$runtimes_dir/$runtime_id" -mindepth 3 -maxdepth 3 -type d 2>/dev/null | sort -V | tail -n 1)"
        if [[ -n "$match" && -d "$match/usr" ]]; then
            printf '%s\n' "$match"
            return 0
        fi
    fi

    return 1
}

# ------------------------------------------------------------------------------
# RootFS Detection & Container Execution Mode
# ------------------------------------------------------------------------------

lpk_is_rootfs() {
    local mount_dir="$1"
    local manifest_json="${2:-}"

    if [[ -n "$manifest_json" ]]; then
        local is_rootfs
        is_rootfs="$(jq -r '.type // .kind // empty' <<< "$manifest_json" 2>/dev/null || true)"
        if [[ "$is_rootfs" =~ ^(rootfs|distro|os)$ ]]; then
            return 0
        fi
    fi

    if [[ -d "$mount_dir/root/etc" && -d "$mount_dir/root/usr" ]]; then
        if [[ -d "$mount_dir/root/bin" || -L "$mount_dir/root/bin" ]]; then
            return 0
        fi
    fi

    if [[ -d "$mount_dir/etc" && -d "$mount_dir/usr" ]]; then
        if [[ -d "$mount_dir/bin" || -L "$mount_dir/bin" ]]; then
            return 0
        fi
    fi

    return 1
}

# Optional host exposures are emitted only for explicitly granted
# capabilities. Every element is a separate bwrap argument.
_ulpm_host_exposure_args() {
    local granted_json="${1:-}" media system_dbus shared fb
    media="$(jq -r '.filesystem.removable // "none"' <<< "$granted_json" 2>/dev/null || printf 'none')"
    system_dbus="$(jq -r '.dbus.system // false' <<< "$granted_json" 2>/dev/null || printf 'false')"
    shared="$(jq -r '.ipc.shared_memory // false' <<< "$granted_json" 2>/dev/null || printf 'false')"
    fb="$(jq -r '.devices.framebuffer // false' <<< "$granted_json" 2>/dev/null || printf 'false')"

    if [[ "$shared" == "true" ]]; then
        printf '%s\n' '--dev-bind' '/dev/shm' '/dev/shm'
    else
        printf '%s\n' '--tmpfs' '/dev/shm'
    fi

    case "$media" in
        read)
            printf '%s\n' '--ro-bind-try' '/media' '/media' \
                '--ro-bind-try' '/run/media' '/run/media' \
                '--ro-bind-try' '/mnt' '/mnt'
            ;;
        read-write)
            printf '%s\n' '--bind-try' '/media' '/media' \
                '--bind-try' '/run/media' '/run/media' \
                '--bind-try' '/mnt' '/mnt'
            ;;
    esac

    if [[ "$system_dbus" == "true" ]]; then
        printf '%s\n' '--bind-try' '/run/dbus/system_bus_socket' '/run/dbus/system_bus_socket'
    fi
    if [[ "$fb" == "true" ]]; then
        printf '%s\n' '--dev-bind-try' '/dev/fb0' '/dev/fb0'
    fi
    return 0
}

lpk_run_rootfs() {
    # 12 positionals + "$@": granted JSON (11th), strict ceiling flag (12th).
    local mnt_dir="$1"
    local app_id="$2"
    local exec_bin="$3"
    local force_offline="$4"
    local allow_net="$5"
    local disable_gpu="$6"
    local disable_audio="$7"
    local disable_gui="$8"
    local disable_input="${9:-false}"
    local custom_binds_ref="${10:-}"
    local granted_json="${11:-}"
    local strict_mode="${12:-0}"
    shift 12 2>/dev/null || shift $#

    [[ -n "$granted_json" ]] || granted_json="$(_ulpm_permissions_minimal)"
    jq -e 'type == "object"' <<< "$granted_json" >/dev/null 2>&1 || {
        error "Invalid granted permissions for rootfs sandbox."
        return 1
    }

    local -a cbinds=()
    if [[ -n "$custom_binds_ref" && "$strict_mode" != 1 ]]; then
        local -n _bind_source="$custom_binds_ref"
        cbinds=("${_bind_source[@]}")
    fi

    local g_gpu g_audio g_gui g_input g_dri
    g_gpu="$(jq -r '.gpu' <<< "$granted_json")"
    g_audio="$(jq -r '.audio' <<< "$granted_json")"
    g_gui="$(jq -r '.gui' <<< "$granted_json")"
    g_input="$(jq -r '.devices.input' <<< "$granted_json")"
    g_dri="$(jq -r '.devices.dri' <<< "$granted_json")"
    [[ "$g_gpu" == "true" && "$g_dri" == "true" ]] || disable_gpu=true
    [[ "$g_audio" == "true" ]] || disable_audio=true
    [[ "$g_gui" == "true" ]] || disable_gui=true
    [[ "$g_input" == "true" ]] || disable_input=true

    local rootfs_dir="$mnt_dir"
    _ulpm_payload_root "$mnt_dir" >/dev/null || return 1
    if [[ -d "$mnt_dir/root/etc" ]]; then
        rootfs_dir="$mnt_dir/root"
    fi
    if ! _ulpm_realpath_within "$rootfs_dir" "$mnt_dir"; then
        error "Root filesystem escapes the package mount: $rootfs_dir"
        return 1
    fi

    # [ULPM v6.1] Normalization: inside the sandbox, the entrypoint must always
    # be absolute (rootfs_dir is bound to /, --chdir $HOME must not influence
    # resolution). "usr/bin/launch.sh" -> "/usr/bin/launch.sh"
    if [[ -n "$exec_bin" && "$exec_bin" != /* ]]; then
        exec_bin="/$exec_bin"
    fi

    local app_data_dir="${ULPM_SANDBOX_APP_DATA_DIR:-$HOME/.var/app/$app_id}"
    mkdir -p "$app_data_dir/home" "$app_data_dir/cache" "$app_data_dir/tmp"

    # [ULPM v6.1.1] Mount point for /home: rootfs may not have /home (Debian
    # minimal, Ubuntu cloud). Bind an empty writable dir on /home so bwrap
    # can create /home/$USER afterwards.
    mkdir -p "$app_data_dir/.home-mnt"

    # /tmp/.X11-unix created on the host side (bound to /tmp) so Xephyr can
    # create its socket there
    if [[ "$disable_gui" != "true" && "$strict_mode" != 1 ]]; then
        mkdir -p "$app_data_dir/tmp/.X11-unix" 2>/dev/null || true
    fi

    local run_uid run_user_dir
    run_uid="$(id -u)"
    run_user_dir="${XDG_RUNTIME_DIR:-/run/user/$run_uid}"

    local dl_mode dl_host_dir=""
    dl_mode="$(jq -r '.filesystem.downloads' <<< "$granted_json")"
    if [[ "$dl_mode" != "none" ]]; then
        dl_host_dir="$(resolve_host_downloads_dir 2>/dev/null || true)"
        if [[ -n "$dl_host_dir" ]]; then
            setup_sandbox_downloads_links "$app_data_dir/home" "$dl_host_dir"
        else
            warn "Host Downloads directory is unavailable or unsafe; no Downloads bind."
        fi
    fi

    local entrypoint="${exec_bin:-/bin/sh}"
    if [[ -z "$exec_bin" || "$exec_bin" == "/bin/main" ]]; then
        if [[ -x "$rootfs_dir/usr/bin/startxfce4" ]]; then
            entrypoint="/usr/bin/startxfce4"
        elif [[ -x "$rootfs_dir/usr/bin/x-session-manager" ]]; then
            entrypoint="/usr/bin/x-session-manager"
        elif [[ -x "$rootfs_dir/bin/bash" ]]; then
            entrypoint="/bin/bash"
        fi
    fi
    if ! _ulpm_realpath_within "$rootfs_dir$entrypoint" "$rootfs_dir"; then
        error "Entry point escapes the package payload: $entrypoint"
        return 1
    fi

    local sanitized_args=()
    local arg
    for arg in "$@"; do
        case "$arg" in
            ""|"%u"|"%U"|"%f"|"%F") ;;
            *) sanitized_args+=("$arg") ;;
        esac
    done

    if ! command -v bwrap >/dev/null 2>&1 || is_proot || ! bwrap --ro-bind / / true >/dev/null 2>&1; then
        _ulpm_refuse_unsandboxed "$app_id" || return 1
        warn "Executing rootfs entrypoint directly under host (unsafe compatibility mode)..."
        export PATH="$rootfs_dir/bin:$rootfs_dir/usr/bin:$PATH"
        export LD_LIBRARY_PATH="$rootfs_dir/lib:$rootfs_dir/usr/lib:$rootfs_dir/lib64:$rootfs_dir/usr/lib64:${LD_LIBRARY_PATH:-}"
        exec "$rootfs_dir/$entrypoint" ${sanitized_args[@]+"${sanitized_args[@]}"}
    fi

    local bwrap_args=(
        bwrap
        --die-with-parent
        --new-session
        --clearenv
        --cap-drop ALL
        --unshare-uts
        --unshare-pid
        --unshare-cgroup-try
        --chdir "$HOME"
        --ro-bind "$rootfs_dir" /
        --proc /proc
        --dev /dev
        --ro-bind /sys /sys
        --tmpfs /tmp
        --tmpfs /run
        --tmpfs /var/tmp
        --bind "$app_data_dir/.home-mnt" /home
        --bind "$app_data_dir/home" "$HOME"
        --bind "$app_data_dir/tmp" /tmp
    )

    local -a exposure_args=()
    mapfile -t exposure_args < <(_ulpm_host_exposure_args "$granted_json")
    bwrap_args+=("${exposure_args[@]}")

    if [[ -n "$dl_host_dir" ]]; then
        case "$dl_mode" in
            read) bwrap_args+=(--ro-bind "$dl_host_dir" "$dl_host_dir") ;;
            read-write) bwrap_args+=(--bind "$dl_host_dir" "$dl_host_dir") ;;
        esac
    fi

    if [[ "$strict_mode" == 1 || "$disable_gui" == "true" || -z "${DISPLAY:-}" ]]; then
        bwrap_args+=(--unshare-ipc)
    fi

    if [[ -f "$HOME/.config/user-dirs.dirs" ]]; then
        bwrap_args+=(--ro-bind-try "$HOME/.config/user-dirs.dirs" "$HOME/.config/user-dirs.dirs")
    fi

    if [[ "$force_offline" == "true" || "$allow_net" == "false" ]]; then
        bwrap_args+=(--unshare-net)
    else
        bwrap_args+=(--share-net)
        local real_resolv
        real_resolv="$(realpath /etc/resolv.conf 2>/dev/null || echo "/etc/resolv.conf")"
        [[ -f "$real_resolv" ]] && bwrap_args+=(--ro-bind-try "$real_resolv" "$real_resolv")
        bwrap_args+=(
            --ro-bind-try /etc/resolv.conf /etc/resolv.conf
            --ro-bind-try /etc/hosts /etc/hosts
            --ro-bind-try /etc/nsswitch.conf /etc/nsswitch.conf
            --ro-bind-try /etc/gai.conf /etc/gai.conf
            --ro-bind-try /run/systemd/resolve /run/systemd/resolve
            --ro-bind-try /etc/ssl /etc/ssl
            --ro-bind-try /etc/pki /etc/pki
            --ro-bind-try /etc/ca-certificates /etc/ca-certificates
            --ro-bind-try /usr/share/ca-certificates /usr/share/ca-certificates
        )
    fi

    if [[ "$disable_input" != "true" ]]; then
        bwrap_args+=(
            --dev-bind-try /dev/input /dev/input
            --dev-bind-try /dev/uinput /dev/uinput
        )
        local js
        for js in /dev/js[0-9]*; do
            [[ -e "$js" ]] && bwrap_args+=(--dev-bind-try "$js" "$js")
        done
    fi

    bwrap_args+=(
        --ro-bind-try /run/udev /run/udev
    )

    if [[ "$disable_gpu" != "true" ]]; then
        bwrap_args+=(
            --dev-bind-try /dev/dri /dev/dri
            --ro-bind-try /usr/share/vulkan /usr/share/vulkan
            --ro-bind-try /usr/share/glvnd /usr/share/glvnd
        )
        shopt -s nullglob
        local dev
        for dev in /dev/nvidia* /dev/nvidia-uvm* /dev/nvidia-modeset*; do
            [[ -e "$dev" ]] && bwrap_args+=(--dev-bind-try "$dev" "$dev")
        done
        shopt -u nullglob
    fi

    if [[ "$disable_audio" != "true" ]]; then
        bwrap_args+=(--dev-bind-try /dev/snd /dev/snd)
        local pulse_sock="$run_user_dir/pulse/native"
        if [[ "${PULSE_SERVER:-}" =~ ^unix:(.+)$ ]]; then
            pulse_sock="${BASH_REMATCH[1]}"
        fi
        bwrap_args+=(
            --bind-try "$pulse_sock" "$pulse_sock"
            --bind-try "$run_user_dir/pipewire-0" "$run_user_dir/pipewire-0"
        )
    fi

    # [ULPM v6.1] GUI: all X11 sockets, writable /tmp/.X11-unix, Wayland,
    # ULPM_HOST_* — required for Xephyr / gamescope / etc.
    if [[ "$disable_gui" != "true" ]]; then
        local x11_allowed=true
        [[ "$strict_mode" == 1 ]] && x11_allowed=false
        _ulpm_bind_gui_sockets rootfs "$run_user_dir" bwrap_args "$x11_allowed"
    fi

    local b
    for b in "${cbinds[@]}"; do
        local h_dir="${b%%:*}"
        local d_dir="${b#*:}"
        local real_h rc=0
        real_h="$(_ulpm_resolve_bind_source "$h_dir")" || rc=$?
        if (( rc == 2 )); then
            error "Refusing sensitive host bind source: $h_dir"
            return 1
        elif (( rc != 0 )); then
            warn "Host bind source does not exist: $h_dir"
            continue
        fi
        if _ulpm_valid_bind_dest "$d_dir"; then
            bwrap_args+=(--bind "$real_h" "$d_dir")
        else
            warn "Skipping unsafe bind mapping: $h_dir -> $d_dir"
        fi
    done

    local env_var
    for env_var in "${ENV_WHITELIST[@]}"; do
        if [[ "$disable_gui" == "true" ]] && [[ "$env_var" =~ (DISPLAY|WAYLAND) ]]; then
            continue
        fi
        if [[ "$strict_mode" == 1 ]] && [[ "$env_var" =~ ^(DISPLAY|XAUTHORITY)$ ]]; then
            continue
        fi
        if [[ -n "${!env_var:-}" ]]; then
            bwrap_args+=(--setenv "$env_var" "${!env_var}")
        fi
    done

    log "Starting RootFS session [$app_id] (Entrypoint: $entrypoint${ULPM_SESSION_MODE:+, Mode: $ULPM_SESSION_MODE})..."
    "${bwrap_args[@]}" "$entrypoint" ${sanitized_args[@]+"${sanitized_args[@]}"}
}

# ------------------------------------------------------------------------------
# App Mode Execution (Shared Host Base + Isolated Sandbox)
# ------------------------------------------------------------------------------

lpk_run_isolated() {
    local cli_force_offline=false
    local cli_no_gpu=false
    local cli_no_audio=false
    local cli_no_gui=false
    local cli_no_input=false
    local cli_profile=""
    local cli_compat=""
    local custom_binds=()

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --gaming)
                cli_profile="gaming"
                shift
                ;;
            --strict)
                cli_profile="strict"
                shift
                ;;
            --desktop)
                cli_profile="desktop"
                shift
                ;;
            --compat)
                if [[ -n "${2:-}" ]]; then
                    cli_compat="$2"
                    shift 2
                else
                    error "--compat requires a profile name"
                    return 1
                fi
                ;;
            --compat=*)
                cli_compat="${1#--compat=}"
                shift
                ;;
            --offline|--no-net)
                cli_force_offline=true
                shift
                ;;
            --net)
                cli_force_offline=false
                shift
                ;;
            --no-gpu)
                cli_no_gpu=true
                shift
                ;;
            --no-audio)
                cli_no_audio=true
                shift
                ;;
            --no-gui)
                cli_no_gui=true
                shift
                ;;
            --no-input)
                cli_no_input=true
                shift
                ;;
            --dbus-unfiltered)
                ULPM_DBUS_UNFILTERED=1
                export ULPM_DBUS_UNFILTERED
                shift
                ;;
            --session-mode)
                if [[ -n "${2:-}" ]]; then
                    ULPM_SESSION_MODE="$2"
                    export ULPM_SESSION_MODE
                    shift 2
                else
                    error "--session-mode requires an argument"
                    return 1
                fi
                ;;
            --session-mode=*)
                ULPM_SESSION_MODE="${1#--session-mode=}"
                export ULPM_SESSION_MODE
                shift
                ;;
            --bind)
                if [[ -n "${2:-}" && "$2" == *:* ]]; then
                    custom_binds+=("$2")
                    shift 2
                else
                    error "--bind requires argument formatted as <host_path>:<dest_path>"
                    return 1
                fi
                ;;
            --)
                shift
                break
                ;;
            -*)
                error "Unknown sandbox flag: $1"
                return 1
                ;;
            *)
                break
                ;;
        esac
    done

    local target="${1:-}"
    if [[ -z "$target" ]]; then
        error "No target specified"
        return 1
    fi
    shift || true

    target="$(normalize_target "$target")"

    local pkg_path=""
    if [[ -f "$target" ]]; then
        pkg_path="$(realpath -- "$target")"
    elif [[ -f "${ULPM_APPS_DIR:-$HOME/.local/share/ulpm/apps}/$target.lpk" ]]; then
        pkg_path="${ULPM_APPS_DIR:-$HOME/.local/share/ulpm/apps}/$target.lpk"
    elif [[ -f "${ULPM_APPS_DIR:-$HOME/.local/share/ulpm/apps}/$target/$target.lpk" ]]; then
        pkg_path="${ULPM_APPS_DIR:-$HOME/.local/share/ulpm/apps}/$target/$target.lpk"
    elif [[ -f "${ULPM_APPS_DIR:-$HOME/.local/share/ulpm/apps}/io.lpk.${target,,}.lpk" ]]; then
        pkg_path="${ULPM_APPS_DIR:-$HOME/.local/share/ulpm/apps}/io.lpk.${target,,}.lpk"
    else
        error "Target package '$target' could not be resolved"
        return 1
    fi

    local instance_id="$$_${RANDOM}"
    local cache_dir="${ULPM_CACHE_HOME:-${XDG_CACHE_HOME:-$HOME/.cache}/ulpm}"
    mkdir -p -- "$cache_dir" || return 1
    local verified_pkg
    verified_pkg="$(_ulpm_private_verified_copy "$pkg_path" "$cache_dir/verify_${instance_id}")" || {
        error "Package verification failed: $pkg_path"
        return 1
    }
    pkg_path="$verified_pkg"
    local verified_hash_before payload_integrity_failed=0
    verified_hash_before="$(sha256sum "$pkg_path" 2>/dev/null | awk '{print $1}')" || verified_hash_before=""
    [[ -n "$verified_hash_before" ]] || {
        error "Could not hash the verified package payload."
        rm -rf -- "$(dirname -- "$verified_pkg")"
        return 1
    }

    local mnt_dir dbus_proxy_dir dbus_pid=""
    mnt_dir="$(mktemp -d "${cache_dir}/mnt_${instance_id}.XXXXXX")"
    local is_extracted=0

    local cleanup_done=0
    # shellcheck disable=SC2329
    _cleanup_sandbox_instance() {
        (( ${cleanup_done:-0} )) && return 0
        cleanup_done=1
        if [[ -n "${verified_pkg:-}" && -f "$verified_pkg" && -n "${verified_hash_before:-}" ]]; then
            local _after_hash
            _after_hash="$(sha256sum "$verified_pkg" 2>/dev/null | awk '{print $1}')" || _after_hash=""
            if [[ "$_after_hash" != "$verified_hash_before" ]]; then
                error "Signed package payload changed during execution; integrity check failed."
                payload_integrity_failed=1
            fi
        fi
        exec 9<&- 2>/dev/null || true
        if [[ -n "${dbus_pid:-}" ]] && kill -0 "$dbus_pid" 2>/dev/null; then
            kill "$dbus_pid" 2>/dev/null || true
            sleep 0.05
            kill -9 "$dbus_pid" 2>/dev/null || true
            wait "$dbus_pid" 2>/dev/null || true
        fi
        [[ -n "${dbus_proxy_dir:-}" && -d "$dbus_proxy_dir" ]] && rm -rf "$dbus_proxy_dir"
        if (( ${is_extracted:-0} == 0 )); then
            safe_unmount "$mnt_dir"
        fi
        [[ -n "${mnt_dir:-}" && -d "$mnt_dir" ]] && rm -rf "$mnt_dir"
        [[ -n "${verified_pkg:-}" ]] && rm -rf -- "$(dirname -- "$verified_pkg")"
        [[ -n "${ephemeral_data_dir:-}" && -d "$ephemeral_data_dir" ]] && rm -rf -- "$ephemeral_data_dir"
    }

    trap '_cleanup_sandbox_instance; exit 130' INT
    trap '_cleanup_sandbox_instance; exit 143' TERM
    trap '_cleanup_sandbox_instance; exit 129' HUP
    trap '_cleanup_sandbox_instance' EXIT

    local mount_ok=0
    if can_use_fuse && command -v squashfuse >/dev/null 2>&1; then
        if squashfuse "$pkg_path" "$mnt_dir" 2>/dev/null; then
            mount_ok=1
        fi
    fi

    if (( mount_ok == 0 )); then
        check_dependencies unsquashfs || {
            error "Neither FUSE mounting nor unsquashfs is available to access $pkg_path"
            return 1
        }
        log "Mount unavailable (FUSE restricted); unpacking payload temporarily via unsquashfs..."
        if ! unsquashfs -f -d "$mnt_dir" "$pkg_path" >/dev/null 2>&1; then
            error "Failed to unpack SquashFS payload ($pkg_path)"
            return 1
        fi
        is_extracted=1
    fi

    local manifest_file="" manifest_rc=0
    manifest_file="$(_ulpm_manifest_path "$mnt_dir")" || manifest_rc=$?
    if (( manifest_rc == 2 )); then
        _cleanup_sandbox_instance
        trap - EXIT
        return 1
    fi

    local manifest_raw=""
    if [[ -n "$manifest_file" ]]; then
        manifest_raw="$(cat -- "$manifest_file")" || {
            error "Could not read package manifest: $manifest_file"
            _cleanup_sandbox_instance
            trap - EXIT
            return 1
        }
        manifest_validate_json "$manifest_raw" >/dev/null || {
            _cleanup_sandbox_instance
            trap - EXIT
            return 1
        }
    fi

    local app_id
    app_id="app_$(basename -- "$target" .lpk)"

    if [[ -n "$manifest_raw" ]]; then
        local raw_id
        raw_id="$(jq -r '.id // .name // empty' <<< "$manifest_raw" 2>/dev/null || true)"
        if [[ -n "$raw_id" ]]; then
            if ! is_safe_app_id "$raw_id"; then
                error "Refusing to run: unsafe application id in manifest: '$raw_id'"
                _cleanup_sandbox_instance
                trap - EXIT
                return 1
            fi
            app_id="$raw_id"
        fi
    fi

    local package_arch
    package_arch="$(jq -r '.arch // "all"' <<< "$manifest_raw" 2>/dev/null || printf 'all')"
    if ! is_arch_compatible "$package_arch"; then
        error "Package architecture '$package_arch' is incompatible with host '$(detect_arch)'."
        _cleanup_sandbox_instance
        trap - EXIT
        return 1
    fi

    # [ULPM v6.1] Load session mode from manifest if not already set (CLI/env)
    _ulpm_resolve_session_context "$manifest_raw"
    if [[ -n "${ULPM_SESSION_MODE:-}" ]]; then
        log "Session mode: $ULPM_SESSION_MODE${ULPM_SESSION_CMD:+ (cmd: $ULPM_SESSION_CMD)}"
    fi

    local manifest_base="$manifest_raw"
    [[ -n "$manifest_base" ]] || manifest_base='{}'
    local effective_json="$manifest_base"
    local override_file="${ULPM_OVERRIDES_DIR:-${ULPM_CONFIG_HOME:-${XDG_CONFIG_HOME:-$HOME/.config}/ulpm}/overrides}/${app_id}.json"
    if [[ -f "$override_file" && ! -L "$override_file" ]]; then
        effective_json="$(jq -s '.[0] * .[1]' <(printf '%s' "$manifest_base") "$override_file" 2>/dev/null)" || {
            error "Invalid permission override: $override_file"
            _cleanup_sandbox_instance
            trap - EXIT
            return 1
        }
    fi
    manifest_validate_json "$effective_json" >/dev/null || {
        _cleanup_sandbox_instance
        trap - EXIT
        return 1
    }

    local exec_bin is_chromium
    local req_runtime req_abi
    exec_bin="$(manifest_get "$effective_json" '.exec' "bin/main")"
    is_chromium="$(manifest_get "$effective_json" '.chromium' "false")"
    req_runtime="$(manifest_get "$effective_json" '.runtime' "")"
    req_abi="$(manifest_get "$effective_json" '.runtime_abi' "default")"

    # Canonical requested permissions. Broad compatibility profiles only apply
    # when explicitly named by the manifest or the CLI.
    local requested_json granted_json profile_name=""
    requested_json="$(_ulpm_permissions_normalize "$effective_json")" || {
        _cleanup_sandbox_instance
        trap - EXIT
        return 1
    }
    profile_name="$(jq -r '.compat_profile // empty' <<< "$effective_json" 2>/dev/null || true)"
    case "$cli_profile" in
        gaming)  profile_name="gaming" ;;
        desktop) profile_name="desktop-compat" ;;
    esac
    [[ -n "$cli_compat" ]] && profile_name="$cli_compat"
    if [[ -n "$profile_name" ]]; then
        requested_json="$(_ulpm_permissions_with_profile "$requested_json" "$profile_name")" || {
            _cleanup_sandbox_instance
            trap - EXIT
            return 1
        }
    fi

    local publisher_fp
    publisher_fp="$(package_publisher_fingerprint "$pkg_path" 2>/dev/null || true)"
    local package_version
    package_version="$(_ulpm_canonical_version "$(jq -r '.version // "1.0.0"' <<< "$manifest_raw" 2>/dev/null || printf '1.0.0')")"
    if _ulpm_key_is_revoked "$publisher_fp"; then
        error "Refusing to run '$app_id': its publisher key is revoked (${publisher_fp:-unsigned})."
        _cleanup_sandbox_instance
        trap - EXIT
        return 1
    fi
    if _ulpm_package_is_revoked "$app_id" "$package_version" "$package_arch" "$publisher_fp"; then
        error "Refusing to run '$app_id' $package_version ($package_arch): this version is revoked."
        _cleanup_sandbox_instance
        trap - EXIT
        return 1
    fi

    # An app_id belongs to the publisher that installed it. A different
    # signer is refused; a package whose app_id is not installed runs with
    # ephemeral data instead of touching ~/.var/app/<app_id>.
    local identity_db identity_rc=0
    identity_db="${ULPM_DB:-${ULPM_DATA_HOME:-$HOME/.local/share/ulpm}/installed.db}"
    _ulpm_run_identity_check "$identity_db" "$app_id" "${publisher_fp:-}" || identity_rc=$?
    if (( identity_rc == 2 )); then
        _cleanup_sandbox_instance
        trap - EXIT
        return 1
    fi

    local provenance_note=""
    if jq -e 'has("provenance")' <<< "$effective_json" >/dev/null 2>&1; then
        provenance_note="$(jq -r '"\(.converter) from \(.source) (upstream sha256 \(.upstream_sha256))"' <<< "$effective_json" 2>/dev/null || true)"
    fi
    local rootfs_mode=0 consent_mode="app"
    lpk_is_rootfs "$mnt_dir" "$manifest_raw" && rootfs_mode=1
    (( rootfs_mode )) && consent_mode="rootfs"
    granted_json="$(_ulpm_consent_resolve "$app_id" "$requested_json" "${publisher_fp:-unknown}" "$profile_name" "$consent_mode" "$provenance_note")" || {
        error "Could not resolve consented permissions for '$app_id'."
        _cleanup_sandbox_instance
        trap - EXIT
        return 1
    }

    # CLI kill switches can only reduce the consented set.
    local strict_flag=0
    [[ "$cli_profile" == "strict" ]] && strict_flag=1
    if (( strict_flag )); then
        granted_json="$(_ulpm_apply_strict_ceiling "$granted_json")" || {
            error "Could not apply the --strict capability ceiling."
            _cleanup_sandbox_instance
            trap - EXIT
            return 1
        }
        custom_binds=()
    fi
    local reductions='.'
    [[ "$cli_force_offline" == "true" ]] && reductions+=' | .network=false'
    [[ "$cli_no_gpu" == "true" ]] && reductions+=' | .gpu=false | .devices.dri=false'
    [[ "$cli_no_audio" == "true" ]] && reductions+=' | .audio=false'
    [[ "$cli_no_gui" == "true" ]] && reductions+=' | .gui=false'
    [[ "$cli_no_input" == "true" ]] && reductions+=' | .devices.input=false'
    if [[ "$reductions" != "." ]]; then
        granted_json="$(jq -c "$reductions" <<< "$granted_json")" || {
            error "Could not apply sandbox restrictions."
            _cleanup_sandbox_instance
            trap - EXIT
            return 1
        }
    fi

    local app_data_dir ephemeral_data_dir=""
    if (( identity_rc == 0 )); then
        app_data_dir="$HOME/.var/app/$app_id"
    else
        local ephemeral_base="${XDG_RUNTIME_DIR:-$cache_dir}"
        mkdir -p -- "$ephemeral_base" 2>/dev/null || ephemeral_base="$cache_dir"
        mkdir -p -- "$ephemeral_base" || {
            error "Cannot create ephemeral runtime directory: $ephemeral_base"
            _cleanup_sandbox_instance
            trap - EXIT
            return 1
        }
        app_data_dir="$(mktemp -d "$ephemeral_base/ulpm-ephemeral-${app_id}.XXXXXX")" || {
            error "Cannot create ephemeral application data directory."
            _cleanup_sandbox_instance
            trap - EXIT
            return 1
        }
        ephemeral_data_dir="$app_data_dir"
        log "App '$app_id' is not installed with this publisher; using ephemeral data."
    fi
    mkdir -p "$app_data_dir/home" "$app_data_dir/config" "$app_data_dir/data" "$app_data_dir/cache" || {
        error "Cannot create application data directory: $app_data_dir"
        _cleanup_sandbox_instance
        trap - EXIT
        return 1
    }
    export ULPM_SANDBOX_APP_DATA_DIR="$app_data_dir"

    if (( rootfs_mode )); then
        local rootfs_rc=0
        lpk_run_rootfs "$mnt_dir" "$app_id" "$exec_bin" "$cli_force_offline" "$(jq -r '.network' <<< "$granted_json")" \
            "$cli_no_gpu" "$cli_no_audio" "$cli_no_gui" "$cli_no_input" custom_binds "$granted_json" "$strict_flag" "$@" || rootfs_rc=$?
        _cleanup_sandbox_instance
        trap - EXIT
        (( payload_integrity_failed )) && return 1
        return "$rootfs_rc"
    fi
    unset ULPM_SANDBOX_APP_DATA_DIR

    local allow_net allow_gpu allow_audio allow_gui
    local dev_dri dev_input dev_hidraw dev_usb dev_kvm
    local home_mode dl_mode

    allow_net="$(jq -r '.network' <<< "$granted_json")"
    allow_gpu="$(jq -r '.gpu' <<< "$granted_json")"
    allow_audio="$(jq -r '.audio' <<< "$granted_json")"
    allow_gui="$(jq -r '.gui' <<< "$granted_json")"
    home_mode="$(jq -r '.filesystem.home' <<< "$granted_json")"
    dl_mode="$(jq -r '.filesystem.downloads' <<< "$granted_json")"
    dev_dri="$(jq -r '.devices.dri' <<< "$granted_json")"
    dev_input="$(jq -r '.devices.input' <<< "$granted_json")"
    dev_hidraw="$(jq -r '.devices.hidraw' <<< "$granted_json")"
    dev_usb="$(jq -r '.devices.usb' <<< "$granted_json")"
    dev_kvm="$(jq -r '.devices.kvm' <<< "$granted_json")"

    local run_uid run_user_dir dl_host_dir
    run_uid="$(id -u)"
    run_user_dir="${XDG_RUNTIME_DIR:-/run/user/$run_uid}"

    dl_host_dir=""
    if [[ "$dl_mode" != "none" ]]; then
        dl_host_dir="$(resolve_host_downloads_dir 2>/dev/null || true)"
        if [[ -n "$dl_host_dir" ]]; then
            setup_sandbox_downloads_links "$app_data_dir/home" "$dl_host_dir"
        else
            warn "Host Downloads directory is unavailable or unsafe; no Downloads bind."
        fi
    fi

    local clean_exec="${exec_bin#/}"
    if [[ "$clean_exec" =~ (^|/)\.\.(/|$) ]]; then
        error "Unsafe executable path detected in manifest: $clean_exec"
        return 1
    fi

    local app_payload_dir
    app_payload_dir="$(_ulpm_payload_root "$mnt_dir")" || {
        _cleanup_sandbox_instance
        trap - EXIT
        return 1
    }

    # Chromium / Electron specific flags
    local extra_app_flags=()
    local is_electron_app=false
    if [[ "$is_chromium" == "true" ]] || [[ -f "$app_payload_dir/resources/app.asar" ]] || [[ -f "$app_payload_dir/electron" ]] || [[ "$(basename -- "$clean_exec")" =~ ^(chrome|chromium|brave|edge)$ ]]; then
        is_electron_app=true
    fi

    if [[ "$is_electron_app" == "true" ]]; then
        extra_app_flags=(
            --no-sandbox
            --test-type
            --disable-gpu-sandbox
            --disable-setuid-sandbox
            --disable-dev-shm-usage
            --log-level=3
        )
        if [[ -n "${WAYLAND_DISPLAY:-}" && "$allow_gui" == "true" ]]; then
            extra_app_flags+=(--ozone-platform-hint=auto)
        fi
    fi

    # Specific profile provisioning for Firefox
    if [[ "$app_id" =~ (firefox|Firefox) ]] || [[ "$clean_exec" =~ firefox ]]; then
        find "$app_data_dir/home/.mozilla" -name ".parentlock" -delete 2>/dev/null || true
        local ff_profile_dir="$app_data_dir/home/.mozilla/firefox/ulpm.default-release"
        mkdir -p "$ff_profile_dir"
        if [[ ! -f "$ff_profile_dir/user.js" ]]; then
            cat << 'EOF' > "$ff_profile_dir/user.js"
user_pref("browser.startup.page", 1);
user_pref("browser.startup.homepage", "https://start.duckduckgo.com");
user_pref("browser.newtabpage.enabled", true);
user_pref("datareporting.policy.firstRunURL", "");
EOF
        fi
        if [[ ! -f "$app_data_dir/home/.mozilla/firefox/profiles.ini" ]]; then
            cat << EOF > "$app_data_dir/home/.mozilla/firefox/profiles.ini"
[Profile0]
Name=default-release
IsRelative=1
Path=ulpm.default-release
Default=1

[General]
StartWithLastProfile=1
Version=2
EOF
        fi
    fi

    local real_exec=""
    local cand
    for cand in "$app_payload_dir/$clean_exec" "$app_payload_dir/AppRun" "$app_payload_dir/bin/main" "$app_payload_dir/main"; do
        if [[ -x "$cand" && ! -d "$cand" ]]; then
            real_exec="$cand"
            break
        fi
    done

    [[ -n "$real_exec" ]] || {
        error "No executable entrypoint found in package payload: $clean_exec"
        return 1
    }
    if ! _ulpm_realpath_within "$real_exec" "$app_payload_dir"; then
        error "Entry point escapes the package payload: $real_exec"
        _cleanup_sandbox_instance
        trap - EXIT
        return 1
    fi

    local sanitized_args=()
    for arg in "$@"; do
        case "$arg" in
            ""|"%u"|"%U"|"%f"|"%F") ;;
            *) sanitized_args+=("$arg") ;;
        esac
    done

    if [[ "$app_id" =~ (firefox|Firefox) ]] || [[ "$clean_exec" =~ firefox ]]; then
        if [[ ${#sanitized_args[@]} -eq 0 ]]; then
            sanitized_args=("about:home")
        fi
    fi

    local can_use_bwrap=1
    if ! command -v bwrap >/dev/null 2>&1 || is_proot; then
        can_use_bwrap=0
    elif ! bwrap --ro-bind / / true >/dev/null 2>&1; then
        can_use_bwrap=0
    fi

    if (( can_use_bwrap == 0 )); then
        if ! _ulpm_refuse_unsandboxed "$app_id"; then
            _cleanup_sandbox_instance
            trap - EXIT
            return 1
        fi
        warn "Executing in direct compatibility mode without bubblewrap isolation..."
        export PATH="$app_payload_dir/bin:$app_payload_dir/usr/bin:$app_payload_dir:/usr/bin:/bin"
        export LD_LIBRARY_PATH="$app_payload_dir/lib:$app_payload_dir/usr/lib:$app_payload_dir/lib64:$app_payload_dir/usr/lib64:${LD_LIBRARY_PATH:-}"
        export XDG_CONFIG_HOME="$app_data_dir/config"
        export XDG_DATA_HOME="$app_data_dir/data"
        export XDG_CACHE_HOME="$app_data_dir/cache"
        export XDG_DATA_DIRS="$app_payload_dir/share:$app_payload_dir/usr/share:${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"

        log "Launching application [$app_id] (Direct execution)..."
        local app_exit_code=0
        "$real_exec" ${extra_app_flags[@]+"${extra_app_flags[@]}"} ${sanitized_args[@]+"${sanitized_args[@]}"} || app_exit_code=$?
        _cleanup_sandbox_instance
        trap - EXIT
        (( payload_integrity_failed )) && return 1
        return "$app_exit_code"
    fi

    # Shared Runtime check
    local runtime_root="" runtime_rc=0
    if [[ -n "$req_runtime" ]]; then
        if runtime_root="$(resolve_shared_runtime "$req_runtime" "latest" "$req_abi")"; then
            info "Binding shared runtime: $req_runtime ($runtime_root)"
        else
            runtime_rc=$?
            if (( runtime_rc == 2 )); then
                error "Refusing unsafe runtime reference: runtime='$req_runtime' runtime_abi='$req_abi'"
                _cleanup_sandbox_instance
                trap - EXIT
                return 1
            fi
            warn "Requested runtime '$req_runtime' not installed. Falling back to host base."
        fi
    fi

    local bwrap_args=(
        bwrap
        --die-with-parent
        --new-session
        --clearenv
        --cap-drop ALL
        --unshare-uts
        --unshare-pid
        --unshare-cgroup-try
        --chdir "$HOME"
        --proc /proc
        --dev /dev
        --ro-bind /sys /sys
        --tmpfs /tmp
        --tmpfs /run
        --tmpfs /var/tmp
    )

    local -a exposure_args=()
    mapfile -t exposure_args < <(_ulpm_host_exposure_args "$granted_json")
    bwrap_args+=("${exposure_args[@]}")

    if [[ -n "$runtime_root" && -d "$runtime_root/usr" ]]; then
        bwrap_args+=(--ro-bind "$runtime_root/usr" /usr)
        [[ -d "$runtime_root/lib" ]] && bwrap_args+=(--ro-bind-try "$runtime_root/lib" /lib)
        [[ -d "$runtime_root/lib64" ]] && bwrap_args+=(--ro-bind-try "$runtime_root/lib64" /lib64)
        [[ -d "$runtime_root/bin" ]] && bwrap_args+=(--ro-bind-try "$runtime_root/bin" /bin)
    else
        bwrap_args+=(--ro-bind /usr /usr)
        local dir target_link
        for dir in /lib /lib64 /lib32 /bin /sbin; do
            if [[ -L "$dir" ]]; then
                target_link="$(readlink "$dir" 2>/dev/null || true)"
                [[ -n "$target_link" ]] && bwrap_args+=(--symlink "$target_link" "$dir")
            elif [[ -d "$dir" ]]; then
                bwrap_args+=(--ro-bind "$dir" "$dir")
            fi
        done
    fi

    case "$home_mode" in
        isolated)  bwrap_args+=(--bind "$app_data_dir/home" "$HOME") ;;
        read)      bwrap_args+=(--ro-bind "$HOME" "$HOME") ;;
        read-write) bwrap_args+=(--bind "$HOME" "$HOME") ;;
        *)
            error "Unknown home filesystem mode: $home_mode"
            _cleanup_sandbox_instance
            trap - EXIT
            return 1
            ;;
    esac
    # Keep ULPM keys, consent records and configuration out of reach even
    # when the host home is shared with the application.
    if [[ "$home_mode" != "isolated" && -e "$HOME/.config/ulpm" ]]; then
        bwrap_args+=(--tmpfs "$HOME/.config/ulpm")
    fi

    if [[ -n "$dl_host_dir" ]]; then
        case "$dl_mode" in
            read-write) bwrap_args+=(--bind "$dl_host_dir" "$dl_host_dir") ;;
            read)       bwrap_args+=(--ro-bind "$dl_host_dir" "$dl_host_dir") ;;
            none)       ;;
            *)
                error "Unknown Downloads filesystem mode: $dl_mode"
                _cleanup_sandbox_instance
                trap - EXIT
                return 1
                ;;
        esac
    fi

    local custom_fs_entries
    custom_fs_entries="$(jq -r '.filesystem.custom[]? | "\(.path)\t\(.mode)"' <<< "$granted_json" 2>/dev/null || true)"
    if [[ -n "$custom_fs_entries" ]]; then
        local c_path c_mode real_c rc=0
        while IFS=$'\t' read -r c_path c_mode; do
            [[ -n "$c_path" ]] || continue
            real_c="$(_ulpm_resolve_bind_source "$c_path")" || rc=$?
            if (( rc == 2 )); then
                error "Refusing sensitive custom bind source: $c_path"
                _cleanup_sandbox_instance
                trap - EXIT
                return 1
            elif (( rc != 0 )); then
                warn "Custom bind source does not exist: $c_path"
                continue
            fi
            case "$c_mode" in
                read)       bwrap_args+=(--ro-bind "$real_c" "$c_path") ;;
                read-write) bwrap_args+=(--bind "$real_c" "$c_path") ;;
                *)
                    error "Unknown custom bind mode '$c_mode' for '$c_path'"
                    _cleanup_sandbox_instance
                    trap - EXIT
                    return 1
                    ;;
            esac
        done <<< "$custom_fs_entries"
    fi

    if (( strict_flag )) || [[ "$allow_gui" != "true" || -z "${DISPLAY:-}" ]]; then
        bwrap_args+=(--unshare-ipc)
    fi

    if [[ "$allow_net" != "true" ]]; then
        bwrap_args+=(--unshare-net)
    else
        bwrap_args+=(--share-net)
        local real_resolv
        real_resolv="$(realpath /etc/resolv.conf 2>/dev/null || echo "/etc/resolv.conf")"
        [[ -f "$real_resolv" ]] && bwrap_args+=(--ro-bind-try "$real_resolv" "$real_resolv")
        bwrap_args+=(
            --ro-bind-try /etc/resolv.conf /etc/resolv.conf
            --ro-bind-try /etc/hosts /etc/hosts
            --ro-bind-try /etc/nsswitch.conf /etc/nsswitch.conf
            --ro-bind-try /etc/gai.conf /etc/gai.conf
            --ro-bind-try /run/systemd/resolve /run/systemd/resolve
            --ro-bind-try /etc/ssl /etc/ssl
            --ro-bind-try /etc/pki /etc/pki
            --ro-bind-try /etc/ca-certificates /etc/ca-certificates
            --ro-bind-try /usr/share/ca-certificates /usr/share/ca-certificates
        )
    fi

    local etc_item
    for etc_item in alternatives ld.so.cache ld.so.conf ld.so.conf.d \
        fonts X11 xdg gtk-2.0 gtk-3.0 gtk-4.0 pulse vulkan glvnd \
        timezone os-release machine-id passwd group; do
        bwrap_args+=(--ro-bind-try "/etc/$etc_item" "/etc/$etc_item")
    done

    if [[ "$dev_input" == "true" ]]; then
        bwrap_args+=(
            --dev-bind-try /dev/input /dev/input
            --dev-bind-try /dev/uinput /dev/uinput
        )
        local js
        for js in /dev/js[0-9]*; do
            [[ -e "$js" ]] && bwrap_args+=(--dev-bind-try "$js" "$js")
        done
    fi

    if [[ "$dev_hidraw" == "true" ]]; then
        shopt -s nullglob
        local hr
        for hr in /dev/hidraw*; do
            [[ -e "$hr" ]] && bwrap_args+=(--dev-bind-try "$hr" "$hr")
        done
        shopt -u nullglob
    fi

    [[ "$dev_usb" == "true" ]] && bwrap_args+=(--dev-bind-try /dev/bus/usb /dev/bus/usb)
    [[ "$dev_kvm" == "true" ]] && bwrap_args+=(--dev-bind-try /dev/kvm /dev/kvm)

    bwrap_args+=(
        --ro-bind-try /run/udev /run/udev
        --ro-bind-try /usr/share/fonts /usr/share/fonts
        --ro-bind-try /usr/share/themes /usr/share/themes
        --ro-bind-try /usr/share/icons /usr/share/icons
        --perms 0700 --dir "$run_user_dir"
        --bind "$app_data_dir/config" "$HOME/.config"
        --bind "$app_data_dir/data" "$HOME/.local/share"
        --bind "$app_data_dir/cache" "$HOME/.cache"
        --ro-bind "$app_payload_dir" /app
    )

    if [[ "$allow_gpu" == "true" && "$dev_dri" == "true" ]]; then
        bwrap_args+=(
            --dev-bind-try /dev/dri /dev/dri
            --ro-bind-try /usr/share/vulkan /usr/share/vulkan
            --ro-bind-try /usr/share/glvnd /usr/share/glvnd
        )
        shopt -s nullglob
        local dev
        for dev in /dev/nvidia* /dev/nvidia-uvm* /dev/nvidia-modeset*; do
            [[ -e "$dev" ]] && bwrap_args+=(--dev-bind-try "$dev" "$dev")
        done
        shopt -u nullglob
    fi

    if [[ "$allow_audio" == "true" ]]; then
        bwrap_args+=(--dev-bind-try /dev/snd /dev/snd)
        local pulse_sock="$run_user_dir/pulse/native"
        if [[ "${PULSE_SERVER:-}" =~ ^unix:(.+)$ ]]; then
            pulse_sock="${BASH_REMATCH[1]}"
        fi
        bwrap_args+=(
            --bind-try "$pulse_sock" "$pulse_sock"
            --bind-try "$run_user_dir/pipewire-0" "$run_user_dir/pipewire-0"
        )
    fi

    [[ -f "$HOME/.config/user-dirs.dirs" ]] && bwrap_args+=(--ro-bind-try "$HOME/.config/user-dirs.dirs" "$HOME/.config/user-dirs.dirs")

    # [ULPM v6.1] GUI: multiple X11 sockets, writable /tmp/.X11-unix, Wayland,
    # ULPM_HOST_* — factored into _ulpm_bind_gui_sockets.
    if [[ "$allow_gui" == "true" ]]; then
        local x11_allowed=true
        (( strict_flag )) && x11_allowed=false
        _ulpm_bind_gui_sockets isolated "$run_user_dir" bwrap_args "$x11_allowed"
    fi

    # D-Bus: filtered proxy only. Without a proxy there is no session bus
    # unless the user explicitly asks for unfiltered access. --strict cuts it.
    local session_bus
    local unfiltered=false
    [[ "${ULPM_DBUS_UNFILTERED:-0}" == "1" ]] && unfiltered=true
    (( strict_flag )) && unfiltered=false

    if (( strict_flag == 0 )) && [[ "$allow_gui" == "true" ]] && \
       session_bus="$(session_bus_socket "$run_user_dir")"; then
        if [[ -n "${ULPM_SESSION_MODE:-}" ]]; then
            # The session launches its own bus; expose the host bus only when
            # the user explicitly consented to unfiltered access.
            if [[ "$unfiltered" == "true" ]]; then
                bwrap_args+=(
                    --bind-try "$session_bus" "$run_user_dir/host-bus"
                    --setenv ULPM_HOST_DBUS_ADDRESS "unix:path=$run_user_dir/host-bus"
                )
            fi
        elif ! _ulpm_dbus_rules_valid "$effective_json"; then
            error "Invalid D-Bus talk/own rule in the manifest; refusing the session bus."
            _cleanup_sandbox_instance
            trap - EXIT
            return 1
        elif command -v xdg-dbus-proxy >/dev/null 2>&1; then
            dbus_proxy_dir="$(mktemp -d "$cache_dir/dbus_proxy_${instance_id}.XXXXXX")"
            local proxy_socket="$dbus_proxy_dir/bus"
            local -a proxy_args=()
            mapfile -t proxy_args < <(_ulpm_dbus_proxy_args "$app_id" "$session_bus" "$proxy_socket" "$effective_json")

            if [[ -n "${ULPM_DBUS_EXTRA:-}" ]]; then
                local extra
                for extra in $ULPM_DBUS_EXTRA; do
                    case "$extra" in
                        --talk=*|--own=*)
                            _ulpm_valid_dbus_rule "${extra#*=}" || {
                                error "Invalid rule in ULPM_DBUS_EXTRA: $extra"
                                return 1
                            }
                            proxy_args+=("$extra")
                            ;;
                        *)
                            error "Unsupported ULPM_DBUS_EXTRA argument: $extra"
                            return 1
                            ;;
                    esac
                done
            fi

            "${proxy_args[@]}" &
            dbus_pid=$!

            local proxy_wait=0
            while [[ ! -S "$proxy_socket" ]] && (( proxy_wait < 20 )); do
                if ! kill -0 "$dbus_pid" 2>/dev/null; then
                    break
                fi
                sleep 0.05
                proxy_wait=$((proxy_wait + 1))
            done

            if [[ -S "$proxy_socket" ]]; then
                bwrap_args+=(
                    --bind "$proxy_socket" "$run_user_dir/bus"
                    --setenv DBUS_SESSION_BUS_ADDRESS "unix:path=$run_user_dir/bus"
                )
            else
                kill "$dbus_pid" 2>/dev/null || true
                wait "$dbus_pid" 2>/dev/null || true
                dbus_pid=""
                if [[ "$unfiltered" == "true" ]]; then
                    warn "Filtered D-Bus proxy failed; using explicitly allowed unfiltered bus."
                    bwrap_args+=(
                        --bind-try "$session_bus" "$run_user_dir/bus"
                        --setenv DBUS_SESSION_BUS_ADDRESS "unix:path=$run_user_dir/bus"
                    )
                else
                    warn "Filtered D-Bus proxy failed; running without a session bus."
                fi
            fi
        elif [[ "$unfiltered" == "true" ]]; then
            bwrap_args+=(
                --bind-try "$session_bus" "$run_user_dir/bus"
                --setenv DBUS_SESSION_BUS_ADDRESS "unix:path=$run_user_dir/bus"
            )
        else
            warn "xdg-dbus-proxy is not installed; running without a session bus (ULPM_DBUS_UNFILTERED=1 explicitly allows unfiltered access)."
        fi
    fi

    for b in "${custom_binds[@]}"; do
        local h_dir="${b%%:*}"
        local d_dir="${b#*:}"
        local real_custom_h rc=0
        real_custom_h="$(_ulpm_resolve_bind_source "$h_dir")" || rc=$?
        if (( rc == 2 )); then
            error "Refusing sensitive host bind source: $h_dir"
            _cleanup_sandbox_instance
            trap - EXIT
            return 1
        elif (( rc != 0 )); then
            warn "Host bind source does not exist: $h_dir"
            continue
        fi
        if _ulpm_valid_bind_dest "$d_dir"; then
            bwrap_args+=(--bind "$real_custom_h" "$d_dir")
        else
            warn "Skipping unsafe bind destination: $d_dir"
        fi
    done

    for env_var in "${ENV_WHITELIST[@]}"; do
        if [[ "$allow_gui" != "true" ]] && [[ "$env_var" =~ (DISPLAY|WAYLAND) ]]; then
            continue
        fi
        if (( strict_flag )) && [[ "$env_var" =~ ^(DISPLAY|XAUTHORITY)$ ]]; then
            continue
        fi
        if [[ -n "${!env_var:-}" ]]; then
            bwrap_args+=(--setenv "$env_var" "${!env_var}")
        fi
    done

    # Hardened Seccomp BPF injection
    local seccomp_bpf="${ULPM_SECCOMP_FILTER:-${ULPM_CONFIG_HOME:-${XDG_CONFIG_HOME:-$HOME/.config}/ulpm}/seccomp/default.bpf}"
    local seccomp_fd_arg=()
    if [[ "$cli_profile" == "strict" ]] && [[ -f "$seccomp_bpf" && -r "$seccomp_bpf" ]]; then
        exec 9<"$seccomp_bpf"
        seccomp_fd_arg=(--seccomp 9)
    fi

    local sandbox_exec="/app/${real_exec#"$app_payload_dir/"}"

    local host_multiarch=""
    case "$(detect_arch)" in
        amd64)   host_multiarch="/usr/lib/x86_64-linux-gnu" ;;
        arm64)   host_multiarch="/usr/lib/aarch64-linux-gnu" ;;
        armhf)   host_multiarch="/usr/lib/arm-linux-gnueabihf" ;;
        i386)    host_multiarch="/usr/lib/i386-linux-gnu" ;;
        riscv64) host_multiarch="/usr/lib/riscv64-linux-gnu" ;;
    esac

    local ld_paths="/app/lib:/app/usr/lib:/app/lib64:/app/usr/lib64"
    [[ -n "$host_multiarch" ]] && ld_paths="${ld_paths}:${host_multiarch}"
    ld_paths="${ld_paths}:/usr/lib64:/usr/lib"

    bwrap_args+=(
        --setenv PATH "/app/bin:/app/usr/bin:/app:/usr/bin:/bin"
        --setenv LD_LIBRARY_PATH "$ld_paths"
        --setenv XDG_CONFIG_HOME "$HOME/.config"
        --setenv XDG_DATA_HOME "$HOME/.local/share"
        --setenv XDG_CACHE_HOME "$HOME/.cache"
        --setenv XDG_DATA_DIRS "/app/share:/app/usr/share:/usr/share:/usr/local/share"
    )

    log "Launching application [$app_id] via Bubblewrap sandbox (Instance: $instance_id${ULPM_SESSION_MODE:+, Mode: $ULPM_SESSION_MODE})..."
    local app_exit_code=0
    if (( ${#seccomp_fd_arg[@]} > 0 )); then
        "${bwrap_args[@]}" "${seccomp_fd_arg[@]}" "$sandbox_exec" \
            ${extra_app_flags[@]+"${extra_app_flags[@]}"} \
            ${sanitized_args[@]+"${sanitized_args[@]}"} || app_exit_code=$?
        exec 9<&- 2>/dev/null || true
    else
        "${bwrap_args[@]}" "$sandbox_exec" \
            ${extra_app_flags[@]+"${extra_app_flags[@]}"} \
            ${sanitized_args[@]+"${sanitized_args[@]}"} || app_exit_code=$?
    fi

    _cleanup_sandbox_instance
    trap - EXIT
    (( payload_integrity_failed )) && return 1
    return "$app_exit_code"
}