#!/usr/bin/env bash
# ==============================================================================
# lib/permissions.sh - Declarative permission normalization and user consent
# Least-privilege by default; broad compatibility profiles are explicit/named.
# ==============================================================================

_ulpm_permissions_minimal() {
    cat <<'JSON'
{"network":false,"gpu":false,"audio":false,"gui":false,"filesystem":{"home":"isolated","downloads":"none","removable":"none","custom":[]},"devices":{"dri":false,"input":false,"hidraw":false,"usb":false,"kvm":false,"framebuffer":false},"dbus":{"session":{"talk":[],"own":[]},"system":false},"ipc":{"shared_memory":false}}
JSON
}

# Canonicalize a manifest's permissions. Unknown modes and malformed values are
# rejected instead of being silently widened.
_ulpm_permissions_normalize() {
    local src="${1:-}" normalized custom='[]' count i c_path c_mode
    [[ -n "$src" ]] || src='{}'
    jq -e 'type == "object"' <<< "$src" >/dev/null 2>&1 || {
        error "Invalid manifest JSON for permissions."
        return 1
    }

    normalized="$(jq -c '
        def boolval($v; $d; $label):
            (if $v == null then $d else $v end) as $x |
            if ($x | type) == "boolean" then $x
            else error($label + " must be a boolean") end;
        def modeval($v; $allowed; $d; $label):
            (if $v == null then $d else $v end) as $x |
            if ($x | type) != "string" then error($label + " must be a string")
            elif ($allowed | index($x)) == null then error($label + " has unknown value: " + $x)
            else $x end;
        def strarray($v; $label):
            (if $v == null then [] else $v end) as $x |
            if ($x | type) != "array" then error($label + " must be an array")
            elif ($x | length) > 256 then error($label + " has more than 256 entries")
            elif ($x | any(.[]; type != "string" or length == 0)) then error($label + " must contain non-empty strings")
            elif ($x | any(.[]; length > 255)) then error($label + " entries must be at most 255 characters")
            else $x end;
        . as $m |
        ($m.permissions // null) as $p0 |
        ($p0 // {}) as $p |
        ($p.filesystem // {}) as $fs |
        ($p.devices // {}) as $dev |
        ($p.dbus // {}) as $dbus |
        ($dbus.session // {}) as $sess |
        ($p.ipc // {}) as $ipc |
        ($fs.custom // []) as $custom |
        ($p | keys - ["network","gpu","audio","gui","filesystem","devices","dbus","ipc"]) as $extra_p |
        ($fs | keys - ["home","downloads","removable","custom"]) as $extra_fs |
        ($dev | keys - ["dri","input","hidraw","usb","kvm","framebuffer"]) as $extra_dev |
        ($dbus | keys - ["session","system"]) as $extra_dbus |
        ($sess | keys - ["talk","own"]) as $extra_sess |
        ($ipc | keys - ["shared_memory"]) as $extra_ipc |
        if ($extra_p | length) > 0 then error("permissions: unknown field(s): " + ($extra_p | join(", ")))
        elif ($extra_fs | length) > 0 then error("permissions.filesystem: unknown field(s): " + ($extra_fs | join(", ")))
        elif ($extra_dev | length) > 0 then error("permissions.devices: unknown field(s): " + ($extra_dev | join(", ")))
        elif ($extra_dbus | length) > 0 then error("permissions.dbus: unknown field(s): " + ($extra_dbus | join(", ")))
        elif ($extra_sess | length) > 0 then error("permissions.dbus.session: unknown field(s): " + ($extra_sess | join(", ")))
        elif ($extra_ipc | length) > 0 then error("permissions.ipc: unknown field(s): " + ($extra_ipc | join(", ")))
        elif ($custom | type) != "array" then error("permissions.filesystem.custom must be an array")
        elif ($custom | length) > 256 then error("permissions.filesystem.custom has more than 256 entries")
        elif ($custom | any(.[]; (type != "object")
                or ((.path | type) != "string")
                or ((.mode | type) != "string")
                or ((keys - ["path","mode"]) | length) > 0)) then
            error("permissions.filesystem.custom entries accept only string path and mode")
        else
        {
          network: boolval($p.network; (if $p0 == null then ($m.network // false) else false end); "permissions.network"),
          gpu: boolval($p.gpu; false; "permissions.gpu"),
          audio: boolval($p.audio; false; "permissions.audio"),
          gui: boolval($p.gui; false; "permissions.gui"),
          filesystem: {
            home: modeval($fs.home; ["isolated","read","ro","read-write","rw"]; "isolated"; "permissions.filesystem.home"),
            downloads: modeval($fs.downloads; ["none","read","ro","read-write","rw"]; "none"; "permissions.filesystem.downloads"),
            removable: modeval($fs.removable; ["none","read","ro","read-write","rw"]; "none"; "permissions.filesystem.removable"),
            custom: $custom
          },
          devices: {
            dri: boolval($dev.dri; false; "permissions.devices.dri"),
            input: boolval($dev.input; false; "permissions.devices.input"),
            hidraw: boolval($dev.hidraw; false; "permissions.devices.hidraw"),
            usb: boolval($dev.usb; false; "permissions.devices.usb"),
            kvm: boolval($dev.kvm; false; "permissions.devices.kvm"),
            framebuffer: boolval($dev.framebuffer; false; "permissions.devices.framebuffer")
          },
          dbus: {
            session: {
              talk: strarray($sess.talk; "permissions.dbus.session.talk"),
              own: strarray($sess.own; "permissions.dbus.session.own")
            },
            system: boolval($dbus.system; false; "permissions.dbus.system")
          },
          ipc: { shared_memory: boolval($ipc.shared_memory; false; "permissions.ipc.shared_memory") }
        }
        end
    ' <<< "$src" 2>&1)" || {
        error "Invalid permissions: ${normalized#jq: error: }"
        return 1
    }

    # Normalize aliases to the canonical names.
    normalized="$(jq -c '
        .filesystem.home = (if .filesystem.home == "ro" then "read"
                            elif .filesystem.home == "rw" then "read-write"
                            else .filesystem.home end)
        | .filesystem.downloads = (if .filesystem.downloads == "ro" then "read"
                            elif .filesystem.downloads == "rw" then "read-write"
                            else .filesystem.downloads end)
        | .filesystem.removable = (if .filesystem.removable == "ro" then "read"
                            elif .filesystem.removable == "rw" then "read-write"
                            else .filesystem.removable end)
    ' <<< "$normalized")" || return 1

    count="$(jq '.filesystem.custom | length' <<< "$normalized")" || return 1
    for ((i = 0; i < count; i++)); do
        c_path="$(jq -r --argjson i "$i" '.filesystem.custom[$i].path' <<< "$normalized")"
        c_mode="$(jq -r --argjson i "$i" '.filesystem.custom[$i].mode' <<< "$normalized")"
        [[ ${#c_path} -le 4096 ]] || {
            error "Custom bind path exceeds 4096 characters."
            return 1
        }
        _ulpm_valid_bind_dest "$c_path" || {
            error "Unsafe custom bind path: '$c_path'"
            return 1
        }
        case "$c_mode" in
            ro|read) c_mode="read" ;;
            rw|read-write) c_mode="read-write" ;;
            *)
                error "Unknown custom bind mode '$c_mode' for '$c_path' (allowed: read, ro, read-write, rw)."
                return 1
                ;;
        esac
        custom="$(jq -c --arg p "$c_path" --arg m "$c_mode" '. + [{path:$p,mode:$m}]' <<< "$custom")" || return 1
    done
    jq -c --argjson c "$custom" '.filesystem.custom = $c' <<< "$normalized"
}

# Named compatibility profiles. They are only applied when explicitly
# requested by a manifest field, a pack flag or a CLI flag.
_ulpm_compat_profile_json() {
    case "${1:-}" in
        desktop-compat)
            cat <<'JSON'
{"network":true,"gpu":true,"audio":true,"gui":true,"filesystem":{"downloads":"read-write","removable":"read"},"devices":{"dri":true,"input":true}}
JSON
            ;;
        gaming)
            cat <<'JSON'
{"network":true,"gpu":true,"audio":true,"gui":true,"filesystem":{"downloads":"read-write"},"devices":{"dri":true,"input":true,"hidraw":true,"usb":true}}
JSON
            ;;
        *)
            error "Unknown compatibility profile: '${1:-}' (known: desktop-compat, gaming)."
            return 1
            ;;
    esac
}

_ulpm_permissions_with_profile() {
    local base="${1:-}" profile="${2:-}" profile_json
    profile_json="$(_ulpm_compat_profile_json "$profile")" || return 1
    jq -c -s '.[0] * .[1]' <(printf '%s\n' "$base") <(printf '%s\n' "$profile_json")
}

_ulpm_permissions_hash() {
    local json="${1:-}"
    jq -S -c . <<< "$json" | sha256sum | awk '{print $1}'
}

# ------------------------------------------------------------------------------
# Sensitive host paths
# ------------------------------------------------------------------------------

_ulpm_sensitive_paths() {
    local home="${HOME:-}"
    local cfg="${ULPM_CONFIG_HOME:-${XDG_CONFIG_HOME:-$HOME/.config}/ulpm}"
    local data="${ULPM_DATA_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/ulpm}"
    local cache="${ULPM_CACHE_HOME:-${XDG_CACHE_HOME:-$HOME/.cache}/ulpm}"
    local state="${ULPM_STATE_HOME:-${XDG_STATE_HOME:-$HOME/.local/state}/ulpm}"
    printf '%s\n' \
        "$home/.ssh" \
        "$home/.gnupg" \
        "$home/.pki" \
        "$home/.aws" \
        "$home/.kube" \
        "$home/.config/gh" \
        "$cfg" \
        "$home/.config/ulpm" \
        "$data" \
        "${ULPM_APPS_DIR:-$data/apps}" \
        "${ULPM_RUNTIMES_DIR:-$data/runtimes}" \
        "${ULPM_KEYS_DIR:-$cfg/keys}" \
        "${ULPM_OVERRIDES_DIR:-$cfg/overrides}" \
        "${ULPM_CONSENTS_DIR:-$cfg/consents}" \
        "${ULPM_DB:-$data/installed.db}" \
        "$cache" \
        "$state" \
        "$home/.var/app" \
        "$home/.local/share/keyrings" \
        "$home/.config/keyrings" \
        "$home/.gnome2/keyrings" \
        "$home/.mozilla" \
        "$home/.config/google-chrome" \
        "$home/.config/chromium" \
        "$home/.config/BraveSoftware" \
        "$home/.config/microsoft-edge" \
        "$home/.config/vivaldi" \
        "$home/.config/opera"
}

# True when $1 is, contains or is contained in a sensitive path. The argument
# must already be a resolved real path.
_ulpm_path_is_sensitive() {
    local real="${1:-}" sensitive real_s
    [[ -n "$real" ]] || return 1
    while IFS= read -r sensitive; do
        [[ -n "$sensitive" ]] || continue
        real_s="$(realpath -m -- "$sensitive" 2>/dev/null || printf '%s' "$sensitive")"
        if [[ "$real" == "$real_s" || "$real_s" == "$real"/* || "$real" == "$real_s"/* ]]; then
            return 0
        fi
    done < <(_ulpm_sensitive_paths)
    return 1
}

# Resolve a bind source and check it against the sensitive-path denylist.
# 0 = allowed (prints the real path), 1 = missing, 2 = sensitive/refused.
_ulpm_resolve_bind_source() {
    local src="${1:-}" real
    [[ -n "$src" && -e "$src" ]] || return 1
    real="$(realpath -e -- "$src" 2>/dev/null)" || return 1
    case "$real" in
        /proc|/proc/*|/sys|/sys/*|/dev|/dev/*|/run|/run/*)
            return 2
            ;;
    esac
    if _ulpm_path_is_sensitive "$real"; then
        return 2
    fi
    printf '%s\n' "$real"
}

# ------------------------------------------------------------------------------
# Revocation store (format 2: every entry is scoped to its issuer)
# ------------------------------------------------------------------------------

_repo_revocations_file() {
    printf '%s/revoked.json\n' "${ULPM_CONFIG_HOME:-${XDG_CONFIG_HOME:-$HOME/.config}/ulpm}"
}

# Normalize old (unscoped) and new stores. Legacy entries are retained for
# inspection but never enforced: their issuer is unknown.
_ulpm_revocations_normalized() {
    local file raw
    file="$(_repo_revocations_file)"
    raw='{"format":2,"keys":[],"packages":[],"legacy":[]}'
    if [[ -e "$file" ]]; then
        [[ -f "$file" && ! -L "$file" ]] || { error "Refusing unsafe revocation store: $file"; return 1; }
        raw="$(cat -- "$file")" || return 1
    fi
    jq -c '
        if type != "object" then error("invalid revocation store")
        elif (.format // 1) >= 2 then
            {format:2,
             keys: ((.keys // []) | map(select(type == "object"))),
             packages: ((.packages // []) | map(select(type == "object"))),
             legacy: (.legacy // [])}
        else
            {format:2, keys:[], packages:[],
             legacy: (((.keys // []) | map({kind:"key", fingerprint:(. | tostring)}))
                   + ((.packages // []) | map({kind:"package"} + .)))}
        end
    ' <<< "$raw"
}

_ulpm_revocations_write() {
    local content="$1"
    durable_write "$(_repo_revocations_file)" "$content" 600
}

_ulpm_revocations_merge_index() {
    local index="$1" issuer="${2:-}" current incoming merged
    [[ -n "$issuer" ]] || { error "Revocation issuer fingerprint is required."; return 1; }
    current="$(_ulpm_revocations_normalized)" || return 1
    incoming="$(jq -c --arg issuer "$issuer" '
        {keys: ((.revocations.keys // []) | map({issuer:$issuer, fingerprint:(. | tostring | ascii_downcase)})),
         packages: ((.revocations.packages // []) | map({issuer:$issuer, id, version, arch:(.arch // "all")}))}
    ' "$index")" || return 1
    merged="$(jq -c -s '
        .[0] as $old | .[1] as $new |
        {format:2,
         keys: (($old.keys + $new.keys) | unique_by(.issuer + "|" + .fingerprint)),
         packages: (($old.packages + $new.packages) | unique_by(.issuer + "|" + .id + "|" + .version + "|" + .arch)),
         legacy: ($old.legacy // [])}
    ' <(printf '%s' "$current") <(printf '%s' "$incoming"))" || return 1
    _ulpm_revocations_write "$merged"
}

_ulpm_key_is_revoked() {
    local fp="${1:-}" normalized
    [[ -n "$fp" ]] || return 1
    normalized="$(_ulpm_revocations_normalized)" || return 1
    jq -e --arg fp "$fp" '
        (.keys // []) | any(.[]; .issuer == $fp and .fingerprint == $fp)
    ' <<< "$normalized" >/dev/null 2>&1
}

_ulpm_package_is_revoked() {
    local id="${1:-}" version="${2:-}" arch="${3:-all}" signer="${4:-}" normalized pkg_arch pkg_ver r_arch r_ver
    [[ -n "$id" && -n "$version" && -n "$signer" ]] || return 1
    pkg_arch="$(normalize_arch_name "${arch:-all}")"
    pkg_ver="$(_ulpm_canonical_version "$version")"
    normalized="$(_ulpm_revocations_normalized)" || return 1
    while IFS=$'\t' read -r r_arch r_ver; do
        [[ "$(_ulpm_canonical_version "$r_ver")" == "$pkg_ver" ]] || continue
        r_arch="$(normalize_arch_name "${r_arch:-all}")"
        [[ "$r_arch" == "$pkg_arch" || "$r_arch" == "all" ]] || continue
        return 0
    done < <(jq -r --arg id "$id" --arg signer "$signer" '
        .packages[]? | select(.issuer == $signer and .id == $id)
        | [(.arch // "all"), (.version // "")] | @tsv
    ' <<< "$normalized")
    return 1
}

cmd_revocations() {
    local action="${1:-list}" issuer="" all=0
    shift || true
    case "$action" in
        list)
            _ulpm_revocations_normalized | jq .
            ;;
        clear)
            while (( $# )); do
                case "$1" in
                    --issuer)
                        [[ -n "${2:-}" ]] || { error '--issuer requires a fingerprint'; return 2; }
                        issuer="$2"; shift 2
                        ;;
                    --all) all=1; shift ;;
                    *) error "Unknown revocations clear option: $1"; return 2 ;;
                esac
            done
            if (( all == 0 )) && [[ -z "$issuer" ]]; then
                error 'Usage: ulpm revocations clear --issuer <fingerprint>|--all'
                return 2
            fi
            local current updated
            current="$(_ulpm_revocations_normalized)" || return 1
            if (( all )); then
                updated='{"format":2,"keys":[],"packages":[],"legacy":[]}'
            else
                updated="$(jq -c --arg issuer "$issuer" '
                    .keys |= map(select(.issuer != $issuer))
                    | .packages |= map(select(.issuer != $issuer))
                    | .format = 2
                ' <<< "$current")" || return 1
            fi
            _ulpm_revocations_write "$updated" || return 1
            info "Local revocation entries cleared."
            ;;
        *)
            error 'Usage: ulpm revocations <list|clear [--issuer <fp>|--all]>'
            return 2
            ;;
    esac
}

# ------------------------------------------------------------------------------
# Consent records: ~/.config/ulpm/consents/<app_id>.json
# ------------------------------------------------------------------------------

_ulpm_consents_dir() {
    printf '%s\n' "${ULPM_CONSENTS_DIR:-${ULPM_CONFIG_HOME:-${XDG_CONFIG_HOME:-$HOME/.config}/ulpm}/consents}"
}

_ulpm_consent_file() {
    printf '%s/%s.json\n' "$(_ulpm_consents_dir)" "${1:-}"
}

_ulpm_consent_write() {
    local app_id="${1:-}" requested="${2:-}" publisher="${3:-unknown}" profile="${4:-}"
    local dir file tmp hash now
    [[ -n "$app_id" ]] || return 1
    is_safe_app_id "$app_id" || { error "Unsafe application id for consent: $app_id"; return 1; }
    jq -e 'type == "object"' <<< "$requested" >/dev/null 2>&1 || return 1

    dir="$(_ulpm_consents_dir)"
    (umask 077 && mkdir -p -- "$dir") || return 1
    chmod 700 -- "$dir" 2>/dev/null || true
    file="$dir/$app_id.json"
    [[ ! -L "$file" ]] || { error "Refusing symlinked consent record: $file"; return 1; }

    hash="$(_ulpm_permissions_hash "$requested")"
    now="$(date +%s)"
    tmp="$(mktemp "$dir/.${app_id}.XXXXXX")" || return 1
    if ! jq -n --arg id "$app_id" --arg pub "$publisher" --arg hash "$hash" \
        --argjson req "$requested" --arg profile "$profile" --argjson now "$now" \
        '{format:1, app_id:$id, publisher:$pub, requested_sha256:$hash,
          requested:$req, granted:$req,
          profile:(if $profile == "" then null else $profile end),
          granted_at:$now, updated_at:$now}' > "$tmp"; then
        rm -f -- "$tmp"
        return 1
    fi
    chmod 600 -- "$tmp" 2>/dev/null || true
    sync_file "$tmp" 2>/dev/null || true
    if ! mv -f -- "$tmp" "$file"; then
        rm -f -- "$tmp"
        return 1
    fi
    sync_dir "$dir" 2>/dev/null || true
}

# Print the stored granted permissions when the record matches this app,
# publisher and exact requested permission set.
_ulpm_consent_load() {
    local app_id="${1:-}" requested="${2:-}" publisher="${3:-unknown}"
    local dir file granted real_dir real_file
    dir="$(_ulpm_consents_dir)"
    file="$dir/$app_id.json"
    [[ -f "$file" && ! -L "$file" ]] || return 1
    real_dir="$(realpath -e -- "$dir" 2>/dev/null)" || return 1
    real_file="$(realpath -e -- "$file" 2>/dev/null)" || return 1
    [[ "$real_file" == "$real_dir"/* ]] || return 1
    jq -e 'type == "object" and .format == 1' "$file" >/dev/null 2>&1 || return 1
    [[ "$(jq -r '.app_id // empty' "$file")" == "$app_id" ]] || return 1
    [[ "$(jq -r '.publisher // "unknown"' "$file")" == "$publisher" ]] || return 1
    [[ "$(jq -r '.requested_sha256 // empty' "$file")" == "$(_ulpm_permissions_hash "$requested")" ]] || return 1
    granted="$(jq -c '.granted // empty' "$file" 2>/dev/null || true)"
    [[ -n "$granted" ]] || return 1
    [[ "$(jq -S -c . <<< "$granted")" == "$(jq -S -c . <<< "$requested")" ]] || return 1
    printf '%s\n' "$granted"
}

_ulpm_permissions_describe() {
    local json="${1:-}"
    jq -r '
        "  network: \(.network)  gpu: \(.gpu)  audio: \(.audio)  gui: \(.gui)",
        "  home: \(.filesystem.home)  downloads: \(.filesystem.downloads)  removable media: \(.filesystem.removable)",
        "  devices: dri=\(.devices.dri) input=\(.devices.input) hidraw=\(.devices.hidraw) usb=\(.devices.usb) kvm=\(.devices.kvm) framebuffer=\(.devices.framebuffer)",
        "  system dbus: \(.dbus.system)  shared /dev/shm: \(.ipc.shared_memory)",
        (if (.filesystem.custom | length) > 0 then
            "  custom binds: " + ([.filesystem.custom[] | "\(.path) (\(.mode))"] | join(", "))
         else empty end),
        (if (.dbus.session.talk | length) > 0 then
            "  dbus talk: " + (.dbus.session.talk | join(", "))
         else empty end),
        (if (.dbus.session.own | length) > 0 then
            "  dbus own: " + (.dbus.session.own | join(", "))
         else empty end),
        (if .gui then
            "  dbus defaults (gui): own org.mpris.MediaPlayer2.*; talk notifications, screensaver, power inhibit, portals, StatusNotifierWatcher",
            "  gui grants X11 and Wayland sockets; X11 has no per-window isolation (--strict keeps Wayland only)"
         else empty end)
    ' <<< "$json" 2>/dev/null | cat -v || true
}

_ulpm_consent_text() {
    local app_id="${1:-}" requested="${2:-}" profile="${3:-}" publisher="${4:-}" mode="${5:-app}" provenance="${6:-}"
    local dl_mode dl_target=""
    dl_mode="$(jq -r '.filesystem.downloads // "none"' <<< "$requested" 2>/dev/null || printf 'none')"
    if [[ "$dl_mode" != "none" ]] && declare -F resolve_host_downloads_dir >/dev/null 2>&1; then
        dl_target="$(resolve_host_downloads_dir 2>/dev/null || true)"
    fi
    printf '\n[ulpm] Permissions requested by %s:\n' "$app_id"
    _ulpm_permissions_describe "$requested"
    if [[ "$dl_mode" != "none" ]]; then
        printf '  downloads (%s) resolved target: %s\n' "$dl_mode" "${dl_target:-<unavailable or refused>}"
    fi
    [[ -n "$profile" ]] && printf '  explicit compatibility profile: %s\n' "$profile"
    [[ -n "$publisher" ]] && printf '  publisher fingerprint: %s\n' "$publisher"
    if [[ "$mode" == "rootfs" ]]; then
        printf '  execution mode: rootfs (host-root namespace; filesystem.home and manifest custom binds are not applied)\n'
        printf '  rootfs mount points are internal to the payload; host binds still follow the granted permissions\n'
    fi
    if [[ -n "$provenance" ]]; then
        printf '  package provenance (converted, not first-party): %s\n' "$(printf '%s' "$provenance" | cat -v)"
    fi
    printf 'Grant these permissions? [y/N] '
}

# Ask the user to grant the requested permissions. Only an interactive
# terminal gets a prompt; everything else declines (least privilege).
_ulpm_consent_ask() {
    local app_id="${1:-}" requested="${2:-}" profile="${3:-}" publisher="${4:-}" mode="${5:-app}" provenance="${6:-}" tty=/dev/tty answer
    [[ -t 0 && -r "$tty" ]] || return 1
    _ulpm_consent_text "$app_id" "$requested" "$profile" "$publisher" "$mode" "$provenance" > "$tty"
    IFS= read -r answer < "$tty" || return 1
    case "${answer,,}" in
        y|yes|o|oui) return 0 ;;
        *) return 1 ;;
    esac
}

# Resolve the granted set for a run: valid stored consent, else an interactive
# prompt, else least privilege. Never grants implicitly.
_ulpm_consent_resolve() {
    local app_id="${1:-}" requested="${2:-}" publisher="${3:-unknown}" profile="${4:-}" mode="${5:-app}" provenance="${6:-}" granted
    if granted="$(_ulpm_consent_load "$app_id" "$requested" "$publisher")"; then
        printf '%s\n' "$granted"
        return 0
    fi
    if _ulpm_consent_ask "$app_id" "$requested" "$profile" "$publisher" "$mode" "$provenance"; then
        _ulpm_consent_write "$app_id" "$requested" "$publisher" "$profile" || return 1
        printf '%s\n' "$requested"
        return 0
    fi
    _ulpm_permissions_minimal
}
