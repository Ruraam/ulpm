#!/usr/bin/env bash
# ==============================================================================
# lib/manage.sh - Application Lifecycle, Unified Installer & Integration Engine
# ULPM v6.0.0 Architecture Engine (v5.3 Proven Database, Rollback & Sandboxing)
# ==============================================================================

refresh_desktop_environment() {
    local data_home="${XDG_DATA_HOME:-$HOME/.local/share}"
    local apps_dir="$data_home/applications"
    local icons_base="$data_home/icons/hicolor"
    [[ -d "$apps_dir" ]] || mkdir -p "$apps_dir" 2>/dev/null || true
    if command -v update-desktop-database >/dev/null 2>&1; then
        update-desktop-database "$apps_dir" 2>/dev/null || true
    fi
    if command -v gtk-update-icon-cache >/dev/null 2>&1; then
        [[ -d "$icons_base" ]] && gtk-update-icon-cache -q -t "$icons_base" 2>/dev/null || true
    fi
}

_desktop_escape_value() {
    local value="$1"
    value="${value//\\/\\\\}"
    value="${value//$'\n'/ }"
    value="${value//$'\r'/}"
    value="${value//\;/\\;}"
    value="${value//\#/\\#}"
    printf '%s' "$value"
}

_valid_app_id() {
    [[ "${1:-}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ && "$1" != *..* ]]
}

_safe_managed_dir() {
    local path="${1:-}" resolved
    [[ -n "$path" ]] || return 1
    resolved="$(readlink -m -- "$path" 2>/dev/null)" || return 1
    [[ -n "$resolved" && "$resolved" != / && "$resolved" != "$HOME" ]]
}

_get_pkg_manifest() {
    local lpk_file="$1" raw
    if declare -F read_package_manifest >/dev/null 2>&1; then
        raw="$(read_package_manifest "$lpk_file")" || return 1
    else
        local cap tmp
        cap="$(_ulpm_manifest_cap)"
        tmp="$(mktemp "${TMPDIR:-/tmp}/ulpm-manifest.XXXXXX")" || return 1
        if ulpm_read_member_capped "$lpk_file" meta/manifest.json "$cap" "$tmp"; then
            raw="$(cat -- "$tmp")"
        elif ulpm_read_member_capped "$lpk_file" lpk.json "$cap" "$tmp"; then
            raw="$(cat -- "$tmp")"
        else
            rm -f -- "$tmp"
            return 1
        fi
        rm -f -- "$tmp"
    fi
    if declare -F manifest_validate_json >/dev/null 2>&1; then
        manifest_validate_json "$raw" >/dev/null || return 1
    fi
    printf '%s\n' "$raw"
}

_db_get_publisher_fingerprint() {
    local db_file="$1" app_id="$2" app_name="$3" fingerprint
    [[ -f "$db_file" && ! -L "$db_file" ]] || return 1
    fingerprint="$(awk -F'|' -v id="$app_id" -v name="$app_name" '
        ($1 == id || $2 == name) && NF >= 6 && length($6) == 64 { print $6; exit }
    ' "$db_file" 2>/dev/null || true)"
    [[ -n "$fingerprint" ]] || return 1
    printf '%s\n' "$fingerprint"
}

_manage_check_publisher_pin() {
    local old_fp="${1:-}" new_fp="${2:-}" app_label="${3:-application}"
    [[ -n "$old_fp" ]] || return 0
    [[ "$old_fp" == "$new_fp" ]] && return 0

    if [[ "${ULPM_ALLOW_KEY_ROTATION:-0}" == 1 ]]; then
        warn "Publisher key change accepted for '$app_label' (ULPM_ALLOW_KEY_ROTATION=1)."
        return 0
    fi

    if [[ -z "$new_fp" ]]; then
        error "Refusing upgrade of '$app_label': package is unsigned but a publisher key is pinned."
        error "Pinned fingerprint: $old_fp"
    else
        error "Publisher key mismatch for '$app_label' (possible supply-chain attack)."
        error "Pinned: $old_fp"
        error "Got:    $new_fp"
    fi
    error "If this key rotation is expected, re-run with ULPM_ALLOW_KEY_ROTATION=1."
    return 1
}

# A name is owned by the app_id and publisher that installed it first.
_manage_assert_name_owner() {
    local db_file="$1" name="$2" app_id="$3" new_fp="$4" owner owner_id owner_fp
    owner="$(_db_get_entry_by_name "$db_file" "$name" 2>/dev/null || true)"
    [[ -n "$owner" ]] || return 0
    IFS=$'\t' read -r owner_id owner_fp <<< "$owner"
    if [[ "$owner_id" == "$app_id" && "$owner_fp" == "$new_fp" ]]; then
        return 0
    fi
    if [[ "$owner_id" == "$app_id" && "${ULPM_ALLOW_KEY_ROTATION:-0}" == 1 ]]; then
        warn "Installation name '$name' accepted for '$app_id' after an explicit publisher rotation."
        return 0
    fi
    error "Installation name '$name' is owned by '$owner_id' (publisher ${owner_fp:-unpinned})."
    error "Package '$app_id' (publisher ${new_fp:-unsigned}) cannot claim it; use another name or remove the owner."
    return 1
}

_db_upsert_entry() {
    local db_file="$1" app_id="$2" app_name="$3" app_ver="$4" origin="$5" fingerprint="${6:-}"
    local db_dir db_tmp db_mode
    db_dir="$(dirname -- "$db_file")"
    mkdir -p -- "$db_dir" || return 1
    [[ ! -L "$db_file" ]] || return 1

    db_tmp="$(mktemp "$db_dir/.installed.db.XXXXXX")" || return 1
    if [[ -f "$db_file" ]]; then
        awk -F'|' -v id="$app_id" -v name="$app_name" '$1 != id && $2 != name' "$db_file" > "$db_tmp" || {
            rm -f -- "$db_tmp"
            return 1
        }
    fi
    printf '%s|%s|%s|%s|%s|%s\n' "$app_id" "$app_name" "$app_ver" "$(date +%s)" "$origin" "$fingerprint" >> "$db_tmp" || {
        rm -f -- "$db_tmp"
        return 1
    }
    db_mode="$(stat -c '%a' -- "$db_file" 2>/dev/null || stat -f '%Lp' -- "$db_file" 2>/dev/null || printf '600')"
    chmod "$db_mode" "$db_tmp" 2>/dev/null || true
    sync_file "$db_tmp" || { rm -f -- "$db_tmp"; return 1; }
    mv -f -- "$db_tmp" "$db_file" || { rm -f -- "$db_tmp"; return 1; }
    sync_dir "$db_dir" || return 1
}

_db_delete_entry() {
    local db_file="$1" app_id="$2" app_name="$3"
    [[ -f "$db_file" ]] || return 0
    local db_dir db_tmp
    db_dir="$(dirname -- "$db_file")"
    db_tmp="$(mktemp "$db_dir/.installed.db.XXXXXX")" || return 1
    awk -F'|' -v id="$app_id" -v name="$app_name" '$1 != id && $2 != name' "$db_file" > "$db_tmp" || {
        rm -f -- "$db_tmp"
        return 1
    }
    sync_file "$db_tmp" || { rm -f -- "$db_tmp"; return 1; }
    mv -f -- "$db_tmp" "$db_file" || { rm -f -- "$db_tmp"; return 1; }
    sync_dir "$db_dir" || return 1
}

_manage_resolve_installed_lpk() {
    local target="${1:-}"
    local apps_dir="${ULPM_APPS_DIR:-$HOME/.local/share/ulpm/apps}"
    local db_file="${ULPM_DB:-${ULPM_DATA_HOME:-$HOME/.local/share/ulpm}/installed.db}"

    if [[ -f "$target" ]]; then
        printf '%s\n' "$target"
        return 0
    fi

    local candidate
    for candidate in \
        "$apps_dir/$target/$target.lpk" \
        "$apps_dir/$target.lpk" \
        "$apps_dir/io.lpk.${target,,}.lpk" \
        "$apps_dir/io.lpk.${target,,}/io.lpk.${target,,}.lpk" \
        "$apps_dir/${target,,}/${target,,}.lpk"; do
        if [[ -f "$candidate" && -r "$candidate" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done

    if [[ -f "$db_file" ]]; then
        local id name _rest
        while IFS='|' read -r id name _rest; do
            if [[ "$id" == "$target" || "$name" == "$target" || "${id,,}" == "${target,,}" || "${name,,}" == "${target,,}" ]]; then
                for candidate in \
                    "$apps_dir/$name/$name.lpk" \
                    "$apps_dir/$name.lpk" \
                    "$apps_dir/$id/$id.lpk" \
                    "$apps_dir/$id.lpk" \
                    "$apps_dir/io.lpk.${name,,}.lpk"; do
                    if [[ -f "$candidate" && -r "$candidate" ]]; then
                        printf '%s\n' "$candidate"
                        return 0
                    fi
                done
            fi
        done < "$db_file"
    fi
    return 1
}

write_desktop_launcher() {
    local app_id="${1:-}" app_name="${2:-}"
    local desktop_dir="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
    local launcher exec_bin safe_name
    _valid_app_id "$app_id" || { error "Invalid application ID for desktop launcher: $app_id"; return 1; }
    [[ -n "$app_name" ]] || { error "Application name is empty."; return 1; }
    mkdir -p "$desktop_dir" || return 1
    launcher="$desktop_dir/$app_id.desktop"
    exec_bin="${ULPM_BIN:-ulpm}"
    safe_name="$(_desktop_escape_value "$app_name")"
    exec_bin="${exec_bin//\\/\\\\}"
    exec_bin="${exec_bin//\"/\\\"}"

    cat > "$launcher" <<EOF_DESKTOP
[Desktop Entry]
Type=Application
Name=$safe_name
Exec="$exec_bin" run "$app_id" %u
Icon=$app_id
Categories=Utility;Network;AudioVideo;Graphics;Development;
Terminal=false
StartupWMClass=$app_id
X-ULPM-Package=$safe_name
EOF_DESKTOP
    chmod 644 "$launcher"
}

_manage_cleanup_install() {
    local tmp_lpk="${1:-}" mnt_tmp="${2:-}"
    if [[ -n "$mnt_tmp" && -d "$mnt_tmp" ]]; then
        if declare -F safe_unmount >/dev/null 2>&1; then
            safe_unmount "$mnt_tmp" >/dev/null 2>&1 || true
        fi
        rm -rf -- "$mnt_tmp" 2>/dev/null || true
    fi
    [[ -n "$tmp_lpk" ]] && rm -f -- "$tmp_lpk"
    if [[ "${ULPM_TRANSACTION_ACTIVE:-0}" != 1 ]]; then
        release_lock >/dev/null 2>&1 || true
    fi
}

# ==============================================================================
# Declarative Permissions & Overrides Inspector / Modifier
# ==============================================================================

cmd_permissions() {
    local action="show" target=""
    case "${1:-}" in
        reset|revoke|grant)
            action="$1"
            target="${2:-}"
            ;;
        *)
            target="${1:-}"
            ;;
    esac

    [[ -n "$target" ]] || {
        error "Usage: ulpm permissions [show|grant|revoke|reset] <app_name|app_id>"
        return 1
    }

    local lpk_file
    lpk_file="$(_manage_resolve_installed_lpk "$target")" || {
        error "Application package not found for target: $target"
        return 1
    }

    local manifest_raw
    manifest_raw="$(_get_pkg_manifest "$lpk_file")" || {
        error "Could not read manifest from $lpk_file"
        return 1
    }

    local app_id
    app_id="$(jq -r '.id // .name' <<< "$manifest_raw")"

    if [[ "$action" == "reset" ]]; then
        manifest_reset_overrides "$app_id"
        return 0
    fi

    local consent_file
    consent_file="$(_ulpm_consent_file "$app_id")"
    if [[ "$action" == "revoke" ]]; then
        [[ ! -L "$consent_file" ]] || { error "Refusing symlinked consent record: $consent_file"; return 1; }
        if [[ -f "$consent_file" ]]; then
            rm -f -- "$consent_file" || return 1
            sync_dir "$(_ulpm_consents_dir)" 2>/dev/null || true
            info "Permission consent revoked for [$app_id]."
        else
            info "No permission consent recorded for [$app_id]."
        fi
        return 0
    fi

    local override_file="${ULPM_OVERRIDES_DIR:-${ULPM_CONFIG_HOME:-${XDG_CONFIG_HOME:-$HOME/.config}/ulpm}/overrides}/${app_id}.json"
    local eff_json="$manifest_raw"
    if [[ -f "$override_file" && ! -L "$override_file" ]]; then
        eff_json="$(jq -s '.[0] * .[1]' <(printf '%s' "$manifest_raw") "$override_file" 2>/dev/null || printf '%s' "$manifest_raw")"
    fi

    local requested_json profile_name=""
    requested_json="$(_ulpm_permissions_normalize "$eff_json")" || {
        error "Invalid permissions for [$app_id]."
        return 1
    }
    profile_name="$(jq -r '.compat_profile // empty' <<< "$eff_json" 2>/dev/null || true)"
    if [[ -n "$profile_name" ]]; then
        requested_json="$(_ulpm_permissions_with_profile "$requested_json" "$profile_name")" || return 1
    fi

    local publisher_fp
    publisher_fp="$(package_publisher_fingerprint "$lpk_file" 2>/dev/null || true)"
    publisher_fp="${publisher_fp:-unknown}"

    if [[ "$action" == "grant" ]]; then
        _ulpm_consent_write "$app_id" "$requested_json" "$publisher_fp" "$profile_name" || return 1
        info "Permission consent granted for [$app_id]."
        return 0
    fi

    printf '%s\n' '================================================================================'
    printf '\033[1mSandbox Permissions for [%s]\033[0m\n' "$app_id"
    if [[ -f "$consent_file" ]]; then
        printf '  \033[0;32m[+] Consent recorded:\033[0m %s\n' "$consent_file"
    else
        printf '  \033[1;33m[!] No consent recorded.\033[0m First launch prompts; non-interactive launches use least privilege.\n'
    fi
    if [[ -f "$override_file" ]]; then
        printf '  \033[1;33m[!] User Overrides Active (%s)\033[0m\n' "$override_file"
    else
        printf '  \033[0;90m[i] No local permission overrides\033[0m\n'
    fi
    printf '  publisher: %s\n' "$publisher_fp"
    [[ -n "$profile_name" ]] && printf '  compatibility profile: %s\n' "$profile_name"
    printf '%s\n' '--------------------------------------------------------------------------------'
    printf '\033[1mRequested by the package/overrides:\033[0m\n'
    _ulpm_permissions_describe "$requested_json"
    local granted_json=""
    granted_json="$(_ulpm_consent_load "$app_id" "$requested_json" "$publisher_fp" 2>/dev/null || true)"
    printf '\033[1mGranted:\033[0m\n'
    if [[ -n "$granted_json" ]]; then
        _ulpm_permissions_describe "$granted_json"
    else
        printf '  none (least-privilege defaults apply)\n'
        _ulpm_permissions_describe "$(_ulpm_permissions_minimal)"
    fi
    printf '%s\n' '--------------------------------------------------------------------------------'
    printf 'Grant:  ulpm permissions grant %s\n' "$app_id"
    printf 'Revoke: ulpm permissions revoke %s\n' "$app_id"
    printf '%s\n' '================================================================================'
}

cmd_override() {
    local target="${1:-}"
    shift || true

    [[ -n "$target" && $# -gt 0 ]] || {
        error "Usage: ulpm override <app_name|app_id> <options|key=val...>"
        printf '%s\n' "Examples:"
        printf '%s\n' "  ulpm override firefox --no-net"
        printf '%s\n' "  ulpm override blender --share-home"
        printf '%s\n' "  ulpm override retroarch --gaming"
        printf '%s\n' "  ulpm override myapp permissions.devices.kvm=true"
        return 1
    }

    local lpk_file
    lpk_file="$(_manage_resolve_installed_lpk "$target")" || {
        error "Application package not found: $target"
        return 1
    }

    local app_id
    app_id="$(_get_pkg_manifest "$lpk_file" | jq -r '.id // .name' 2>/dev/null || true)"
    [[ -n "$app_id" ]] || app_id="$target"

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --no-net|--offline)
                manifest_set_override "$app_id" '.permissions.network' "false"
                ;;
            --net)
                manifest_set_override "$app_id" '.permissions.network' "true"
                ;;
            --no-gpu)
                manifest_set_override "$app_id" '.permissions.gpu' "false"
                manifest_set_override "$app_id" '.permissions.devices.dri' "false"
                ;;
            --gpu)
                manifest_set_override "$app_id" '.permissions.gpu' "true"
                manifest_set_override "$app_id" '.permissions.devices.dri' "true"
                ;;
            --isolate-home)
                manifest_set_override "$app_id" '.permissions.filesystem.home' '"isolated"'
                ;;
            --share-home|--share-home-rw)
                manifest_set_override "$app_id" '.permissions.filesystem.home' '"read-write"'
                ;;
            --share-home-ro)
                manifest_set_override "$app_id" '.permissions.filesystem.home' '"read"'
                ;;
            --gaming)
                manifest_set_override "$app_id" '.permissions.gpu' "true"
                manifest_set_override "$app_id" '.permissions.audio' "true"
                manifest_set_override "$app_id" '.permissions.devices.dri' "true"
                manifest_set_override "$app_id" '.permissions.devices.input' "true"
                manifest_set_override "$app_id" '.permissions.devices.hidraw' "true"
                manifest_set_override "$app_id" '.permissions.devices.usb' "true"
                ;;
            --strict)
                manifest_set_override "$app_id" '.permissions.network' "false"
                manifest_set_override "$app_id" '.permissions.gpu' "false"
                manifest_set_override "$app_id" '.permissions.devices.dri' "false"
                manifest_set_override "$app_id" '.permissions.filesystem.home' '"isolated"'
                manifest_set_override "$app_id" '.permissions.filesystem.downloads' '"none"'
                ;;
            *=*)
                local k="${1%%=*}" v="${1#*=}"
                [[ "$k" =~ ^\. ]] || k=".$k"
                manifest_set_override "$app_id" "$k" "$v"
                ;;
            *)
                error "Unrecognized override instruction: $1"
                return 1
                ;;
        esac
        shift
    done
}

# ==============================================================================
# Shared Hybrid Runtimes Management
# ==============================================================================

_manage_runtime_cleanup() {
    local mount_dir="${1:-}" stage_dir="${2:-}"
    if [[ -n "$mount_dir" && -d "$mount_dir" ]]; then
        safe_unmount "$mount_dir" >/dev/null 2>&1 || true
        rm -rf -- "$mount_dir" 2>/dev/null || true
    fi
    [[ -n "$stage_dir" && -d "$stage_dir" ]] && rm -rf -- "$stage_dir"
    release_lock >/dev/null 2>&1 || true
}

cmd_runtime() {
    local subcmd="${1:-list}"
    local runtimes_dir="${ULPM_RUNTIMES_DIR:-$HOME/.local/share/ulpm/runtimes}"
    _safe_managed_dir "$runtimes_dir" || { error "Refusing unsafe runtime directory: $runtimes_dir"; return 1; }
    mkdir -p -- "$runtimes_dir" || return 1

    case "$subcmd" in
        list)
            info "Available Shared Runtimes:"
            printf '%s\n' '--------------------------------------------------------------------------------'
            printf '%-64s %-12s %-15s\n' "RUNTIME ID / VERSION / ARCH / ABI" "SIZE" "PATH"
            printf '%s\n' '--------------------------------------------------------------------------------'
            local -a runtime_manifests=() runtime_dirs=()
            local tmp_scan
            tmp_scan="$(mktemp "${ULPM_CACHE_HOME:-/tmp}/runtime_scan.XXXXXX")" || return 1
            find "$runtimes_dir" -mindepth 2 -maxdepth 7 -type f -path '*/meta/manifest.json' -print0 2>/dev/null > "$tmp_scan"
            while IFS= read -r -d '' rd; do runtime_manifests+=("$rd"); done < "$tmp_scan"
            find "$runtimes_dir" -mindepth 1 -maxdepth 1 -type d ! -name '.*' -print0 2>/dev/null > "$tmp_scan"
            while IFS= read -r -d '' rd; do runtime_dirs+=("$rd"); done < "$tmp_scan"
            rm -f -- "$tmp_scan"

            if (( ${#runtime_manifests[@]} == 0 && ${#runtime_dirs[@]} == 0 )); then
                printf '  No shared runtimes installed.\n'
            else
                local rd r_id sz r_version r_arch r_abi
                for rd in "${runtime_manifests[@]}"; do
                    r_id="$(jq -r '.id // "?"' "$rd" 2>/dev/null)"
                    r_version="$(jq -r '.version // "1.0.0"' "$rd" 2>/dev/null)"
                    r_arch="$(jq -r '.arch // "all"' "$rd" 2>/dev/null)"
                    r_abi="$(jq -r '.runtime_abi // .abi // "generic"' "$rd" 2>/dev/null)"
                    sz="$(du -sh -- "$(dirname "$(dirname "$rd")")" 2>/dev/null | cut -f1)"
                    printf '%-64.64s %-12s %-15s\n' "$r_id@$r_version/$r_arch/$r_abi" "${sz:--}" "$(dirname "$(dirname "$rd")")"
                done
                for rd in "${runtime_dirs[@]}"; do
                    [[ -f "$rd/meta/manifest.json" ]] || continue
                    r_id="$(basename -- "$rd")"
                    sz="$(du -sh -- "$rd" 2>/dev/null | cut -f1)"
                    printf '%-64.64s %-12s %-15s\n' "$r_id (legacy)" "${sz:--}" "$rd"
                done
            fi
            printf '%s\n' '--------------------------------------------------------------------------------'
            ;;
        install)
            local r_src="${2:-}"
            [[ -n "$r_src" && -f "$r_src" && -r "$r_src" ]] || { error "Usage: ulpm runtime install <shared-runtime.lpk>"; return 1; }
            check_dependencies unsquashfs jq || return 1
            acquire_lock 10 || return 1
            local stage="" runtime_old="" r_id manifest_raw runtime_dest rc=1

            stage="$(mktemp -d "$runtimes_dir/.runtime-stage.XXXXXX")" || { release_lock; return 1; }

            if ! check_package_signature "$r_src"; then
                _manage_runtime_cleanup "" "$stage"
                return 1
            fi

            manifest_raw="$(_get_pkg_manifest "$r_src")" || {
                error "Runtime package has no valid manifest."
                _manage_runtime_cleanup "" "$stage"
                return 1
            }

            r_id="$(jq -r '.id // empty' <<< "$manifest_raw")"
            local runtime_arch
            runtime_arch="$(jq -r '.arch // "all"' <<< "$manifest_raw")"
            if ! is_arch_compatible "$runtime_arch"; then
                error "Runtime architecture '$runtime_arch' is incompatible with host '$(detect_arch)'."
                _manage_runtime_cleanup "" "$stage"
                return 1
            fi
            if [[ "$(jq -r '.shared // false' <<< "$manifest_raw")" != true ]]; then
                error "Package is not marked as a shared runtime (manifest field shared=true required)."
                _manage_runtime_cleanup "" "$stage"
                return 1
            fi
            _valid_app_id "$r_id" || {
                error "Invalid runtime ID in manifest: $r_id"
                _manage_runtime_cleanup "" "$stage"
                return 1
            }

            log "Extracting runtime payload..."
            if ! unsquashfs -f -d "$stage" "$r_src" >/dev/null 2>&1; then
                error "Failed to extract runtime payload."
                _manage_runtime_cleanup "" "$stage"
                return 1
            fi

            local runtime_version runtime_abi
            runtime_version="$(jq -r '.version // "1.0.0"' <<< "$manifest_raw")"
            runtime_abi="$(jq -r '.runtime_abi // .abi // "generic"' <<< "$manifest_raw")"
            runtime_version="$(printf '%s' "$runtime_version" | tr -cd 'A-Za-z0-9.+_-')"
            runtime_abi="$(printf '%s' "$runtime_abi" | tr -cd 'A-Za-z0-9.+_-')"
            [[ -n "$runtime_version" ]] || runtime_version='1.0.0'
            [[ -n "$runtime_abi" ]] || runtime_abi='generic'

            runtime_dest="$runtimes_dir/$r_id/$runtime_version/$runtime_arch/$runtime_abi"
            mkdir -p -- "$(dirname -- "$runtime_dest")" || { _manage_runtime_cleanup "" "$stage"; return 1; }
            [[ ! -L "$runtime_dest" ]] || {
                error "Refusing symlinked runtime destination: $runtime_dest"
                _manage_runtime_cleanup "" "$stage"
                return 1
            }

            if [[ -e "$runtime_dest" ]]; then
                runtime_old="$(mktemp -d "$runtimes_dir/.runtime-old.XXXXXX")" || { _manage_runtime_cleanup "" "$stage"; return 1; }
                rmdir -- "$runtime_old" || { _manage_runtime_cleanup "" "$stage"; return 1; }
                mv -- "$runtime_dest" "$runtime_old" || { _manage_runtime_cleanup "" "$stage"; return 1; }
            fi
            if mv -- "$stage" "$runtime_dest"; then
                [[ -n "$runtime_old" ]] && rm -rf -- "$runtime_old"
                sync_dir "$(dirname -- "$runtime_dest")" 2>/dev/null || true
                info "Runtime '$r_id' installed successfully."
                rc=0
            else
                [[ -n "$runtime_old" && -d "$runtime_old" ]] && mv -- "$runtime_old" "$runtime_dest" 2>/dev/null || true
                error "Could not commit runtime installation."
            fi
            release_lock
            return "$rc"
            ;;
        *)
            error "Unknown runtime sub-command: $subcmd (supported: list, install)"
            return 1
            ;;
    esac
}

# ==============================================================================
# Unified Application Installer (Local LPK, URL, or Repository Package)
# ==============================================================================

cmd_install() {
    local repo_filter="" reinstall=0 dry=0 accept_permissions=0 allow_downgrade=0
    local -a passthrough_args=()

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --repo|-r)
                repo_filter="${2:-}"
                shift 2
                ;;
            --reinstall)
                reinstall=1
                shift
                ;;
            --dry-run)
                dry=1
                shift
                ;;
            --accept-permissions)
                accept_permissions=1
                shift
                ;;
            --allow-downgrade)
                allow_downgrade=1
                shift
                ;;
            *)
                passthrough_args+=("$1")
                shift
                ;;
        esac
    done

    local source="${passthrough_args[0]:-}"
    [[ -n "$source" ]] || {
        error "Usage: ulpm install [--repo <name>] [--reinstall] [--dry-run] [--accept-permissions] [--allow-downgrade] <package.lpk|app_id|url>"
        return 1
    }
    if [[ "${ULPM_TRANSACTION_ACTIVE:-0}" != 1 ]] && \
       declare -F _txn_pending_recovery >/dev/null 2>&1 && _txn_pending_recovery; then
        error "A transaction recovery is pending. Run 'ulpm transaction recover' or 'ulpm transaction abandon <journal>' before installing."
        return 1
    fi

    # 1. Signed repository resolution if not a URL and not a local file
    if [[ ! -f "$source" && ! "$source" =~ ^https?:// && "$source" != file://* ]]; then
        if declare -F repo_iter_packages >/dev/null 2>&1; then
            local best="" best_ver=""
            local r_repo r_id r_name r_ver r_arch r_file r_sha r_base r_desc
            while IFS=$'\t' read -r r_repo r_id r_name r_ver r_arch r_file r_sha r_base r_desc; do
                [[ -n "$repo_filter" && "$r_repo" != "$repo_filter" ]] && continue
                if [[ "$r_id" == "$source" || "$r_name" == "$source" ]]; then
                    if [[ -z "$best_ver" ]] || repo_version_gt "$r_ver" "$best_ver"; then
                        best_ver="$r_ver"
                        best="${r_repo}"$'\t'"${r_id}"$'\t'"${r_name}"$'\t'"${r_ver}"$'\t'"${r_arch}"$'\t'"${r_file}"$'\t'"${r_sha}"$'\t'"${r_base}"
                    fi
                fi
            done < <(repo_iter_packages)

            if [[ -n "$best" ]]; then
                IFS=$'\t' read -r r_repo r_id r_name r_ver r_arch r_file r_sha r_base <<< "$best"
                info "Resolved package '$source' -> $r_id $r_ver from repository '$r_repo'"

                if (( dry )); then
                    info "[dry-run] Would download and install $r_id ($r_ver) from $r_repo"
                    return 0
                fi

                local db_file="${ULPM_DB:-${ULPM_DATA_HOME:-$HOME/.local/share/ulpm}/installed.db}"
                if [[ -s "$db_file" ]] && (( reinstall == 0 )); then
                    local cur_ver
                    cur_ver="$(awk -F'|' -v id="$r_id" -v n="$r_name" '$1==id || $2==n {print $3; exit}' "$db_file" 2>/dev/null || true)"
                    if [[ "$cur_ver" == "$r_ver" ]]; then
                        info "Already installed: $r_id $r_ver (use --reinstall to force)"
                        return 0
                    fi
                fi

                local cache_home="${ULPM_CACHE_HOME:-${XDG_CACHE_HOME:-$HOME/.cache}/ulpm}"
                mkdir -p "$cache_home/tmp" || return 1
                local tmp_dl
                tmp_dl="$(mktemp "$cache_home/tmp/repo_${r_id}_XXXXXX.lpk")" || return 1

                info "Fetching payload from $r_repo..."
                local dl_status=0
                repo_download_payload "$r_base" "$r_file" "$tmp_dl" "$r_sha" || dl_status=$?

                if (( dl_status == 1 )); then
                    rm -f -- "$tmp_dl"
                    error "Download failed: ${r_base%/}/$r_file"
                    return 1
                elif (( dl_status == 2 )); then
                    rm -f -- "$tmp_dl"
                    error "SHA-256 checksum mismatch for $r_file (expected: $r_sha)"
                    return 1
                fi

                local ret=0
                local -a install_args=()
                (( accept_permissions )) && install_args+=(--accept-permissions)
                (( allow_downgrade )) && install_args+=(--allow-downgrade)
                INSTALL_ORIGIN="repo:${r_repo}:${r_id}" cmd_install "${install_args[@]}" "$tmp_dl" || ret=$?
                rm -f -- "$tmp_dl"
                return "$ret"
            fi
        fi
    fi

    if (( dry )); then
        info "[dry-run] Would install package: $source"
        return 0
    fi

    if [[ "${ULPM_TRANSACTION_ACTIVE:-0}" != 1 ]]; then acquire_lock 10 || return 1; fi

    local cache_home="${ULPM_CACHE_HOME:-${XDG_CACHE_HOME:-$HOME/.cache}/ulpm}"
    mkdir -p "$cache_home/tmp" "$cache_home" || { _manage_cleanup_install "" ""; return 1; }
    local tmp_lpk
    tmp_lpk="$(mktemp "$cache_home/tmp/install_XXXXXX.lpk")" || { _manage_cleanup_install "" ""; return 1; }

    local raw_target="$source"
    source="$(normalize_target "$source")" || {
        _manage_cleanup_install "$tmp_lpk" ""
        error "Could not resolve package target."
        return 1
    }
    if [[ -f "$source" ]]; then
        cp -- "$source" "$tmp_lpk" || {
            _manage_cleanup_install "$tmp_lpk" ""
            error "Could not copy package file."
            return 1
        }
    elif [[ "$source" =~ ^https?:// ]]; then
        check_dependencies curl || { _manage_cleanup_install "$tmp_lpk" ""; return 1; }
        log "Downloading $source..."
        local curl_opts=(-fL --retry 2 --connect-timeout 15)
        if [[ -t 2 ]]; then curl_opts+=(--progress-bar); else curl_opts+=(-sS); fi
        curl "${curl_opts[@]}" "$source" -o "$tmp_lpk" || {
            _manage_cleanup_install "$tmp_lpk" ""
            error "Download failed: $source"
            return 1
        }
    else
        _manage_cleanup_install "$tmp_lpk" ""
        error "Source package not found: $source"
        return 1
    fi
    [[ -s "$tmp_lpk" ]] || {
        _manage_cleanup_install "$tmp_lpk" ""
        error "Downloaded package is empty."
        return 1
    }

    if ! check_package_signature "$tmp_lpk"; then
        _manage_cleanup_install "$tmp_lpk" ""
        return 1
    fi
    check_dependencies unsquashfs jq || { _manage_cleanup_install "$tmp_lpk" ""; return 1; }

    local manifest_raw
    manifest_raw="$(_get_pkg_manifest "$tmp_lpk")" || {
        _manage_cleanup_install "$tmp_lpk" ""
        error "Package manifest not found in $tmp_lpk."
        return 1
    }
    jq -e 'type == "object"' <<< "$manifest_raw" >/dev/null 2>&1 || {
        _manage_cleanup_install "$tmp_lpk" ""
        error "Invalid package manifest JSON."
        return 1
    }

    if declare -F _deps_check_manifest >/dev/null 2>&1 && [[ "$(jq '(.dependencies // []) | length' <<< "$manifest_raw")" -gt 0 ]]; then
        local tmp_m_json
        tmp_m_json="$(mktemp "$cache_home/tmp/m_check_XXXXXX.json")" || { _manage_cleanup_install "$tmp_lpk" ""; return 1; }
        printf '%s' "$manifest_raw" > "$tmp_m_json"
        if ! _deps_check_manifest "$tmp_m_json"; then
            rm -f -- "$tmp_m_json"
            _manage_cleanup_install "$tmp_lpk" ""
            error "Resolve declared dependencies before installing this package (see 'ulpm deps resolve <app-id>')."
            return 1
        fi
        rm -f -- "$tmp_m_json"
    fi

    local app_id app_name app_version
    app_id="$(jq -r '.id // empty' <<< "$manifest_raw")"
    app_name="$(jq -r '.name // empty' <<< "$manifest_raw")"
    app_version="$(jq -r '.version // "1.0.0"' <<< "$manifest_raw")"
    app_name="${app_name:-$(basename -- "$source" .lpk)}"
    app_name="$(printf '%s' "$app_name" | tr -cd 'a-zA-Z0-9._-')"
    if ! is_safe_app_name "$app_name" || [[ ${#app_name} -gt 128 ]]; then
        _manage_cleanup_install "$tmp_lpk" ""
        error "Unsafe or empty application name in package manifest."
        return 1
    fi

    if [[ -z "$app_id" ]]; then
        local id_slug
        id_slug="${app_name,,}"
        id_slug="${id_slug// /-}"
        id_slug="$(printf '%s' "$id_slug" | sed -E 's/[^a-z0-9._-]+/-/g; s/^[.-]+//; s/[.-]+$//')"
        [[ -n "$id_slug" ]] || id_slug="app"
        app_id="io.lpk.$id_slug"
    fi
    _valid_app_id "$app_id" || {
        _manage_cleanup_install "$tmp_lpk" ""
        error "Invalid application ID in package manifest: $app_id"
        return 1
    }
    app_version="$(printf '%s' "$app_version" | tr -cd 'A-Za-z0-9.+_:~-')"
    [[ -n "$app_version" && ${#app_version} -le 64 ]] || app_version="1.0.0"

    local apps_dir="${ULPM_APPS_DIR:-$HOME/.local/share/ulpm/apps}"
    local db_file="${ULPM_DB:-${ULPM_DATA_HOME:-$HOME/.local/share/ulpm}/installed.db}"
    local old_publisher_fp="" new_publisher_fp=""
    new_publisher_fp="$(package_publisher_fingerprint "$tmp_lpk" 2>/dev/null || true)"
    local app_arch
    app_arch="$(jq -r '.arch // "all"' <<< "$manifest_raw" 2>/dev/null || printf 'all')"
    if _ulpm_key_is_revoked "$new_publisher_fp"; then
        _manage_cleanup_install "$tmp_lpk" ""
        error "Refusing to install '$app_id': its publisher key is revoked (${new_publisher_fp:-unsigned})."
        return 1
    fi
    if _ulpm_package_is_revoked "$app_id" "$app_version" "$app_arch" "$new_publisher_fp"; then
        _manage_cleanup_install "$tmp_lpk" ""
        error "Refusing to install '$app_id' $app_version ($app_arch): this version is revoked."
        return 1
    fi
    if _db_app_id_exists "$db_file" "$app_id"; then
        old_publisher_fp="$(_db_get_publisher_by_id "$db_file" "$app_id" 2>/dev/null || true)"
        if [[ -z "$old_publisher_fp" ]]; then
            _manage_cleanup_install "$tmp_lpk" ""
            error "Application ID '$app_id' is already installed without a pinned publisher; reinstall it before accepting another package."
            return 1
        fi
    fi
    if ! _manage_check_publisher_pin "$old_publisher_fp" "$new_publisher_fp" "$app_name"; then
        _manage_cleanup_install "$tmp_lpk" ""
        return 1
    fi
    if ! _manage_assert_name_owner "$db_file" "$app_name" "$app_id" "$new_publisher_fp"; then
        _manage_cleanup_install "$tmp_lpk" ""
        return 1
    fi

    # Check if application is already installed (unless --reinstall)
    if [[ -s "$db_file" ]] && (( reinstall == 0 )); then
        local cur_ver
        cur_ver="$(awk -F'|' -v id="$app_id" -v n="$app_name" '$1==id || $2==n {print $3; exit}' "$db_file" 2>/dev/null || true)"
        if [[ "$cur_ver" == "$app_version" ]]; then
            info "Application '$app_name' ($app_version) is already installed. Use --reinstall to force."
            _manage_cleanup_install "$tmp_lpk" ""
            return 0
        fi
    fi

    # Permission consent: interactive installs ask now; non-interactive
    # installs defer to the first run (or --accept-permissions).
    local eff_json="$manifest_raw" requested_json="" profile_name="" consent_ready=0
    local override_file="${ULPM_OVERRIDES_DIR:-${ULPM_CONFIG_HOME:-${XDG_CONFIG_HOME:-$HOME/.config}/ulpm}/overrides}/${app_id}.json"
    if [[ -f "$override_file" && ! -L "$override_file" ]]; then
        eff_json="$(jq -s '.[0] * .[1]' <(printf '%s' "$manifest_raw") "$override_file" 2>/dev/null || printf '%s' "$manifest_raw")"
    fi
    requested_json="$(_ulpm_permissions_normalize "$eff_json")" || {
        _manage_cleanup_install "$tmp_lpk" ""
        error "Invalid permissions in package '$app_id'."
        return 1
    }
    profile_name="$(jq -r '.compat_profile // empty' <<< "$eff_json" 2>/dev/null || true)"
    if [[ -n "$profile_name" ]]; then
        requested_json="$(_ulpm_permissions_with_profile "$requested_json" "$profile_name")" || {
            _manage_cleanup_install "$tmp_lpk" ""
            return 1
        }
    fi
    local provenance_note=""
    if jq -e 'has("provenance")' <<< "$manifest_raw" >/dev/null 2>&1; then
        provenance_note="$(jq -r '"\(.converter) from \(.source) (upstream sha256 \(.upstream_sha256))"' <<< "$manifest_raw")"
    fi
    if (( accept_permissions )); then
        consent_ready=1
    elif [[ "${ULPM_TRANSACTION_ACTIVE:-0}" != 1 ]] && \
         _ulpm_consent_ask "$app_id" "$requested_json" "$profile_name" "${new_publisher_fp:-unknown}" "app" "$provenance_note"; then
        consent_ready=1
    fi

    # Extract icons
    local data_home="${XDG_DATA_HOME:-$HOME/.local/share}"
    local icon_dir="$data_home/icons/hicolor/256x256/apps"
    local icon_dir_512="$data_home/icons/hicolor/512x512/apps"
    mkdir -p "$icon_dir" "$icon_dir_512" || { _manage_cleanup_install "$tmp_lpk" ""; return 1; }

    local tmp_icon="$icon_dir/$app_id.png"
    local tmp_icon_512="$icon_dir_512/$app_id.png"
    local icon_cap
    icon_cap="$(_ulpm_icon_cap)"
    if ulpm_read_member_capped "$tmp_lpk" meta/icon.png "$icon_cap" "$tmp_icon"; then
        :
    elif ulpm_read_member_capped "$tmp_lpk" icon.png "$icon_cap" "$tmp_icon"; then
        :
    else
        rm -f -- "$tmp_icon" "$tmp_icon_512"
    fi
    if [[ -f "$tmp_icon" ]]; then
        if [[ -s "$tmp_icon" ]] && [[ "$(head -c 8 -- "$tmp_icon" 2>/dev/null)" == $'\x89PNG\r\n\x1a\n' ]]; then
            chmod 644 "$tmp_icon" 2>/dev/null || true
            cp -f -- "$tmp_icon" "$tmp_icon_512" 2>/dev/null || true
        else
            rm -f -- "$tmp_icon" "$tmp_icon_512"
        fi
    fi

    _safe_managed_dir "$apps_dir" || {
        _manage_cleanup_install "$tmp_lpk" ""
        error "Refusing unsafe application directory: $apps_dir"
        return 1
    }
    mkdir -p "$apps_dir" "$(dirname -- "$db_file")" || { _manage_cleanup_install "$tmp_lpk" ""; return 1; }
    local dest_dir="$apps_dir/$app_name"
    [[ ! -L "$dest_dir" ]] || {
        _manage_cleanup_install "$tmp_lpk" ""
        error "Refusing to install through a symlinked application directory: $dest_dir"
        return 1
    }
    if [[ -e "$dest_dir" ]] && ! _db_get_entry_by_name "$db_file" "$app_name" >/dev/null 2>&1; then
        _manage_cleanup_install "$tmp_lpk" ""
        error "Refusing to replace '$dest_dir': the directory exists but has no ownership record."
        return 1
    fi
    mkdir -p -- "$dest_dir" || { _manage_cleanup_install "$tmp_lpk" ""; return 1; }

    local source_origin="${INSTALL_ORIGIN:-$raw_target}"
    if [[ "$source_origin" == *$'\n'* || "$source_origin" == *$'\r'* || \
          "$source_origin" == *$'\t'* || "$source_origin" == *'|'* || "$source_origin" == *[[:cntrl:]]* ]]; then
        source_origin="local"
    fi

    local final_pkg="$dest_dir/$app_name.lpk" staged_pkg="" pkg_backup="" old_version="" old_origin=""
    local history_dir="${ULPM_DATA_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/ulpm}/history" history_file=""

    if [[ -f "$db_file" ]]; then
        old_version="$(awk -F'|' -v id="$app_id" '$1 == id { print $3; exit }' "$db_file")"
        old_origin="$(awk -F'|' -v id="$app_id" '$1 == id { print $5; exit }' "$db_file")"
    fi
    old_version="$(printf '%s' "$old_version" | tr -cd 'A-Za-z0-9.+_:~-')"
    if [[ -n "$old_version" && "$old_version" != "$app_version" ]]; then
        local cmp_down=0
        semver_compare "$old_version" "$app_version" || cmp_down=$?
        if (( cmp_down == 1 )) && (( allow_downgrade == 0 )); then
            _manage_cleanup_install "$tmp_lpk" ""
            error "Refusing to downgrade '$app_name' from $old_version to $app_version without --allow-downgrade."
            return 1
        fi
    fi
    [[ ! -L "$final_pkg" ]] || {
        _manage_cleanup_install "$tmp_lpk" ""
        error "Refusing symlinked installed package: $final_pkg"
        return 1
    }
    [[ ! -e "$final_pkg" || -f "$final_pkg" ]] || {
        _manage_cleanup_install "$tmp_lpk" ""
        error "Installed package path is not a regular file: $final_pkg"
        return 1
    }
    staged_pkg="$(mktemp "$dest_dir/.${app_name}.lpk.new.XXXXXX")" || { _manage_cleanup_install "$tmp_lpk" ""; return 1; }
    cp -- "$tmp_lpk" "$staged_pkg" || { rm -f -- "$staged_pkg"; _manage_cleanup_install "$tmp_lpk" ""; return 1; }
    chmod 644 -- "$staged_pkg" || { rm -f -- "$staged_pkg"; _manage_cleanup_install "$tmp_lpk" ""; return 1; }

    if [[ -e "$final_pkg" ]]; then
        pkg_backup="$(mktemp "$dest_dir/.${app_name}.lpk.old.XXXXXX")" || {
            rm -f -- "$staged_pkg"
            _manage_cleanup_install "$tmp_lpk" ""
            return 1
        }
        rm -f -- "$pkg_backup" || {
            rm -f -- "$staged_pkg"
            _manage_cleanup_install "$tmp_lpk" ""
            return 1
        }
        mv -- "$final_pkg" "$pkg_backup" || {
            rm -f -- "$staged_pkg"
            _manage_cleanup_install "$tmp_lpk" ""
            return 1
        }
    fi

    sync_file "$staged_pkg" 2>/dev/null || true
    if ! mv -- "$staged_pkg" "$final_pkg"; then
        [[ -n "$pkg_backup" && -e "$pkg_backup" ]] && mv -- "$pkg_backup" "$final_pkg" 2>/dev/null || true
        rm -f -- "$staged_pkg"
        _manage_cleanup_install "$tmp_lpk" ""
        error "Could not commit new application package."
        return 1
    fi

    if ! _db_upsert_entry "$db_file" "$app_id" "$app_name" "$app_version" "$source_origin" "$new_publisher_fp"; then
        rm -f -- "$final_pkg"
        [[ -n "$pkg_backup" && -e "$pkg_backup" ]] && mv -- "$pkg_backup" "$final_pkg" 2>/dev/null || true
        _manage_cleanup_install "$tmp_lpk" ""
        error "Could not commit package database update; previous package was restored."
        return 1
    fi
    sync_dir "$dest_dir" 2>/dev/null || true

    if [[ -n "$pkg_backup" && -f "$pkg_backup" ]]; then
        if mkdir -p -- "$history_dir"; then
            local ts_token
            ts_token="$(date +%s%N 2>/dev/null || true)"
            [[ "$ts_token" =~ ^[0-9]+$ ]] || ts_token="$(date +%s)_$RANDOM"
            history_file="$history_dir/${app_id}__${ts_token}__${old_version:-previous}__$$.lpk"
            if ! mv -- "$pkg_backup" "$history_file"; then
                warn "Previous package is still available at $pkg_backup; could not move it to history."
            else
                chmod 600 -- "$history_file" 2>/dev/null || true
                local history_meta="${history_file%.lpk}.json"
                local meta_content
                meta_content="$(jq -n --arg id "$app_id" --arg name "$app_name" --arg version "$old_version" --arg origin "$old_origin" --arg package "${history_file##*/}" \
                    '{id: $id, name: $name, version: $version, origin: $origin, package: $package}')"
                durable_write "$history_meta" "$meta_content" 600 || {
                    warn "Retained previous package without rollback metadata: $history_file"
                }
            fi
        else
            warn "Could not create package history; previous version retained at $pkg_backup."
        fi
    fi

    if ! write_desktop_launcher "$app_id" "$app_name"; then
        warn "Package installed, but desktop launcher creation failed."
    fi

    if (( consent_ready )); then
        _ulpm_consent_write "$app_id" "$requested_json" "${new_publisher_fp:-unknown}" "$profile_name" || \
            warn "Could not store permission consent; '$app_id' will run with least privilege."
    fi

    refresh_desktop_environment
    info "Successfully installed '$app_name' ($app_id v$app_version)."
    _manage_cleanup_install "$tmp_lpk" ""
    return 0
}

# ==============================================================================
# Rollback & History Engines (Bidirectional Rotation)
# ==============================================================================

cmd_history() {
    local target="${1:-}"
    local history_dir="${ULPM_DATA_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/ulpm}/history"

    [[ -d "$history_dir" ]] || { info "No history snapshots available."; return 0; }

    info "Locally Retained Application Snapshots:"
    printf '%s\n' '--------------------------------------------------------------------------------'
    printf '%-30s %-15s %-20s %s\n' "APP ID" "VERSION" "SNAPSHOT DATE" "PACKAGE ARTIFACT"
    printf '%s\n' '--------------------------------------------------------------------------------'

    shopt -s nullglob
    local meta_files=("$history_dir"/*.json)
    shopt -u nullglob

    if (( ${#meta_files[@]} == 0 )); then
        printf '  No snapshots recorded.\n'
    else
        local m id ver pkg ts
        for m in "${meta_files[@]}"; do
            id="$(jq -r '.id // empty' "$m" 2>/dev/null)"
            [[ -n "$target" && "$target" != "$id" ]] && continue
            ver="$(jq -r '.version // "unknown"' "$m" 2>/dev/null)"
            pkg="$(jq -r '.package // empty' "$m" 2>/dev/null)"
            ts="$(basename -- "$m" | cut -d'_' -f3 2>/dev/null || stat -c '%y' "$m" 2>/dev/null || echo '-')"
            printf '%-30.30s %-15.15s %-20.20s %s\n' "$id" "$ver" "$ts" "$pkg"
        done
    fi
    printf '%s\n' '--------------------------------------------------------------------------------'
}

cmd_rollback() {
    local target="${1:-}"
    [[ -n "$target" ]] || { error "Usage: ulpm rollback <app_name|app_id>"; return 1; }
    acquire_lock 10 || return 1

    local history_dir="${ULPM_DATA_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/ulpm}/history"
    local db_file="${ULPM_DB:-${ULPM_DATA_HOME:-$HOME/.local/share/ulpm}/installed.db}"
    local apps_dir="${ULPM_APPS_DIR:-$HOME/.local/share/ulpm/apps}"

    [[ -d "$history_dir" ]] || { release_lock; error "No rollback history available."; return 1; }

    local app_id="$target" app_name="$target" cur_version="" cur_origin="local"
    if [[ -f "$db_file" ]]; then
        local id name ver origin
        while IFS='|' read -r id name ver _ origin _fingerprint; do
            if [[ "$name" == "$target" || "$id" == "$target" || "${name,,}" == "${target,,}" || "${id,,}" == "${target,,}" ]]; then
                app_id="$id"
                app_name="$name"
                cur_version="$ver"
                cur_origin="$origin"
                break
            fi
        done < "$db_file"
    fi

    local latest_meta=""
    latest_meta="$(find "$history_dir" -maxdepth 1 -type f -name "${app_id}__*.json" 2>/dev/null | sort -t'_' -k3,3nr | head -n 1)"
    [[ -n "$latest_meta" && -f "$latest_meta" ]] || {
        release_lock
        error "No historical snapshots found for '$target' ($app_id)."
        return 1
    }

    local roll_pkg roll_ver roll_name roll_origin
    roll_pkg="$history_dir/$(jq -r '.package // empty' "$latest_meta")"
    roll_ver="$(jq -r '.version // "1.0.0"' "$latest_meta")"
    roll_name="$(jq -r '.name // empty' "$latest_meta")"
    roll_origin="$(jq -r '.origin // "local"' "$latest_meta")"
    [[ -n "$roll_name" ]] || roll_name="$app_name"

    [[ -f "$roll_pkg" ]] || {
        release_lock
        error "Historical archive file is missing: $roll_pkg"
        return 1
    }

    if ! check_package_signature "$roll_pkg"; then
        release_lock
        error "Refusing rollback: historical package no longer passes signature verification."
        return 1
    fi

    local roll_publisher_fp="" current_publisher_fp=""
    roll_publisher_fp="$(package_publisher_fingerprint "$roll_pkg" 2>/dev/null || true)"
    current_publisher_fp="$(_db_get_publisher_by_id "$db_file" "$app_id" 2>/dev/null || true)"
    if ! _manage_check_publisher_pin "$current_publisher_fp" "$roll_publisher_fp" "$roll_name"; then
        release_lock
        return 1
    fi
    local roll_arch
    roll_arch="$(jq -r '.arch // "all"' <<< "$(_get_pkg_manifest "$roll_pkg" 2>/dev/null || printf '{}')" 2>/dev/null || printf 'all')"
    if _ulpm_key_is_revoked "$roll_publisher_fp" || \
       _ulpm_package_is_revoked "$app_id" "$roll_ver" "$roll_arch" "$roll_publisher_fp"; then
        release_lock
        error "Refusing rollback: the historical package signer or version is revoked."
        return 1
    fi

    log "Rolling back '$roll_name' ($app_id) to version $roll_ver..."

    local dest_dir="$apps_dir/$roll_name"
    local final_pkg="$dest_dir/$roll_name.lpk"
    mkdir -p -- "$dest_dir" || { release_lock; return 1; }

    if [[ -f "$final_pkg" ]]; then
        local ts_token
        ts_token="$(date +%s%N 2>/dev/null || true)"
        [[ "$ts_token" =~ ^[0-9]+$ ]] || ts_token="$(date +%s)_$RANDOM"
        local swap_history_file="$history_dir/${app_id}__${ts_token}__${cur_version:-previous}__$$.lpk"
        local swap_meta_file="${swap_history_file%.lpk}.json"
        cp -- "$final_pkg" "$swap_history_file" 2>/dev/null || true
        if [[ -f "$swap_history_file" ]]; then
            local swap_meta
            swap_meta="$(jq -n --arg id "$app_id" --arg name "$roll_name" --arg version "$cur_version" --arg origin "$cur_origin" --arg package "$(basename -- "$swap_history_file")" \
                '{id: $id, name: $name, version: $version, origin: $origin, package: $package}')"
            durable_write "$swap_meta_file" "$swap_meta" 600 || true
        fi
    fi

    local tmp_target
    tmp_target="$(mktemp "$dest_dir/.rollback.XXXXXX.lpk")" || { release_lock; return 1; }
    cp -- "$roll_pkg" "$tmp_target" || { rm -f -- "$tmp_target"; release_lock; return 1; }
    chmod 644 -- "$tmp_target"
    sync_file "$tmp_target" 2>/dev/null || true
    mv -f -- "$tmp_target" "$final_pkg" || { release_lock; return 1; }
    sync_dir "$dest_dir" 2>/dev/null || true

    if ! _db_upsert_entry "$db_file" "$app_id" "$roll_name" "$roll_ver" "$roll_origin" "$roll_publisher_fp"; then
        release_lock
        return 1
    fi

    rm -f -- "$roll_pkg" "$latest_meta"

    write_desktop_launcher "$app_id" "$roll_name"
    refresh_desktop_environment
    release_lock
    info "Rollback completed successfully: '$roll_name' is now at v$roll_ver."
}

cmd_integrate() {
    local data_home="${XDG_DATA_HOME:-$HOME/.local/share}"
    local mime_dir="$data_home/mime" desk_dir="$data_home/applications"
    mkdir -p "$mime_dir/packages" "$desk_dir" || return 1

    cat > "$mime_dir/packages/ulpm-lpk.xml" <<'EOF_MIME'
<?xml version="1.0" encoding="UTF-8"?>
<mime-info xmlns="http://www.freedesktop.org/standards/shared-mime-info">
    <mime-type type="application/x-lpk">
        <comment>ULPM Package Bundle</comment>
        <comment xml:lang="fr">Paquet d'application ULPM</comment>
        <icon name="package-x-generic"/>
        <glob pattern="*.lpk"/>
        <glob pattern="*.LPK"/>
    </mime-type>
</mime-info>
EOF_MIME

    local handler_bin="${ULPM_BIN:-ulpm}"
    handler_bin="${handler_bin//\\/\\\\}"
    handler_bin="${handler_bin//\"/\\\"}"

    cat > "$desk_dir/ulpm-handler.desktop" <<EOF_HANDLER
[Desktop Entry]
Type=Application
Name=ULPM Package Runner
Name[fr]=Exécuteur de paquets ULPM
GenericName=Package Runner
Comment=Run sandboxed .lpk applications directly
Comment[fr]=Exécuter des paquets autonomes LPK
Exec="$handler_bin" run %f
Icon=package-x-generic
Terminal=false
NoDisplay=false
MimeType=application/x-lpk;
Categories=System;Utility;
StartupNotify=true
EOF_HANDLER

    chmod 644 "$mime_dir/packages/ulpm-lpk.xml" "$desk_dir/ulpm-handler.desktop"
    command -v update-mime-database >/dev/null 2>&1 && update-mime-database "$mime_dir" >/dev/null 2>&1 || true
    command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database "$desk_dir" >/dev/null 2>&1 || true
    refresh_desktop_environment
    info "MIME association and desktop integration registered."
}

# ==============================================================================
# Removal / Uninstallation
# ==============================================================================

cmd_remove() {
    local purge=false target=''
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --purge|--remove-all) purge=true; shift ;;
            --) shift; break ;;
            -*) error "Unknown remove option: $1"; return 1 ;;
            *)
                if [[ -z "$target" ]]; then
                    target="$1"
                else
                    error "Only one application may be removed at a time."
                    return 1
                fi
                shift
                ;;
        esac
    done

    [[ -n "$target" ]] || { error "Usage: ulpm remove [--purge] <app_name|app_id>"; return 1; }
    if declare -F _txn_pending_recovery >/dev/null 2>&1 && _txn_pending_recovery; then
        error "A transaction recovery is pending. Run 'ulpm transaction recover' or 'ulpm transaction abandon <journal>' before removing."
        return 1
    fi
    acquire_lock 10 || return 1
    trap 'release_lock >/dev/null 2>&1 || true' EXIT

    local db_file="${ULPM_DB:-${ULPM_DATA_HOME:-$HOME/.local/share/ulpm}/installed.db}"
    local apps_dir="${ULPM_APPS_DIR:-$HOME/.local/share/ulpm/apps}"
    local override_dir="${ULPM_OVERRIDES_DIR:-$HOME/.config/ulpm/overrides}"
    local data_home="${XDG_DATA_HOME:-$HOME/.local/share}"
    local desktop_dir="$data_home/applications"
    local icon_base="$data_home/icons/hicolor"

    _safe_managed_dir "$apps_dir" || { error "Refusing unsafe application directory: $apps_dir"; return 1; }
    local resolved_id='' resolved_name='' id name _rest
    if [[ -s "$db_file" ]]; then
        while IFS='|' read -r id name _rest; do
            if [[ "$id" == "$target" || "$name" == "$target" || "${id,,}" == "${target,,}" || "${name,,}" == "${target,,}" ]]; then
                resolved_id="$id"
                resolved_name="$name"
                break
            fi
        done < "$db_file"
    fi
    local app_name="${resolved_name:-$target}" app_id="${resolved_id:-io.lpk.${target,,}}"
    [[ "$app_name" != */* && "$app_name" != . && "$app_name" != .. ]] || { error "Unsafe application name."; return 1; }
    _valid_app_id "$app_id" || { error "Unsafe application ID."; return 1; }

    rm -rf -- "${apps_dir:?}/${app_name:?}"
    rm -f -- "$apps_dir/$app_name.lpk"
    rm -f -- "$desktop_dir/$app_id.desktop"
    rm -f -- "$icon_base/256x256/apps/$app_id.png"
    rm -f -- "$icon_base/512x512/apps/$app_id.png"

    _db_delete_entry "$db_file" "$app_id" "$app_name"

    if [[ "$purge" == true ]]; then
        log "Purging persistent user sandbox state & overrides..."
        rm -rf -- "$HOME/.var/app/$app_name"
        [[ "$app_id" != "$app_name" ]] && rm -rf -- "$HOME/.var/app/$app_id"
        rm -f -- "$override_dir/$app_id.json"
    fi

    refresh_desktop_environment
    info "Application '$app_name' removed successfully."
}

cmd_uninstall() {
    cmd_remove "$@"
}

cmd_clean() {
    local cache_home="${ULPM_CACHE_HOME:-${XDG_CACHE_HOME:-$HOME/.cache}/ulpm}"
    _safe_managed_dir "$cache_home" || { error "Refusing unsafe cache path: $cache_home"; return 1; }
    command -v mountpoint >/dev/null 2>&1 || { error "The mountpoint command is required for safe cleanup."; return 1; }
    log "Unmounting orphaned sessions & purging temporary storage..."
    if [[ -d "$cache_home" ]]; then
        while IFS= read -r -d '' pt; do
            if declare -F safe_unmount >/dev/null 2>&1; then
                safe_unmount "$pt" || true
            fi
        done < <(find "$cache_home" -maxdepth 2 -type d -name 'mnt_*' -print0 2>/dev/null)
        for pattern in "$cache_home"/mnt_* "$cache_home"/tmp/* "$cache_home"/build_* "$cache_home"/wrap_ai_*; do
            [[ -e "$pattern" || -L "$pattern" ]] || continue
            if mountpoint -q -- "$pattern" 2>/dev/null; then
                warn "Skipping active mount point: $pattern"
                continue
            fi
            rm -rf -- "$pattern"
        done
    fi
    info "Cleanup complete."
}

# ==============================================================================
# Unified Search Engine (Configured Repositories, GitHub Releases & Debian/APT)
# ==============================================================================

cmd_search() {
    local repo_filter="" exact=0
    local -a search_words=()

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --repo|-r)
                repo_filter="${2:-}"
                shift 2
                ;;
            --exact|-e)
                exact=1
                shift
                ;;
            *)
                search_words+=("$1")
                shift
                ;;
        esac
    done

    local query="${search_words[*]:-}"
    [[ -n "$query" ]] || { error "Usage: ulpm search [--repo <name>] [--exact] <keyword>"; return 1; }

    check_dependencies jq || return 1

    # 1. Search in configured repositories
    if declare -F repo_iter_packages >/dev/null 2>&1; then
        local found_repo=0
        printf '\n\033[1;36m[ Configured Repositories ]\033[0m\n'
        printf '%s\n' '----------------------------------------------------------------------------------------'
        printf '\033[1m%-14s %-30s %-14s %-10s %s\033[0m\n' "REPO" "ID" "VERSION" "ARCH" "NAME"
        printf '%s\n' '----------------------------------------------------------------------------------------'

        local r_repo r_id r_name r_ver r_arch r_file r_sha r_base r_desc
        while IFS=$'\t' read -r r_repo r_id r_name r_ver r_arch r_file r_sha r_base r_desc; do
            [[ -n "$repo_filter" && "$r_repo" != "$repo_filter" ]] && continue

            local match=0
            if (( exact )); then
                [[ "$r_id" == "$query" || "$r_name" == "$query" ]] && match=1
            else
                local blob
                blob="$r_id $r_name $r_ver $r_arch $r_desc"
                grep -qi -- "$query" <<< "$blob" && match=1
            fi

            if (( match )); then
                printf '%-14s %-30s %-14s %-10s %s\n' "$r_repo" "$r_id" "$r_ver" "$r_arch" "$r_name"
                if [[ -n "$r_desc" ]]; then
                    printf '               \033[0;90m%s\033[0m\n' "${r_desc:0:70}"
                fi
                found_repo=1
            fi
        done < <(repo_iter_packages)

        if (( found_repo == 0 )); then
            printf '  No matches in configured repositories.\n'
        fi
    fi

    # 2. Remote search in GitHub Releases and Debian/APT packages
    local is_debian_like=false
    if [[ -r /etc/os-release ]] && grep -qiE '^(ID|ID_LIKE)=.*(debian|ubuntu)' /etc/os-release; then
        is_debian_like=true
    elif command -v dpkg >/dev/null 2>&1 && command -v apt-get >/dev/null 2>&1; then
        is_debian_like=true
    fi

    local arch arch_regex
    arch="$(detect_arch)"
    case "$arch" in
        arm64|aarch64) arch_regex='arm64|aarch64|arm-64|armv8|arm64v8|all' ;;
        x86_64|amd64)  arch_regex='amd64|x86_64|x86-64|x64|all' ;;
        armv7l|armhf)  arch_regex='armv7|armhf|armv7l|all' ;;
        *)             arch_regex="$arch|all" ;;
    esac

    # shellcheck disable=SC2034
    local -a global_targets=() global_types=() global_assets=() global_labels=()
    local display_idx=1 gh_query raw_results raw_count
    gh_query="$(printf '%s' "$query" | sed 's/ /+/g')"
    raw_results="$(fetch_github_api "search/repositories?q=${gh_query}+in:name&sort=stars&order=desc&per_page=10" 15 2>/dev/null)" || raw_results=''
    raw_count="$(jq -r '.items | length // 0' <<< "$raw_results" 2>/dev/null || printf '0')"

    if [[ "$raw_count" =~ ^[0-9]+$ ]] && (( raw_count > 0 )); then
        printf '\n\033[1;32m[ GitHub Upstream Releases ]\033[0m\n'
        printf '%s\n' '----------------------------------------------------------------------------------------'
        while IFS=$'\t' read -r repo stars desc; do
            [[ -n "$repo" ]] || continue
            local rel_data assets_json aname aurl
            rel_data="$(fetch_github_api "repos/${repo}/releases/latest" 30 2>/dev/null)" || continue
            assets_json="$(jq -r '.assets[]? | [.name, .browser_download_url] | @tsv' <<< "$rel_data" 2>/dev/null)"
            [[ -n "$assets_json" ]] || continue

            local -a compat_names=() compat_urls=()
            while IFS=$'\t' read -r aname aurl; do
                [[ -n "$aname" && -n "$aurl" ]] || continue
                [[ "$aname" =~ \.(lpk|appimage|deb)$ ]] || continue
                if grep -qiE "$arch_regex" <<< "$aname"; then
                    if [[ "$arch" == arm64 || "$arch" == aarch64 ]] && grep -qiE 'x86|amd64|i386|i686' <<< "$aname"; then
                        continue
                    fi
                    if [[ "$arch" == x86_64 || "$arch" == amd64 ]] && grep -qiE '(^|[^a-z0-9])(arm|aarch64?|armv[0-9]+)([^a-z0-9]|$)' <<< "$aname"; then
                        continue
                    fi
                    compat_names+=("$aname")
                    compat_urls+=("$aurl")
                fi
            done <<< "$assets_json"

            local selected_type='' selected_url='' selected_filename='' priority
            for priority in lpk appimage deb; do
                [[ "$priority" != deb || "$is_debian_like" == true ]] || continue
                local j
                for (( j=0; j<${#compat_names[@]}; j++ )); do
                    if [[ "${compat_names[j],,}" == *".$priority" ]]; then
                        selected_filename="${compat_names[j]}"
                        selected_url="${compat_urls[j]}"
                        case "$priority" in
                            lpk)      selected_type=LPK ;;
                            appimage) selected_type=APPIMAGE ;;
                            deb)      selected_type=DEB ;;
                        esac
                        break
                    fi
                done
                [[ -n "$selected_type" ]] && break
            done

            [[ -n "$selected_type" ]] || continue
            global_targets[display_idx]="$repo"
            global_types[display_idx]="$selected_type"
            global_assets[display_idx]="$selected_url"
            global_labels[display_idx]="$selected_filename"

            local badge=""
            case "$selected_type" in
                LPK)      badge="\033[1;32m[1. Native LPK]\033[0m" ;;
                APPIMAGE) badge="\033[1;34m[2. AppImage]\033[0m" ;;
                DEB)      badge="\033[1;33m[3. Debian .deb]\033[0m" ;;
            esac

            printf " \033[1;33m[%d]\033[0m %b \033[1m%-25s\033[0m \033[1;33m★ %-5s\033[0m\n     \033[0;90mAsset: %s\033[0m\n     \033[0;90m%s\033[0m\n" \
                "$display_idx" "$badge" "$repo" "$stars" "$selected_filename" "${desc:0:70}"
            (( display_idx++ ))
        done < <(jq -r '.items[]? | [.full_name, (.stargazers_count|tostring), (.description // "No description")] | @tsv' <<< "$raw_results" 2>/dev/null)
    fi

    if [[ "$is_debian_like" == true ]] && command -v apt-cache >/dev/null 2>&1; then
        printf '\n\033[1;35m[ Native Debian / APT Candidates ]\033[0m\n'
        printf '%s\n' '----------------------------------------------------------------------------------------'
        local apt_results
        apt_results="$(apt-cache search "$query" 2>/dev/null | head -n 5 || true)"
        if [[ -n "$apt_results" ]]; then
            while IFS= read -r line; do
                [[ -n "$line" ]] || continue
                local apt_pkg apt_desc
                apt_pkg="$(awk '{print $1}' <<< "$line")"
                apt_desc="$(cut -d' ' -f2- <<< "$line")"
                global_targets[display_idx]="$apt_pkg"
                global_types[display_idx]=APT
                global_assets[display_idx]=''
                printf " \033[1;33m[%d]\033[0m \033[0;35m[4. APT]\033[0m \033[1m%-25s\033[0m\n     \033[0;90m%s\033[0m\n" \
                    "$display_idx" "$apt_pkg" "${apt_desc:0:70}"
                (( display_idx++ ))
            done <<< "$apt_results"
        else
            printf '  No direct APT packages matching query.\n'
        fi
    fi

    local total_options=$(( display_idx - 1 ))
    printf '%s\n' '----------------------------------------------------------------------------------------'
    (( total_options > 0 )) || { warn "No package candidates found for '$query'."; return 0; }
    [[ -r /dev/tty ]] || { error 'Interactive selection requires a terminal.'; return 1; }

    printf '\033[1;36mSelect package(s) to install (e.g. 1, 1 2, 1-3) [default: cancel]: \033[0m'
    local raw_input
    IFS= read -r raw_input < /dev/tty || return 1
    [[ -n "$raw_input" ]] || { log 'Operation cancelled.'; return 0; }
    raw_input="${raw_input//,/ }"
    local -a tokens=() selected=() unique_indices=()
    read -r -a tokens <<< "$raw_input"
    local token start end i
    for token in "${tokens[@]}"; do
        if [[ "$token" =~ ^([0-9]+)-([0-9]+)$ ]]; then
            start="${BASH_REMATCH[1]}"
            end="${BASH_REMATCH[2]}"
            if (( start > 0 && end <= total_options && start <= end && end - start <= 100 )); then
                for (( i=start; i<=end; i++ )); do
                    selected+=("$i")
                done
            fi
        elif [[ "$token" =~ ^[0-9]+$ ]] && (( token >= 1 && token <= total_options )); then
            selected+=("$token")
        fi
    done
    (( ${#selected[@]} > 0 )) || { log 'No valid selection; operation cancelled.'; return 0; }
    mapfile -t unique_indices < <(printf '%s\n' "${selected[@]}" | sort -nu)
    local idx target type asset_url
    for idx in "${unique_indices[@]}"; do
        target="${global_targets[idx]}"
        type="${global_types[idx]}"
        asset_url="${global_assets[idx]}"
        printf '\n\033[1;34m:: Processing candidate [%s]: %s (%s)...\033[0m\n' "$idx" "$target" "$type"
        case "$type" in
            LPK)
                info 'Installing upstream native LPK...'
                INSTALL_ORIGIN="$asset_url" cmd_install "$asset_url" || warn "Installation failed for $target."
                ;;
            APPIMAGE)
                info 'Wrapping AppImage upstream release into LPK...'
                local cache_home="${ULPM_CACHE_HOME:-${XDG_CACHE_HOME:-$HOME/.cache}/ulpm}"
                mkdir -p "$cache_home" || continue
                local app_bin="${global_labels[idx]}" tmp_ai wrap_root out_lpk
                tmp_ai="$(mktemp "$cache_home/stream_ai_XXXXXX.AppImage")" || continue
                if ! curl -fL --retry 2 --connect-timeout 15 --progress-bar "$asset_url" -o "$tmp_ai"; then
                    error "Failed to download $asset_url"
                    rm -f -- "$tmp_ai"
                    continue
                fi
                chmod +x "$tmp_ai" || { rm -f -- "$tmp_ai"; continue; }
                wrap_root="$(mktemp -d "$cache_home/wrap_ai_XXXXXX")" || { rm -f -- "$tmp_ai"; continue; }
                mkdir -p "$wrap_root/bin" || { rm -rf -- "$wrap_root"; rm -f -- "$tmp_ai"; continue; }
                mv -- "$tmp_ai" "$wrap_root/bin/$app_bin" || { rm -rf -- "$wrap_root"; continue; }
                ln -sf -- "bin/$app_bin" "$wrap_root/AppRun" 2>/dev/null || true
                out_lpk="${app_bin}.lpk"
                if cmd_pack "$wrap_root" "$app_bin" "$out_lpk"; then
                    INSTALL_ORIGIN="https://github.com/$target" cmd_install "$out_lpk" || warn "Installation failed for $target."
                fi
                rm -rf -- "$wrap_root"
                ;;
            DEB)
                info 'Converting upstream Debian package to LPK...'
                local out_lpk="${target##*/}.lpk"
                if cmd_deb_pack "$asset_url" "${target##*/}" "$out_lpk"; then
                    INSTALL_ORIGIN="https://github.com/$target" cmd_install "$out_lpk" || warn "Installation failed for $target."
                fi
                ;;
            APT)
                info 'Packaging APT package to LPK...'
                local out_lpk="${target}.lpk"
                if cmd_deb_pack "$target" "$target" "$out_lpk"; then
                    INSTALL_ORIGIN="apt:$target" cmd_install "$out_lpk" || warn "Installation failed for $target."
                fi
                ;;
        esac
    done
}

cmd_list() {
    local db_file="${ULPM_DB:-${ULPM_DATA_HOME:-$HOME/.local/share/ulpm}/installed.db}"
    local apps_dir="${ULPM_APPS_DIR:-$HOME/.local/share/ulpm/apps}"
    [[ -f "$db_file" && -s "$db_file" ]] || { info "No applications installed."; return 0; }

    info "Installed ULPM Applications:"
    printf '%s\n' '--------------------------------------------------------------------------------'
    printf '%-25s %-15s %-12s %-24s\n' "NAME" "VERSION" "SIZE" "ID"
    printf '%s\n' '--------------------------------------------------------------------------------'
    local id name ver ts origin sz
    while IFS='|' read -r id name ver ts origin _fingerprint; do
        [[ -n "$name" ]] || continue
        sz='-'
        if [[ -f "$apps_dir/$name/$name.lpk" ]]; then
            sz="$(du -sh -- "$apps_dir/$name/$name.lpk" 2>/dev/null | cut -f1)"
        elif [[ -f "$apps_dir/$name.lpk" ]]; then
            sz="$(du -sh -- "$apps_dir/$name.lpk" 2>/dev/null | cut -f1)"
        elif [[ -f "$apps_dir/io.lpk.${name,,}.lpk" ]]; then
            sz="$(du -sh -- "$apps_dir/io.lpk.${name,,}.lpk" 2>/dev/null | cut -f1)"
        fi
        printf '%-25.25s %-15.15s %-12s %-24.24s\n' "$name" "$ver" "${sz:--}" "$id"
    done < "$db_file"
    printf '%s\n' '--------------------------------------------------------------------------------'
}

cmd_info() {
    local target="${1:-}"
    [[ -n "$target" ]] || { error "Usage: ulpm info <app_name|app_id>"; return 1; }

    local lpk_file
    lpk_file="$(_manage_resolve_installed_lpk "$target")" || {
        error "Application not found: $target"
        return 1
    }

    local manifest_raw
    manifest_raw="$(_get_pkg_manifest "$lpk_file")" || {
        error "Could not read manifest from package: $lpk_file"
        return 1
    }

    printf '%s\n' '================================================================================'
    printf '%s\n' '                              PACKAGE INFORMATION'
    printf '%s\n' '================================================================================'
    printf '%s\n' "$manifest_raw" | jq -C .
    printf '%s\n' '================================================================================'
    printf 'File: %s\n' "$lpk_file"
    printf 'Size: %s bytes\n' "$(stat -c '%s' "$lpk_file" 2>/dev/null || stat -f '%z' "$lpk_file" 2>/dev/null || echo '-')"
}

cmd_verify() {
    local package="${1:-}" rc=0
    [[ -n "$package" ]] || { error 'Usage: ulpm verify <package.lpk>'; return 2; }
    [[ -f "$package" && -r "$package" && ! -L "$package" ]] || {
        error "Package not found or unreadable: $package"
        return 1
    }
    verify_package "$package" || rc=$?
    case "$rc" in
        0) info 'Signature status: valid and trusted.'; return 0 ;;
        2) error 'Signature status: unsigned package.'; return 1 ;;
        3) error 'Signature status: signature valid, publisher key not trusted.'; return 1 ;;
        *) error 'Signature status: invalid or unreadable signature.'; return 1 ;;
    esac
}

cmd_inspect() {
    local package="${1:-}" manifest="" rc=0
    [[ -n "$package" ]] || { error 'Usage: ulpm inspect <package.lpk>'; return 2; }
    [[ -f "$package" && -r "$package" ]] || { error "Package not found or unreadable: $package"; return 1; }

    if declare -F verify_package >/dev/null 2>&1; then
        verify_package "$package" || rc=$?
        case "$rc" in
            0) info 'Signature status: valid and trusted.' ;;
            2) warn 'Signature status: unsigned package.' ;;
            3) warn 'Signature status: signature valid, publisher key not trusted.' ;;
            *) error 'Signature status: invalid or unreadable signature.'; return 1 ;;
        esac
    fi

    manifest="$(_get_pkg_manifest "$package")" || {
        error 'Could not read package manifest.'
        return 1
    }
    if jq -e 'has("provenance")' <<< "$manifest" >/dev/null 2>&1; then
        while IFS= read -r _prov_line; do [[ -n "$_prov_line" ]] && warn "$_prov_line"; done < <(manifest_provenance_summary "$manifest")
    fi
    printf '%s\n' "$manifest" | jq .
}
