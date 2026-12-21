#!/usr/bin/env bash
# ==============================================================================
# lib/deps.sh - ULPM Dependency Resolution & Transaction Planning Engine
# ULPM v6.0.0 Architecture Engine (v5.3 Deterministic DAG & SemVer Resolution)
# ==============================================================================

_deps_split_spec() {
    local spec="${1:-}"
    local op="=" wanted="$spec"
    if [[ "$spec" =~ ^([>=<]+)(.*)$ ]]; then
        op="${BASH_REMATCH[1]}"
        wanted="${BASH_REMATCH[2]}"
        [[ "$op" == "==" ]] && op="="
    fi
    printf '%s\t%s\n' "$op" "$wanted"
}

_deps_compare() {
    local have="${1:-0}" op="${2:-=}" want="${3:-0}"
    [[ -n "$want" ]] || return 0

    if declare -F version_matches_constraint >/dev/null 2>&1; then
        version_matches_constraint "$have" "${op}${want}"
        return $?
    fi

    if command -v dpkg >/dev/null 2>&1; then
        case "$op" in
            '='|'==') dpkg --compare-versions "$have" eq "$want" ;;
            '>=')     dpkg --compare-versions "$have" ge "$want" ;;
            '<=')     dpkg --compare-versions "$have" le "$want" ;;
            '>')      dpkg --compare-versions "$have" gt "$want" ;;
            '<')      dpkg --compare-versions "$have" lt "$want" ;;
            *)        return 2 ;;
        esac
    else
        local cmp=0
        if declare -F semver_compare >/dev/null 2>&1; then
            semver_compare "$have" "$want" || cmp=$?
        else
            [[ "$have" == "$want" ]] && cmp=0 || cmp=2
        fi
        case "$op" in
            '='|'==') (( cmp == 0 )) ;;
            '>=')     (( cmp == 0 || cmp == 1 )) ;;
            '<=')     (( cmp == 0 || cmp == 2 )) ;;
            '>')      (( cmp == 1 )) ;;
            '<')      (( cmp == 2 )) ;;
            *)        return 2 ;;
        esac
    fi
}

_deps_installed_version() {
    local id="$1" db="${ULPM_DB:-${ULPM_DATA_HOME:-$HOME/.local/share/ulpm}/installed.db}"
    [[ -f "$db" && ! -L "$db" ]] || return 1
    awk -F'|' -v id="$id" '$1 == id { print $3; found=1; exit } END { if (!found) exit 1 }' "$db"
}

_deps_parse_requirement() {
    local req="$1" dep_id="$1" spec=''
    if [[ "$req" =~ ^([A-Za-z0-9_][A-Za-z0-9._-]*)(\(?(>=|<=|==|=|>|<)([A-Za-z0-9.+_~-]+)\)?)$ ]]; then
        dep_id="${BASH_REMATCH[1]}"
        spec="${BASH_REMATCH[3]}${BASH_REMATCH[4]}"
    fi
    [[ "$dep_id" != *..* && "$dep_id" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]] || return 2
    printf '%s\t%s\n' "$dep_id" "$spec"
}

_deps_normalize_item() {
    local item="$1"
    local id="" spec=""
    if [[ "$item" == '"'* ]]; then
        local raw parsed
        raw="$(jq -r '.' <<< "$item")"
        parsed="$(_deps_parse_requirement "$raw")" || return 1
        id="${parsed%%$'\t'*}"
        spec="${parsed#*$'\t'}"
    else
        id="$(jq -r '.id // empty' <<< "$item")"
        spec="$(jq -r '.version // empty' <<< "$item")"
        [[ "$id" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ && "$id" != *..* ]] || return 1
        if [[ "$spec" =~ ^(>=|<=|==|=|>|<)(.+)$ ]]; then
            spec="${BASH_REMATCH[1]}${BASH_REMATCH[2]}"
        elif [[ -n "$spec" ]]; then
            spec="=$spec"
        fi
    fi
    printf '%s\t%s\n' "$id" "$spec"
}

_deps_check_manifest() {
    local manifest="$1" dependencies count i item id spec installed missing=0
    jq -e 'type == "object" and ((.dependencies // []) | type == "array")' "$manifest" >/dev/null 2>&1 || {
        error 'Manifest has an invalid dependencies field.'
        return 2
    }
    dependencies="$(jq -c '.dependencies // []' "$manifest")" || return 2
    count="$(jq 'length' <<< "$dependencies")"

    for ((i=0; i<count; i++)); do
        item="$(jq -c ".[$i]" <<< "$dependencies")"
        local norm
        norm="$(_deps_normalize_item "$item")" || {
            error "Invalid dependency declaration: $item"
            missing=$((missing + 1))
            continue
        }
        id="${norm%%$'\t'*}"
        spec="${norm#*$'\t'}"

        installed="$(_deps_installed_version "$id" 2>/dev/null || true)"
        if [[ -z "$installed" ]]; then
            error "Missing dependency: $id${spec:+ ($spec)}"
            missing=$((missing + 1))
            continue
        fi

        if [[ -n "$spec" ]]; then
            local split op wanted
            split="$(_deps_split_spec "$spec")"
            op="${split%%$'\t'*}"
            wanted="${split#*$'\t'}"
            if ! _deps_compare "$installed" "$op" "$wanted"; then
                error "Dependency version mismatch: $id (installed=$installed, required=$spec)"
                missing=$((missing + 1))
            fi
        fi
    done

    (( missing == 0 )) || return 1
    info 'All declared dependencies are installed and version-compatible.'
}

cmd_deps() {
    local action="${1:-}" target="${2:-}" manifest='' tmp=''
    case "$action" in
        check)
            [[ -n "$target" ]] || {
                error 'Usage: ulpm deps check <manifest.json|installed-app-id>'
                return 2
            }
            if [[ -f "$target" ]]; then
                manifest="$target"
            else
                local found=""
                if declare -F _manage_resolve_installed_lpk >/dev/null 2>&1; then
                    found="$(_manage_resolve_installed_lpk "$target" 2>/dev/null || true)"
                fi

                # Fallback v5.3 direct scan
                if [[ -z "$found" || ! -f "$found" ]]; then
                    local app_dir="${ULPM_APPS_DIR:-${ULPM_DATA_HOME:-$HOME/.local/share/ulpm}/apps}"
                    local db="${ULPM_DB:-${ULPM_DATA_HOME:-$HOME/.local/share/ulpm}/installed.db}"
                    if [[ -f "$db" ]]; then
                        local entry_id entry_name rest candidate
                        while IFS='|' read -r entry_id entry_name rest; do
                            if [[ "$entry_id" == "$target" || "$entry_name" == "$target" ]]; then
                                for candidate in "$app_dir/$entry_name/$entry_name.lpk" "$app_dir/$entry_name.lpk"; do
                                    [[ -f "$candidate" ]] && { found="$candidate"; break; }
                                done
                                break
                            fi
                        done < "$db"
                    fi
                fi

                [[ -n "$found" && -f "$found" ]] || {
                    error "No manifest or installed package found for '$target'."
                    return 1
                }

                check_dependencies unsquashfs jq || return 1
                manifest="$(mktemp "${ULPM_CACHE_HOME:-${XDG_CACHE_HOME:-$HOME/.cache}/ulpm}/deps-manifest.XXXXXX.json")" || return 1
                tmp="$manifest"

                local m_content=""
                if declare -F read_package_manifest >/dev/null 2>&1; then
                    m_content="$(read_package_manifest "$found" 2>/dev/null || true)"
                fi
                if [[ -z "$m_content" ]]; then
                    m_content="$(unsquashfs -cat "$found" meta/manifest.json 2>/dev/null || unsquashfs -cat "$found" lpk.json 2>/dev/null || true)"
                fi

                if [[ -z "$m_content" ]]; then
                    rm -f -- "$manifest"
                    error 'Could not read installed package manifest.'
                    return 1
                fi
                printf '%s' "$m_content" > "$manifest"
            fi

            local rc=0
            _deps_check_manifest "$manifest" || rc=$?
            [[ -n "$tmp" && -f "$tmp" ]] && rm -f -- "$tmp"
            return "$rc"
            ;;
        resolve)
            [[ -n "$target" ]] || {
                error 'Usage: ulpm deps resolve <app-id>'
                return 2
            }
            _deps_resolve_repo_plan "$target"
            ;;
        *)
            error 'Usage: ulpm deps <check|resolve> <manifest.json|app-id>'
            return 2
            ;;
    esac
}

_deps_join_constraints() {
    local raw="${1:-}"
    raw="${raw# }"; raw="${raw% }"
    if [[ -z "$raw" ]]; then
        printf '*\n'
    else
        printf '%s\n' "${raw// /,}"
    fi
}

_deps_constraints_satisfied() {
    local version="$1" constraints="${2:-}" c split op want
    for c in $constraints; do
        [[ -n "$c" ]] || continue
        split="$(_deps_split_spec "$c")"
        op="${split%%$'\t'*}"
        want="${split#*$'\t'}"
        _deps_compare "$version" "$op" "$want" || return 1
    done
    return 0
}

_deps_add_constraint() {
    local -n _cons_add_ref="$1"
    local id="$2" spec="${3:-}" cur
    [[ -n "$spec" ]] || return 0
    cur="${_cons_add_ref[$id]:-}"
    # shellcheck disable=SC2004
    case " $cur " in
        *" $spec "*) ;;
        *) _cons_add_ref[$id]="$cur $spec" ;;
    esac
}

_deps_repo_indexes() {
    local root="$1" preferred="${2:-}" f repo
    shopt -s nullglob
    local -a files=("$root"/*/index.json)
    shopt -u nullglob
    for f in "${files[@]}"; do
        repo="$(basename "$(dirname "$f")")"
        [[ -n "$preferred" && "$repo" != "$preferred" ]] && continue
        printf '%s\t%s\n' "$repo" "$f"
    done | sort -t$'\t' -k1,1
}

# Print "<repo>\t<index row>" for the newest version that satisfies every
# accumulated constraint.
_deps_select_candidate() {
    local id="$1" constraints="${2:-}" preferred="${3:-}" root="$4"
    local repo f cfg key rows row version file hash best='' best_version='' best_repo=''
    local raw_arch host_arch config_root
    raw_arch="$(detect_arch)"
    host_arch="$(normalize_arch_name "$raw_arch")"
    config_root="${ULPM_CONFIG_HOME:-${XDG_CONFIG_HOME:-$HOME/.config}/ulpm}"

    while IFS=$'\t' read -r repo f; do
        [[ -n "$f" ]] || continue
        cfg="$config_root/repos/$repo.json"
        key="$config_root/repos/$repo.pub"
        [[ -f "$cfg" && -f "$key" ]] || continue
        [[ "$(jq -r 'if has("enabled") then .enabled else true end' "$cfg" 2>/dev/null)" == true ]] || continue
        if declare -F _repo_verify_index >/dev/null 2>&1; then
            _repo_verify_index "$repo" "$f" "$(dirname "$f")/index.json.sig" "$key" >/dev/null 2>&1 || continue
        fi

        rows="$(jq -c --arg id "$id" --arg arch "$host_arch" '
            .packages[] | select(
                .id == $id and (
                    .arch == $arch or
                    .arch == "all" or
                    .arch == "any" or
                    ($arch == "amd64" and (.arch == "x86_64" or .arch == "x86-64")) or
                    ($arch == "arm64" and (.arch == "aarch64" or .arch == "arm-64")) or
                    ($arch == "armhf" and (.arch == "armv7l" or .arch == "armv7"))
                )
            )
        ' "$f" 2>/dev/null || true)"

        while IFS= read -r row; do
            [[ -n "$row" ]] || continue
            version="$(jq -r '.version // empty' <<< "$row")"
            file="$(jq -r '.file // empty' <<< "$row")"
            hash="$(jq -r '.sha256 // empty' <<< "$row")"
            [[ -n "$version" && -n "$file" && -n "$hash" ]] || continue
            _deps_constraints_satisfied "$version" "$constraints" || continue
            if [[ -z "$best" ]] || _deps_compare "$version" '>' "$best_version"; then
                best="$row"
                best_version="$version"
                best_repo="$repo"
            fi
        done <<< "$rows"
    done < <(_deps_repo_indexes "$root" "$preferred")

    if [[ -z "$best" ]]; then
        local pref_msg=""
        [[ -n "$preferred" ]] && pref_msg=" (repository '$preferred' only)"
        error "No compatible version of '$id' satisfies constraints [$(_deps_join_constraints "$constraints")]${pref_msg}."
        return 1
    fi
    printf '%s\t%s\n' "$best_repo" "$best"
}

_deps_resolve_node() {
    local id="$1" spec="$2" preferred="$3" force="${4:-0}" root="$5"
    local -n _cons_node="$6" _sel_node="$7" _sat_node="$8" _stack_node="$9"
    local constraints installed selected_row selected_version repo row dep_entries dep norm dep_id dep_spec

    _deps_add_constraint _cons_node "$id" "$spec"
    constraints="${_cons_node[$id]:-}"

    if [[ -n "${_stack_node[$id]:-}" ]]; then
        error "Dependency cycle detected at '$id'."
        return 1
    fi

    if [[ -n "${_sel_node[$id]:-}" ]]; then
        selected_row="${_sel_node[$id]}"
        selected_version="$(jq -r '.version' <<< "$selected_row")"
        if _deps_constraints_satisfied "$selected_version" "$constraints"; then
            return 0
        fi
        row="$(_deps_select_candidate "$id" "$constraints" "$preferred" "$root")" || return 1
        repo="${row%%$'\t'*}"
        row="${row#*$'\t'}"
        # shellcheck disable=SC2004
        _sel_node[$id]="$(jq -c --arg repo "$repo" '. + {repo:$repo}' <<< "$row")"
    else
        installed="$(_deps_installed_version "$id" 2>/dev/null || true)"
        if [[ -n "${_sat_node[$id]:-}" ]]; then
            if _deps_constraints_satisfied "${_sat_node[$id]}" "$constraints"; then
                return 0
            fi
            # shellcheck disable=SC2004
            _sat_node[$id]=""
        fi
        if [[ -n "$installed" && "$force" != 1 ]] && \
           _deps_constraints_satisfied "$installed" "$constraints"; then
            # shellcheck disable=SC2004
            _sat_node[$id]="$installed"
            return 0
        fi
        row="$(_deps_select_candidate "$id" "$constraints" "$preferred" "$root")" || return 1
        repo="${row%%$'\t'*}"
        row="${row#*$'\t'}"
        # shellcheck disable=SC2004
        _sel_node[$id]="$(jq -c --arg repo "$repo" '. + {repo:$repo}' <<< "$row")"
    fi

    selected_row="${_sel_node[$id]}"
    # shellcheck disable=SC2004
    _stack_node[$id]=1
    dep_entries="$(jq -c '.dependencies[]? | select(. != null)' <<< "$selected_row" 2>/dev/null || true)"
    if [[ -n "$dep_entries" ]]; then
        while IFS= read -r dep; do
            [[ -n "$dep" ]] || continue
            norm="$(_deps_normalize_item "$dep")" || {
                error "Invalid dependency metadata for '$id'."
                return 1
            }
            dep_id="${norm%%$'\t'*}"
            dep_spec="${norm#*$'\t'}"
            _deps_resolve_node "$dep_id" "$dep_spec" "$preferred" 0 "$root" \
                "$6" "$7" "$8" "$9" || return 1
        done <<< "$dep_entries"
    fi
    # shellcheck disable=SC2004
    _stack_node[$id]=""
    return 0
}

_deps_emit_order() {
    local id="$1"
    local -n _sel_emit="$2" _done_emit="$3" _stack_emit="$4" _order_emit="$5"
    [[ -n "${_done_emit[$id]:-}" ]] && return 0
    if [[ -n "${_stack_emit[$id]:-}" ]]; then
        error "Dependency cycle detected while ordering '$id'."
        return 1
    fi
    # shellcheck disable=SC2004
    _stack_emit[$id]=1
    local row="${_sel_emit[$id]:-}" dep deps norm
    if [[ -n "$row" ]]; then
        deps="$(jq -c '.dependencies[]? | select(. != null)' <<< "$row" 2>/dev/null || true)"
        while IFS= read -r dep; do
            [[ -n "$dep" ]] || continue
            norm="$(_deps_normalize_item "$dep")" || {
                error "Invalid dependency metadata while ordering '$id'."
                return 1
            }
            dep="${norm%%$'\t'*}"
            [[ -n "${_sel_emit[$dep]:-}" ]] || continue
            _deps_emit_order "$dep" "$2" "$3" "$4" "$5" || return 1
        done <<< "$deps"
    fi
    # shellcheck disable=SC2004
    _stack_emit[$id]=""
    # shellcheck disable=SC2004
    _done_emit[$id]=1
    [[ -n "$row" ]] && _order_emit+=("$row")
    return 0
}

# Resolve roots into an immutable JSON plan (dependencies first).
# Usage: _deps_resolve_plan [--upgrade-roots] [--repo <name>] <root>...
_deps_resolve_plan() {
    local upgrade_roots=0 preferred=''
    while (( $# )); do
        case "$1" in
            --upgrade-roots) upgrade_roots=1; shift ;;
            --repo)
                [[ -n "${2:-}" ]] || { error '--repo requires a repository name.'; return 2; }
                preferred="$2"; shift 2
                ;;
            --) shift; break ;;
            *) break ;;
        esac
    done
    (( $# > 0 )) || { error 'No root package to resolve.'; return 2; }

    local root="${ULPM_CACHE_HOME:-${XDG_CACHE_HOME:-$HOME/.cache}/ulpm}/repos"
    local -a roots=("$@")
    # shellcheck disable=SC2034
    local -A cons=() sel=() sat=() stack=()
    local i root_id pref installed candidate cand_version force
    for i in "${!roots[@]}"; do
        root_id="${roots[$i]}"
        pref="$preferred"
        if [[ -z "$pref" ]]; then
            candidate="$(_deps_select_candidate "$root_id" '' '' "$root" 2>/dev/null || true)"
            [[ -n "$candidate" ]] && pref="${candidate%%$'\t'*}"
        fi
        force=0
        if (( upgrade_roots )); then
            installed="$(_deps_installed_version "$root_id" 2>/dev/null || true)"
            if [[ -n "$installed" ]]; then
                candidate="$(_deps_select_candidate "$root_id" '' "$pref" "$root")" || return 1
                cand_version="$(jq -r '.version' <<< "${candidate#*$'\t'}")"
                _deps_compare "$cand_version" '>' "$installed" && force=1
            fi
        fi
        _deps_resolve_node "$root_id" '' "$pref" "$force" "$root" cons sel sat stack || return 1
    done

    # shellcheck disable=SC2034
    local -A emitted=() order_stack=()
    local -a ordered=()
    for root_id in "${roots[@]}"; do
        _deps_emit_order "$root_id" sel emitted order_stack ordered || return 1
    done

    local row id constraint
    for row in "${ordered[@]}"; do
        id="$(jq -r '.id' <<< "$row")"
        constraint="$(_deps_join_constraints "${cons[$id]:-}")"
        jq -c --arg constraint "$constraint" \
            '. + {constraint:$constraint}
             | {id,name,version,arch,repo,file,sha256,constraint,
                type:(.type // "app"), dependencies:(.dependencies // []),
                runtime:(.runtime // null), runtime_abi:(.runtime_abi // null)}' <<< "$row"
    done
}

_deps_resolve_repo_plan() {
    local target="$1" plan line id version arch repo constraint
    check_dependencies jq || return 1
    [[ -d "${ULPM_CACHE_HOME:-${XDG_CACHE_HOME:-$HOME/.cache}/ulpm}/repos" ]] || {
        error "No repository indexes cached; run 'ulpm repo update' first."
        return 1
    }
    plan="$(_deps_resolve_plan "$target")" || return 1
    printf 'Dependency installation plan (dependencies first):\n'
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        id="$(jq -r '.id' <<< "$line")"
        version="$(jq -r '.version' <<< "$line")"
        arch="$(jq -r '.arch' <<< "$line")"
        repo="$(jq -r '.repo' <<< "$line")"
        constraint="$(jq -r '.constraint' <<< "$line")"
        printf '  %s %s (%s) from %s [%s]\n' "$id" "$version" "$arch" "$repo" "$constraint"
    done <<< "$plan"
}
