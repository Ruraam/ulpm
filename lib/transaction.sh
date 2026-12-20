#!/usr/bin/env bash
# ==============================================================================
# lib/transaction.sh - Multi-package Atomic Transaction Engine with WAL
# ULPM v6.0.0 Architecture Engine (v5.3 Crash Recovery & Persistent LIFO Rollback)
# ==============================================================================

_txn_safe_name() {
    printf '%s' "${1:-}" | tr -cd 'a-zA-Z0-9._-'
}

_txn_wal_dir() {
    local base="${ULPM_STATE_HOME:-${XDG_STATE_HOME:-$HOME/.local/state}/ulpm}"
    printf '%s/wal\n' "$base"
}

_txn_pending_recovery() {
    local wal_dir
    wal_dir="$(_txn_wal_dir)"
    [[ -d "$wal_dir" ]] || return 1
    shopt -s nullglob
    local journals=("$wal_dir"/*.wal)
    shopt -u nullglob
    (( ${#journals[@]} > 0 ))
}


_txn_state_root() {
    local base="${ULPM_STATE_HOME:-${XDG_STATE_HOME:-$HOME/.local/state}/ulpm}"
    printf '%s/transactions\n' "$base"
}

# New snapshots live in durable state; old cache snapshots remain recoverable.
_txn_snapshot_allowed() {
    local path="${1:-}" real allowed
    [[ -n "$path" ]] || return 1
    real="$(readlink -m -- "$path" 2>/dev/null)" || return 1
    for allowed in "$(_txn_state_root)" "${ULPM_CACHE_HOME:-${XDG_CACHE_HOME:-$HOME/.cache}/ulpm}/transactions"; do
        [[ -n "$allowed" && "$real" == "$allowed"/* ]] && return 0
    done
    return 1
}

_txn_validate_meta() {
    local snap="${1:-}" meta id name existed db_existed history_existed
    [[ -n "$snap" && -d "$snap" && ! -L "$snap" ]] || {
        error "Transaction snapshot is missing: ${snap:-<empty>}"
        return 1
    }
    meta="$snap/meta.json"
    [[ -f "$meta" && ! -L "$meta" ]] || {
        error "Transaction metadata is missing or symlinked: $meta"
        return 1
    }
    jq -e '
        type == "object"
        and .format == 1
        and (.db_existed | type) == "boolean"
        and (.history_existed | type) == "boolean"
        and (.items | type) == "array"
        and (.items | length) > 0
        and all(.items[]; (.id | type) == "string" and (.name | type) == "string"
            and (.existed == 0 or .existed == 1))
    ' "$meta" >/dev/null 2>&1 || {
        error "Corrupted transaction metadata: $meta"
        return 1
    }
    db_existed="$(jq -r '.db_existed' "$meta")"
    history_existed="$(jq -r '.history_existed' "$meta")"
    while IFS=$'\t' read -r id name existed; do
        is_safe_app_id "$id" || { error "Unsafe app id in transaction metadata: $id"; return 1; }
        is_safe_app_name "$name" || { error "Unsafe app name in transaction metadata: $name"; return 1; }
        if [[ "$existed" == 1 ]]; then
            [[ -d "$snap/apps/$name" && ! -L "$snap/apps/$name" ]] || {
                error "Snapshot is missing the saved directory for '$name'."
                return 1
            }
        fi
    done < <(jq -r '.items[] | [.id, .name, (.existed | tostring)] | @tsv' "$meta")
    if [[ "$db_existed" == true ]]; then
        [[ -f "$snap/installed.db" && ! -L "$snap/installed.db" ]] || {
            error "Snapshot metadata says installed.db existed, but it is missing."
            return 1
        }
    fi
    if [[ "$history_existed" == true ]]; then
        [[ -d "$snap/history" && ! -L "$snap/history" ]] || {
            error "Snapshot metadata says history existed, but it is missing."
            return 1
        }
    fi
    return 0
}

_txn_sync_snapshot() {
    local snap="${1:-}" failed=0 f d
    [[ -n "$snap" && -d "$snap" ]] || return 1
    while IFS= read -r -d '' f; do
        sync_file "$f" || failed=1
    done < <(find "$snap" -type f -print0 2>/dev/null)
    while IFS= read -r -d '' d; do
        sync_dir "$d" || failed=1
    done < <(find "$snap" -type d -print0 2>/dev/null)
    (( failed == 0 ))
}

_txn_restore_file() {
    local saved="$1" target="$2" tmp parent
    parent="$(dirname -- "$target")"
    mkdir -p -- "$parent" || return 1
    if [[ -e "$saved" ]]; then
        [[ -f "$saved" && ! -L "$saved" ]] || return 1
        tmp="$target.restore.$$"
        rm -f -- "$tmp" || return 1
        cp -a -- "$saved" "$tmp" || return 1
        if ! sync_file "$tmp"; then
            rm -f -- "$tmp"
            return 1
        fi
        rm -f -- "$target" || { rm -f -- "$tmp"; return 1; }
        mv -f -- "$tmp" "$target" || return 1
        sync_dir "$parent" || return 1
    else
        rm -f -- "$target" || return 1
        sync_dir "$parent" || return 1
    fi
}

_txn_restore_tree() {
    local saved="$1" target="$2" existed="$3" parent tmp
    parent="$(dirname -- "$target")"
    mkdir -p -- "$parent" || return 1
    if [[ "$existed" == 1 ]]; then
        [[ -d "$saved" && ! -L "$saved" ]] || return 1
        tmp="$target.restore.$$"
        rm -rf -- "$tmp" || return 1
        cp -a -- "$saved" "$tmp" || return 1
        sync_dir "$parent" || { rm -rf -- "$tmp"; return 1; }
        rm -rf -- "$target" || return 1
        mv -f -- "$tmp" "$target" || return 1
        sync_dir "$parent" || return 1
    else
        rm -rf -- "$target" || return 1
        sync_dir "$parent" || return 1
    fi
}

_txn_verify_file() {
    local saved="$1" target="$2"
    if [[ -e "$saved" ]]; then
        [[ -f "$target" && ! -L "$target" ]] && cmp -s -- "$saved" "$target"
    else
        [[ ! -e "$target" && ! -L "$target" ]]
    fi
}

_txn_verify_tree() {
    local saved="$1" target="$2" existed="$3"
    if [[ "$existed" == 1 ]]; then
        [[ -d "$target" && ! -L "$target" ]] || return 1
        diff -rq --no-dereference -- "$saved" "$target" >/dev/null 2>&1
    else
        [[ ! -e "$target" && ! -L "$target" ]]
    fi
}

_txn_verify_restored() {
    local snap="$1" apps_dir="$2" db="$3" history="$4" data_home="$5"
    local id name existed failed=0 consents_dir
    consents_dir="$(_ulpm_consents_dir)"
    while IFS=$'\t' read -r id name existed; do
        _txn_verify_tree "$snap/apps/$name" "$apps_dir/$name" "$existed" || {
            error "Rollback verification failed for application directory: $name"
            failed=1
        }
        _txn_verify_file "$snap/icons/$id.png" "$data_home/icons/hicolor/256x256/apps/$id.png" || { error "Rollback verification failed for 256px icon: $id"; failed=1; }
        _txn_verify_file "$snap/icons_512/$id.png" "$data_home/icons/hicolor/512x512/apps/$id.png" || { error "Rollback verification failed for 512px icon: $id"; failed=1; }
        _txn_verify_file "$snap/desktop/$id.desktop" "$data_home/applications/$id.desktop" || { error "Rollback verification failed for launcher: $id"; failed=1; }
        _txn_verify_file "$snap/consents/$id.json" "$consents_dir/$id.json" || { error "Rollback verification failed for consent record: $id"; failed=1; }
    done < <(jq -r '.items[] | [.id, .name, (.existed | tostring)] | @tsv' "$snap/meta.json")

    if [[ "$(jq -r '.db_existed' "$snap/meta.json")" == true ]]; then
        _txn_verify_file "$snap/installed.db" "$db" || { error "Rollback verification failed for installed.db"; failed=1; }
    else
        [[ ! -e "$db" && ! -L "$db" ]] || { error "Rollback verification found an installed.db that did not exist before."; failed=1; }
    fi

    if [[ "$(jq -r '.history_existed' "$snap/meta.json")" == true ]]; then
        _txn_verify_tree "$snap/history" "$history" 1 || { error "Rollback verification failed for package history"; failed=1; }
    else
        [[ ! -e "$history" && ! -L "$history" ]] || { error "Rollback verification found a history directory that did not exist before."; failed=1; }
    fi
    (( failed == 0 ))
}

_txn_rollback() {
    local snap="$1" apps_dir="$2" db="$3" history="$4" data_home="$5"
    [[ -n "$snap" ]] || return 1
    if ! _txn_validate_meta "$snap"; then
        error "Refusing rollback without a complete, valid snapshot."
        return 1
    fi

    local failed=0 i id name existed consents_dir
    local -a t_ids=() t_names=() t_existed=()
    while IFS=$'\t' read -r id name existed; do
        t_ids+=("$id")
        t_names+=("$name")
        t_existed+=("$existed")
    done < <(jq -r '.items[] | [.id, .name, (.existed | tostring)] | @tsv' "$snap/meta.json")
    consents_dir="$(_ulpm_consents_dir)"

    # LIFO rollback. Every step is idempotent because the snapshot stays intact.
    for ((i = ${#t_names[@]} - 1; i >= 0; i--)); do
        id="${t_ids[$i]}"
        name="${t_names[$i]}"
        existed="${t_existed[$i]}"
        _txn_restore_tree "$snap/apps/$name" "$apps_dir/$name" "$existed" || failed=1
        _txn_restore_file "$snap/icons/$id.png" "$data_home/icons/hicolor/256x256/apps/$id.png" || failed=1
        _txn_restore_file "$snap/icons_512/$id.png" "$data_home/icons/hicolor/512x512/apps/$id.png" || failed=1
        _txn_restore_file "$snap/desktop/$id.desktop" "$data_home/applications/$id.desktop" || failed=1
        _txn_restore_file "$snap/consents/$id.json" "$consents_dir/$id.json" || failed=1
    done

    if [[ "$(jq -r '.db_existed' "$snap/meta.json")" == true ]]; then
        _txn_restore_file "$snap/installed.db" "$db" || failed=1
    else
        rm -f -- "$db" || failed=1
        sync_dir "$(dirname -- "$db")" || failed=1
    fi

    if [[ "$(jq -r '.history_existed' "$snap/meta.json")" == true ]]; then
        _txn_restore_tree "$snap/history" "$history" 1 || failed=1
    else
        _txn_restore_tree "" "$history" 0 || failed=1
    fi

    if (( failed == 0 )) && _txn_verify_restored "$snap" "$apps_dir" "$db" "$history" "$data_home"; then
        refresh_desktop_environment >/dev/null 2>&1 || true
        return 0
    fi
    error "Rollback could not be verified; the snapshot is retained at: $snap"
    return 1
}

# Post-crash recovery engine. A journal is never deleted unless its snapshot
# was validated, restored and verified.
cmd_transaction_recover() {
    local wal_dir
    wal_dir="$(_txn_wal_dir)"
    [[ -d "$wal_dir" ]] || return 0

    shopt -s nullglob
    local journals=("$wal_dir"/*.wal)
    shopt -u nullglob

    (( ${#journals[@]} == 0 )) && return 0

    warn "Detected unfinished transaction journal(s). Performing crash recovery..."
    local release_needed=0
    if [[ "${ULPM_LOCK_HELD:-0}" != 1 ]]; then
        acquire_lock 10 || { error "Cannot acquire lock to perform transaction recovery."; return 1; }
        release_needed=1
    fi

    local db="${ULPM_DB:-${ULPM_DATA_HOME:-$HOME/.local/share/ulpm}/installed.db}"
    local apps_dir="${ULPM_APPS_DIR:-$HOME/.local/share/ulpm/apps}"
    local data_home="${XDG_DATA_HOME:-$HOME/.local/share}"
    local history="${ULPM_DATA_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/ulpm}/history"

    local failed=0 j snap_path
    for j in "${journals[@]}"; do
        snap_path="$(head -n 1 "$j" 2>/dev/null | tr -d '\r\n' || true)"
        if [[ -z "$snap_path" ]]; then
            error "Transaction journal is empty: $j. Journal retained; resolve it explicitly."
            failed=1
            continue
        fi
        if ! _txn_snapshot_allowed "$snap_path"; then
            error "Transaction snapshot path is outside ULPM state/cache: $snap_path (journal: $j)."
            error "Journal retained; no files were deleted."
            failed=1
            continue
        fi
        if [[ ! -d "$snap_path" ]]; then
            error "Transaction snapshot is missing: $snap_path (journal: $j)."
            error "Journal retained. Restore the snapshot or abandon the journal explicitly."
            failed=1
            continue
        fi
        if ! _txn_validate_meta "$snap_path"; then
            error "Transaction metadata is invalid for $snap_path (journal: $j)."
            error "Journal and snapshot retained; resolve them explicitly."
            failed=1
            continue
        fi

        log "Recovering from snapshot: $snap_path..."
        if ! _txn_rollback "$snap_path" "$apps_dir" "$db" "$history" "$data_home"; then
            error "Recovery failed at $snap_path; journal and snapshot retained."
            failed=1
            continue
        fi
        info "Rollback restored and verified: $snap_path"

        if ! rm -f -- "$j"; then
            error "Could not remove recovered journal: $j"
            failed=1
            continue
        fi
        if ! sync_dir "$wal_dir"; then
            warn "Journal removal could not be made durable; snapshot retained at $snap_path."
            failed=1
            continue
        fi
        if ! rm -rf -- "$snap_path"; then
            warn "Could not remove recovered snapshot: $snap_path"
        elif ! sync_dir "$(dirname -- "$snap_path")"; then
            warn "Snapshot removal could not be made durable: $snap_path"
        fi
    done

    if (( release_needed == 1 )); then
        release_lock
    fi
    (( failed == 0 ))
}

# Explicit operator action: retain the journal and snapshot under abandoned/
# instead of pretending recovery succeeded.
_txn_abandon_locked() {
    local journal_arg="${1:-}" wal_dir j snap_path dest ts
    [[ -n "$journal_arg" ]] || { error 'Usage: ulpm transaction abandon <journal.wal|txn-id>'; return 2; }
    wal_dir="$(_txn_wal_dir)"
    if [[ "$journal_arg" == */* ]]; then
        j="$journal_arg"
    else
        j="$wal_dir/${journal_arg%.wal}.wal"
    fi
    [[ -f "$j" && ! -L "$j" ]] || { error "Transaction journal not found: $j"; return 1; }
    [[ "$(dirname -- "$j")" == "$wal_dir" ]] || { error "Journal must be inside $wal_dir"; return 1; }

    snap_path="$(head -n 1 "$j" 2>/dev/null | tr -d '\r\n' || true)"
    if [[ -n "$snap_path" ]] && ! _txn_snapshot_allowed "$snap_path"; then
        error "Snapshot path is outside ULPM state/cache: $snap_path"
        return 1
    fi

    ts="$(date +%s)"
    dest="${ULPM_STATE_HOME:-${XDG_STATE_HOME:-$HOME/.local/state}/ulpm}/abandoned/${ts}-$(basename -- "$j" .wal)"
    mkdir -p -- "$dest" || return 1
    mv -- "$j" "$dest/" || return 1
    if [[ -n "$snap_path" && -d "$snap_path" ]]; then
        mv -- "$snap_path" "$dest/snapshot" || { warn "Journal moved but snapshot could not be moved: $snap_path"; return 1; }
    fi
    sync_dir "$wal_dir" 2>/dev/null || warn "Could not sync journal directory after abandonment."
    warn "Transaction abandoned without rollback. Journal and snapshot retained at: $dest"
    return 0
}

cmd_transaction_abandon() {
    local release_needed=0 rc=0
    if [[ "${ULPM_LOCK_HELD:-0}" != 1 ]]; then
        acquire_lock 10 || { error "Cannot acquire lock to abandon a transaction."; return 1; }
        release_needed=1
    fi
    _txn_abandon_locked "$@" || rc=$?
    if (( release_needed == 1 )); then
        release_lock
    fi
    return "$rc"
}

cmd_transaction() {
    local action="${1:-}"
    shift 2>/dev/null || shift $#

    case "$action" in
        recover)
            cmd_transaction_recover
            return $?
            ;;
        abandon)
            cmd_transaction_abandon "$@"
            return $?
            ;;
        install)
            ;;
        *)
            error 'Usage: ulpm transaction <install|recover|abandon> [args...]'
            return 2
            ;;
    esac

    local preferred_repo=''
    local allow_downgrade=0
    local -a roots=()
    while (( $# )); do
        case "$1" in
            --repo)
                (( $# >= 2 )) || {
                    error '--repo requires a repository name.'
                    return 2
                }
                preferred_repo="$2"
                shift 2
                ;;
            --allow-downgrade)
                allow_downgrade=1
                shift
                ;;
            --*)
                error "Unknown transaction option: $1"
                return 2
                ;;
            *)
                roots+=("$1")
                shift
                ;;
        esac
    done
    (( ${#roots[@]} > 0 )) || {
        error 'Usage: ulpm transaction install <app-id> [app-id ...]'
        return 2
    }

    check_dependencies jq sha256sum unsquashfs sync || return 1

    local arg
    for arg in "${roots[@]}"; do
        is_safe_app_id "$arg" || {
            error "Invalid package ID: $arg"
            return 2
        }
    done
    if [[ -n "$preferred_repo" ]]; then
        _repo_name_ok "$preferred_repo" || {
            error "Invalid repository name: $preferred_repo"
            return 2
        }
    fi

    # Acquire lock for the ENTIRE transaction lifespan
    acquire_lock 10 || return 1

    # Safe crash recovery while holding the transaction lock
    cmd_transaction_recover || { release_lock; return 1; }

    if [[ "${ULPM_SKIP_REPO_REFRESH:-0}" != 1 ]]; then
        cmd_repo update || warn 'Repository refresh had errors; resolving from verified cached indexes.'
    fi

    local work_root="${ULPM_CACHE_HOME:-${XDG_CACHE_HOME:-$HOME/.cache}/ulpm}/transactions"
    local wal_dir snap_root
    wal_dir="$(_txn_wal_dir)"
    snap_root="$(_txn_state_root)"
    mkdir -p -- "$work_root" "$wal_dir" "$snap_root" || { release_lock; return 1; }
    chmod 700 -- "$snap_root" 2>/dev/null || true

    local work snap wal_file txn_uuid
    txn_uuid="txn_${$}_${RANDOM}"
    work="$(mktemp -d "$work_root/${txn_uuid}.XXXXXX")" || { release_lock; return 1; }
    snap="$snap_root/${txn_uuid}"
    wal_file="$wal_dir/${txn_uuid}.wal"

    local db="${ULPM_DB:-${ULPM_DATA_HOME:-$HOME/.local/share/ulpm}/installed.db}"
    local apps_dir="${ULPM_APPS_DIR:-$HOME/.local/share/ulpm/apps}"
    local data_home="${XDG_DATA_HOME:-$HOME/.local/share}"
    local history="${ULPM_DATA_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/ulpm}/history"

    _safe_managed_dir "$apps_dir" || {
        rm -rf -- "$work"
        release_lock
        error "Refusing unsafe application directory: $apps_dir"
        return 1
    }
    [[ ! -L "$apps_dir" ]] || {
        rm -rf -- "$work"
        release_lock
        error "Refusing symlinked application directory: $apps_dir"
        return 1
    }
    mkdir -p -- "$snap/apps" "$snap/icons" "$snap/icons_512" "$snap/desktop" "$snap/consents" \
        "$work/packages" "$apps_dir" "$(dirname -- "$db")" || {
        rm -rf -- "$work" "$snap"
        release_lock
        return 1
    }
    chmod 700 -- "$snap" 2>/dev/null || true
    [[ ! -L "$db" ]] || {
        rm -rf -- "$work" "$snap"
        release_lock
        error 'Refusing symlinked installed database.'
        return 1
    }

    local db_existed=false history_existed=false
    if [[ -e "$db" ]]; then
        [[ -f "$db" ]] || {
            rm -rf -- "$work" "$snap"
            release_lock
            error "Installed database is not a regular file: $db"
            return 1
        }
        cp -a -- "$db" "$snap/installed.db" || {
            rm -rf -- "$work" "$snap"
            release_lock
            error 'Could not snapshot installed database.'
            return 1
        }
        db_existed=true
    fi
    if [[ -e "$history" ]]; then
        [[ -d "$history" && ! -L "$history" ]] || {
            rm -rf -- "$work" "$snap"
            release_lock
            error "Refusing unsafe package history directory: $history"
            return 1
        }
        cp -a -- "$history" "$snap/history" || {
            rm -rf -- "$work" "$snap"
            release_lock
            error 'Could not snapshot package history.'
            return 1
        }
        history_existed=true
    fi

    local -a plan=()
    local -a plan_cmd=(--upgrade-roots)
    [[ -n "$preferred_repo" ]] && plan_cmd+=(--repo "$preferred_repo")
    local plan_json
    plan_json="$(_deps_resolve_plan "${plan_cmd[@]}" "${roots[@]}")" || {
        rm -rf -- "$work"
        release_lock
        return 1
    }
    local plan_line
    while IFS= read -r plan_line; do
        [[ -n "$plan_line" ]] && plan+=("$plan_line")
    done <<< "$plan_json"

    local -a TXN_IDS=() TXN_NAMES=() TXN_EXISTED=() PKG_FILES=() PKG_REPOS=() PKG_VERSIONS=()
    local entry id repo name version file hash base pkg got manifest_raw manifest_id manifest_version existing_name constraint

    if (( ${#plan[@]} == 0 )); then
        info 'Nothing to install: all requested packages and dependencies are already satisfied.'
        rm -rf -- "$work"
        release_lock
        return 0
    fi
    info "Resolved transaction: ${#plan[@]} package(s) planned. Downloading and verifying before mutation..."

    for entry in "${plan[@]}"; do
        id="$(jq -r '.id' <<< "$entry")"
        repo="$(jq -r '.repo' <<< "$entry")"
        name="$(jq -r '.name // .id' <<< "$entry")"
        version="$(jq -r '.version' <<< "$entry")"
        version="$(_ulpm_canonical_version "$version")"
        file="$(jq -r '.file' <<< "$entry")"
        hash="$(jq -r '.sha256' <<< "$entry")"
        constraint="$(jq -r '.constraint // "*"' <<< "$entry")"
        local entry_arch installed_v cmp_down=0
        entry_arch="$(jq -r '.arch // "all"' <<< "$entry")"
        installed_v="$(_deps_installed_version "$id" 2>/dev/null || true)"
        if [[ -n "$installed_v" && "$installed_v" != "$version" ]]; then
            semver_compare "$installed_v" "$version" || cmp_down=$?
            if (( cmp_down == 1 )) && (( allow_downgrade == 0 )); then
                rm -rf -- "$work" "$snap"
                release_lock
                error "Refusing to downgrade '$id' from $installed_v to $version without --allow-downgrade."
                return 1
            fi
        fi
        base="$(_repo_base_url_for "$repo" 2>/dev/null | head -n 1 | tr -d '\r\n')"
        [[ -n "$base" ]] || {
            rm -rf -- "$work"
            release_lock
            error "Repository base URL missing for '$repo'."
            return 1
        }
        name="$(_txn_safe_name "$name")"
        [[ -n "$name" && ${#name} -le 128 ]] || {
            rm -rf -- "$work"
            release_lock
            error "Unsafe package name for '$id'."
            return 1
        }
        for existing_name in "${TXN_NAMES[@]}"; do
            [[ "$existing_name" != "$name" ]] || {
                rm -rf -- "$work"
                release_lock
                error "Two packages in this transaction map to the same installation name '$name'."
                return 1
            }
        done
        pkg="$work/packages/$id.lpk"
        if ! _repo_fetch "${base%/}/$file" "$pkg"; then
            rm -rf -- "$work"
            release_lock
            error "Could not download '$id' from '$repo'."
            return 1
        fi
        got="$(sha256sum "$pkg" | awk '{print $1}')"
        [[ "$got" == "$hash" ]] || {
            rm -rf -- "$work"
            release_lock
            error "SHA-256 mismatch for '$id'."
            return 1
        }
        check_package_signature "$pkg" || {
            rm -rf -- "$work"
            release_lock
            error "Signature/trust check failed for '$id'; no packages were installed."
            return 1
        }

        if declare -F read_package_manifest >/dev/null 2>&1; then
            manifest_raw="$(read_package_manifest "$pkg" 2>/dev/null || true)"
        else
            local manifest_cap manifest_tmp
            manifest_cap="$(_ulpm_manifest_cap)"
            manifest_tmp="$(mktemp "${TMPDIR:-/tmp}/ulpm-manifest.XXXXXX")" || manifest_tmp=""
            if [[ -n "$manifest_tmp" ]] && ulpm_read_member_capped "$pkg" meta/manifest.json "$manifest_cap" "$manifest_tmp"; then
                manifest_raw="$(cat -- "$manifest_tmp")"
            elif [[ -n "$manifest_tmp" ]] && ulpm_read_member_capped "$pkg" lpk.json "$manifest_cap" "$manifest_tmp"; then
                manifest_raw="$(cat -- "$manifest_tmp")"
            else
                manifest_raw=""
            fi
            [[ -n "$manifest_tmp" ]] && rm -f -- "$manifest_tmp"
        fi
        if ! manifest_validate_json "$manifest_raw" >/dev/null; then
            rm -rf -- "$work" "$snap"
            release_lock
            error "Signed package '$id' has an invalid manifest."
            return 1
        fi
        local manifest_name manifest_arch entry_name entry_arch
        manifest_name="$(jq -r '.name // empty' <<< "$manifest_raw")"
        manifest_arch="$(jq -r '.arch // "all"' <<< "$manifest_raw")"
        entry_name="$(jq -r '.name // empty' <<< "$entry")"
        entry_arch="$(jq -r '.arch // empty' <<< "$entry")"
        if [[ -n "$entry_name" && "$manifest_name" != "$entry_name" ]]; then
            rm -rf -- "$work" "$snap"
            release_lock
            error "Signed package name '$manifest_name' does not match the resolved plan ('$entry_name') for '$id'."
            return 1
        fi
        if [[ -n "$entry_arch" && \
              "$(normalize_arch_name "$manifest_arch")" != "$(normalize_arch_name "$entry_arch")" ]]; then
            rm -rf -- "$work" "$snap"
            release_lock
            error "Signed package architecture '$manifest_arch' does not match the resolved plan ('$entry_arch') for '$id'."
            return 1
        fi
        manifest_id="$(jq -r '.id // empty' <<< "$manifest_raw" 2>/dev/null || true)"
        manifest_version="$(_ulpm_canonical_version "$(jq -r '.version // empty' <<< "$manifest_raw" 2>/dev/null || true)")"

        [[ "$manifest_id" == "$id" && "$manifest_version" == "$version" ]] || {
            rm -rf -- "$work"
            release_lock
            error "Signed package metadata does not match repository index for '$id'."
            return 1
        }
        local manifest_signer
        manifest_signer="$(package_publisher_fingerprint "$pkg" 2>/dev/null || true)"
        if ! _manage_assert_name_owner "$db" "$name" "$id" "$manifest_signer"; then
            rm -rf -- "$work" "$snap"
            release_lock
            return 1
        fi
        if [[ "$constraint" != "*" && -n "$constraint" ]] && \
           ! _deps_constraints_satisfied "$manifest_version" "${constraint//,/ }"; then
            rm -rf -- "$work"
            release_lock
            error "Signed package '$id' version $manifest_version does not satisfy the resolved constraint [$constraint]."
            return 1
        fi
        local manifest_signer
        manifest_signer="$(package_publisher_fingerprint "$pkg" 2>/dev/null || true)"
        if _ulpm_key_is_revoked "$manifest_signer"; then
            rm -rf -- "$work" "$snap"
            release_lock
            error "Refusing '$id': its publisher key is revoked (${manifest_signer:-unsigned})."
            return 1
        fi
        if _ulpm_package_is_revoked "$id" "$manifest_version" "$manifest_arch" "$manifest_signer"; then
            rm -rf -- "$work" "$snap"
            release_lock
            error "Refusing '$id' $manifest_version ($manifest_arch): this version is revoked."
            return 1
        fi
        TXN_IDS+=("$id")
        TXN_NAMES+=("$name")
        PKG_FILES+=("$pkg")
        PKG_REPOS+=("$repo")
        PKG_VERSIONS+=("$version")
        if [[ -e "$apps_dir/$name" ]]; then
            [[ -d "$apps_dir/$name" && ! -L "$apps_dir/$name" ]] || {
                rm -rf -- "$work"
                release_lock
                error "Unsafe existing package directory: $apps_dir/$name"
                return 1
            }
            cp -a -- "$apps_dir/$name" "$snap/apps/$name" || { rm -rf -- "$work" "$snap"; release_lock; return 1; }
            TXN_EXISTED+=(1)
        else
            TXN_EXISTED+=(0)
        fi

        # Backup icons safely (factorized size-matrix)
        local isize snap_subdir
        for isize in "256x256" "512x512"; do
            [[ "$isize" == "256x256" ]] && snap_subdir="icons" || snap_subdir="icons_512"
            local icon_target="$data_home/icons/hicolor/$isize/apps/$id.png"
            [[ ! -L "$icon_target" ]] || {
                rm -rf -- "$work"
                release_lock
                error "Refusing symlinked $isize icon for '$id'."
                return 1
            }
            if [[ -f "$icon_target" ]]; then
                cp -a -- "$icon_target" "$snap/$snap_subdir/$id.png" || {
                    rm -rf -- "$work" "$snap"
                    release_lock
                    error "Could not snapshot $isize icon for '$id'."
                    return 1
                }
            fi
        done

        local desktop_target="$data_home/applications/$id.desktop"
        [[ ! -L "$desktop_target" ]] || {
            rm -rf -- "$work"
            release_lock
            error "Refusing symlinked desktop launcher for '$id'."
            return 1
        }
        if [[ -f "$desktop_target" ]]; then
            cp -a -- "$desktop_target" "$snap/desktop/$id.desktop" || {
                rm -rf -- "$work" "$snap"
                release_lock
                error "Could not snapshot launcher for '$id'."
                return 1
            }
        fi

        local consent_target
        consent_target="$(_ulpm_consents_dir)/$id.json"
        [[ ! -L "$consent_target" ]] || {
            rm -rf -- "$work" "$snap"
            release_lock
            error "Refusing symlinked consent record for '$id'."
            return 1
        }
        if [[ -f "$consent_target" ]]; then
            cp -a -- "$consent_target" "$snap/consents/$id.json" || {
                rm -rf -- "$work" "$snap"
                release_lock
                error "Could not snapshot consent record for '$id'."
                return 1
            }
        fi
    done

    # Durable WAL Manifest initialization
    local wal_meta
    wal_meta="$(jq -cn --argjson db "$db_existed" --argjson hist "$history_existed" \
        --arg txn "$txn_uuid" '{format:1, txn_id:$txn, created:(now|floor), db_existed:$db, history_existed:$hist, items:[]}')" || {
        rm -rf -- "$work" "$snap"
        release_lock
        return 1
    }
    local i
    for ((i=0; i<${#TXN_IDS[@]}; i++)); do
        wal_meta="$(jq --arg id "${TXN_IDS[$i]}" --arg name "${TXN_NAMES[$i]}" --argjson ex "${TXN_EXISTED[$i]}" \
            '.items += [{id: $id, name: $name, existed: $ex}]' <<< "$wal_meta")"
    done
    if ! durable_write "$snap/meta.json" "$wal_meta" 600; then
        rm -rf -- "$work" "$snap"
        release_lock
        error 'Could not write durable transaction metadata.'
        return 1
    fi
    if ! _txn_validate_meta "$snap"; then
        rm -rf -- "$work" "$snap"
        release_lock
        error 'Transaction snapshot metadata failed validation before commit.'
        return 1
    fi
    if ! _txn_sync_snapshot "$snap"; then
        rm -rf -- "$work" "$snap"
        release_lock
        error 'Could not make the transaction snapshot durable before journaling.'
        return 1
    fi
    if ! durable_write "$wal_file" "$snap" 600; then
        rm -rf -- "$work" "$snap"
        release_lock
        error 'Could not write durable transaction journal.'
        return 1
    fi

    local txn_committed=0

    # Setup signal traps to trigger LIFO rollback cleanly
    # shellcheck disable=SC2329
    _txn_handler() {
        local sig="${1:-UNKNOWN}"
        trap - INT TERM HUP EXIT
        if (( txn_committed == 0 )) && [[ -n "${snap:-}" && -d "$snap" ]]; then
            error "Transaction interrupted by $sig; executing LIFO rollback..."
            if _txn_rollback "$snap" "$apps_dir" "$db" "$history" "$data_home"; then
                if rm -f -- "$wal_file" && sync_dir "$wal_dir"; then
                    rm -rf -- "$snap"
                    sync_dir "$snap_root" 2>/dev/null || true
                else
                    warn "Rollback verified but journal cleanup was not durable; snapshot retained at: $snap"
                fi
            else
                error "CRITICAL: Rollback failed after $sig; journal and snapshot retained at: $wal_file / $snap"
            fi
        fi
        rm -rf -- "${work:-}" 2>/dev/null || true
        release_lock
        case "$sig" in
            INT)  exit 130 ;;
            TERM) exit 143 ;;
            HUP)  exit 129 ;;
            *)    exit 1 ;;
        esac
    }
    trap '_txn_handler INT' INT
    trap '_txn_handler TERM' TERM
    trap '_txn_handler HUP' HUP

    local idx=0 rc=0
    local -a commit_args=()
    (( allow_downgrade )) && commit_args+=(--allow-downgrade)
    for id in "${TXN_IDS[@]}"; do
        repo="${PKG_REPOS[$idx]}"
        pkg="${PKG_FILES[$idx]}"
        version="${PKG_VERSIONS[$idx]}"
        info "Committing $id ($version) from '$repo'..."
        if INSTALL_ORIGIN="repo:$repo/$id" ULPM_TRANSACTION_ACTIVE=1 cmd_install "${commit_args[@]}" "$pkg"; then
            :
        else
            rc=$?
            break
        fi
        idx=$((idx + 1))
    done

    if (( rc != 0 )); then
        error "Transaction failed while installing '$id'; performing LIFO rollback..."
        if _txn_rollback "$snap" "$apps_dir" "$db" "$history" "$data_home"; then
            error 'Transaction rolled back and verified; system state restored.'
            if rm -f -- "$wal_file" && sync_dir "$wal_dir"; then
                rm -rf -- "$snap"
                sync_dir "$snap_root" 2>/dev/null || true
            else
                warn "Rollback verified but journal cleanup was not durable; snapshot retained at: $snap"
            fi
        else
            error "CRITICAL: Rollback failed. Journal and snapshot retained at: $wal_file / $snap"
        fi
        rm -rf -- "$work"
        txn_committed=1
        trap - INT TERM HUP
        release_lock
        return "$rc"
    fi

    # Commit phase: make the installed state durable before retiring the journal.
    if ! sync_dir "$apps_dir" || ! sync_dir "$(dirname -- "$db")"; then
        error "Commit could not be made durable; journal and snapshot retained at: $wal_file / $snap"
        txn_committed=1
        trap - INT TERM HUP
        release_lock
        return 1
    fi
    if ! rm -f -- "$wal_file"; then
        error "Could not remove the committed transaction journal: $wal_file"
        txn_committed=1
        trap - INT TERM HUP
        release_lock
        return 1
    fi
    if ! sync_dir "$wal_dir"; then
        error "Journal removal could not be made durable; snapshot retained at: $snap"
        txn_committed=1
        trap - INT TERM HUP
        release_lock
        return 1
    fi
    rm -rf -- "$snap"
    sync_dir "$snap_root" 2>/dev/null || warn "Snapshot removal could not be made durable."
    rm -rf -- "$work"

    txn_committed=1
    trap - INT TERM HUP
    release_lock
    info "Transaction committed successfully: ${#TXN_IDS[@]} package(s) installed."
    return 0
}
