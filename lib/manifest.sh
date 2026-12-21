#!/usr/bin/env bash
# ==============================================================================
# lib/manifest.sh - Authoritative LPK manifest validation
# One schema for pack, inspect, index, install and run.
# ==============================================================================

_manifest_arch_known() {
    case "${1,,}" in
        x86_64|amd64|x86-64|x64|i386|i486|i586|i686|x86|\
        aarch64|arm64|arm-64|armv8|armv7|armv7l|armhf|arm32|\
        riscv64|ppc64le|s390x|loongarch64|mips64|mips|sparc64|\
        all|any|noarch|no-arch|universal)
            return 0
            ;;
    esac
    return 1
}

_manifest_dep_valid() {
    local item="${1:-}" id="" spec=""
    if [[ "$item" == '"'* ]]; then
        item="$(jq -r '.' <<< "$item" 2>/dev/null || true)"
        if [[ "$item" =~ ^([A-Za-z0-9_][A-Za-z0-9._-]*)(\(?(>=|<=|==|=|>|<)([A-Za-z0-9.+_~-]+)\)?)?$ ]]; then
            id="${BASH_REMATCH[1]}"
            spec="${BASH_REMATCH[2]:-}"
        else
            return 1
        fi
    else
        jq -e 'type == "object" and (keys - ["id","version"] | length) == 0' <<< "$item" >/dev/null 2>&1 || return 1
        id="$(jq -r '.id // empty' <<< "$item" 2>/dev/null || true)"
        spec="$(jq -r '.version // empty' <<< "$item" 2>/dev/null || true)"
        [[ -n "$id" ]] || return 1
        if [[ -n "$spec" ]]; then
            [[ "$spec" =~ ^(>=|<=|==|=|>|<)?[A-Za-z0-9.+_~-]+$ ]] || return 1
            [[ "$spec" =~ ^[A-Za-z0-9.+_~-]+$ ]] && spec="=$spec"
        fi
    fi
    [[ "$id" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ && "$id" != *..* ]] || return 1
    if [[ -n "$spec" && "$spec" != "=" ]]; then
        [[ "$spec" =~ ^(>=|<=|==|=|>|<)[A-Za-z0-9.+_~-]+$ ]] || return 1
    fi
    return 0
}

# Validate a manifest JSON document. On success prints the original document
# (the exact bytes that were validated) so callers can use it without re-reading.
manifest_validate_json() {
    local raw="${1:-}" max_version="${ULPM_FORMAT_VERSION:-5}" extra
    jq -e 'type == "object"' <<< "$raw" >/dev/null 2>&1 || {
        error "Invalid manifest: not a JSON object."
        return 1
    }

    extra="$(jq -r '
        keys - ["format_version","id","name","version","arch","exec","type","kind",
                "dependencies","runtime","runtime_abi","abi","shared","permissions",
                "compat_profile","description","chromium","network","launch","session","provenance"]
        | .[]' <<< "$raw" 2>/dev/null || true)"
    if [[ -n "$extra" ]]; then
        error "Invalid manifest: unknown field(s): $(tr '\n' ' ' <<< "$extra")"
        return 1
    fi

    jq -e --argjson max "$max_version" '
        def bad($msg): error($msg);
        def depth:
            if type == "object" or type == "array"
            then 1 + ([.[]? | depth] | max // 0)
            else 0 end;
        (if depth > 16 then bad("manifest nesting exceeds 16 levels") else . end)
        | . as $m |
        (if has("format_version") then
            (if (.format_version | type == "number" and floor == . and . >= 1 and . <= $max)
             then . else bad("format_version must be an integer between 1 and " + ($max|tostring)) end)
         else . end)
        | (if has("id") then (if (.id | type) == "string" then . else bad("id must be a string") end) else . end)
        | (if has("name") then (if (.name | type) == "string" then . else bad("name must be a string") end) else . end)
        | (if has("version") then (if (.version | type) == "string" then . else bad("version must be a string") end) else . end)
        | (if has("arch") then (if (.arch | type) == "string" then . else bad("arch must be a string") end) else . end)
        | (if has("exec") then (if (.exec | type) == "string" then . else bad("exec must be a string") end) else . end)
        | (if has("description") then (if (.description | type) == "string" then . else bad("description must be a string") end) else . end)
        | (if has("runtime") then (if (.runtime == null or (.runtime | type) == "string") then . else bad("runtime must be a string or null") end) else . end)
        | (if has("runtime_abi") then (if (.runtime_abi == null or (.runtime_abi | type) == "string") then . else bad("runtime_abi must be a string or null") end) else . end)
        | (if has("abi") then (if (.abi == null or (.abi | type) == "string") then . else bad("abi must be a string or null") end) else . end)
        | (if has("compat_profile") then (if (.compat_profile == null or (.compat_profile | type) == "string") then . else bad("compat_profile must be a string or null") end) else . end)
        | (if has("shared") then (if (.shared | type) == "boolean" then . else bad("shared must be a boolean") end) else . end)
        | (if has("chromium") then (if (.chromium | type) == "boolean" then . else bad("chromium must be a boolean") end) else . end)
        | (if has("network") then (if (.network | type) == "boolean" then . else bad("network must be a boolean") end) else . end)
        | (if has("type") then (if (.type | type) == "string" then . else bad("type must be a string") end) else . end)
        | (if has("kind") then (if (.kind | type) == "string" then . else bad("kind must be a string") end) else . end)
        | (if has("dependencies") then (if (.dependencies | type) == "array" then . else bad("dependencies must be an array") end) else . end)
        | (if has("permissions") then (if (.permissions | type) == "object" then . else bad("permissions must be an object") end) else . end)
        | (if has("launch") then
            (if (.launch | type) == "object" then
                ((.launch | keys) - ["mode","session_cmd"]) as $x
                | if ($x|length) > 0 then bad("launch: unknown field(s): " + ($x|join(", "))) else . end
             else bad("launch must be an object") end)
           else . end)
        | (if has("session") then
            (if (.session | type) == "object" then
                ((.session | keys) - ["mode"]) as $x
                | if ($x|length) > 0 then bad("session: unknown field(s): " + ($x|join(", "))) else . end
             else bad("session must be an object") end)
           else . end)
        | (if has("provenance") then
            (if (.provenance | type) == "object" then
                ((.provenance | keys) - ["converter","source","upstream_sha256","generated","debian_dependencies","maintainer_scripts","debian_packages","host_packages"]) as $x
                | if ($x|length) > 0 then bad("provenance: unknown field(s): " + ($x|join(", "))) else . end
             else bad("provenance must be an object") end)
           else . end)
    ' <<< "$raw" >/dev/null 2>&1 || {
        error "Invalid manifest: a field has the wrong type or value."
        return 1
    }

    local id name version arch exec type kind runtime runtime_abi abi profile mode
    id="$(jq -r '.id // empty' <<< "$raw")"
    name="$(jq -r '.name // empty' <<< "$raw")"
    version="$(jq -r '.version // empty' <<< "$raw")"
    arch="$(jq -r '.arch // empty' <<< "$raw")"
    exec="$(jq -r '.exec // empty' <<< "$raw")"
    type="$(jq -r '.type // empty' <<< "$raw")"
    kind="$(jq -r '.kind // empty' <<< "$raw")"
    runtime="$(jq -r '.runtime // empty' <<< "$raw")"
    runtime_abi="$(jq -r '.runtime_abi // empty' <<< "$raw")"
    abi="$(jq -r '.abi // empty' <<< "$raw")"
    profile="$(jq -r '.compat_profile // empty' <<< "$raw")"
    mode="$(jq -r '.launch.mode // .session.mode // empty' <<< "$raw")"

    if jq -e 'has("id")' <<< "$raw" >/dev/null 2>&1 && [[ -z "$id" ]]; then
        error "Invalid manifest: id is present but empty."
        return 1
    fi
    if jq -e 'has("name")' <<< "$raw" >/dev/null 2>&1 && [[ -z "$name" ]]; then
        error "Invalid manifest: name is present but empty."
        return 1
    fi
    if [[ -z "$id" && -z "$name" ]]; then
        error "Invalid manifest: at least one of id or name is required."
        return 1
    fi
    if [[ -n "$id" ]]; then
        if ! is_safe_app_id "$id" || [[ ${#id} -gt 128 ]]; then
            error "Invalid manifest: id must match ^[A-Za-z0-9_][A-Za-z0-9._-]*$ (max 128), without '..'."
            return 1
        fi
    fi
    if [[ -n "$name" ]]; then
        if ! is_safe_app_name "$name" || [[ ${#name} -gt 128 ]]; then
            error "Invalid manifest: name is empty or contains an unsafe character (max 128)."
            return 1
        fi
    fi
    if [[ -n "$version" ]]; then
        [[ "$version" =~ ^[A-Za-z0-9.+_:~-]+$ && ${#version} -le 128 ]] || {
            error "Invalid manifest: version must match [A-Za-z0-9.+_:~-]+ (max 128)."
            return 1
        }
    fi
    [[ ${#exec} -le 1024 ]] || { error "Invalid manifest: exec exceeds 1024 characters."; return 1; }
    local description
    description="$(jq -r '.description // empty' <<< "$raw")"
    [[ ${#description} -le 4096 ]] || { error "Invalid manifest: description exceeds 4096 characters."; return 1; }
    local dep_count
    dep_count="$(jq -r '.dependencies // [] | length' <<< "$raw")"
    (( dep_count <= 512 )) || { error "Invalid manifest: more than 512 dependencies."; return 1; }
    if [[ -n "$arch" ]]; then
        _manifest_arch_known "$arch" || {
            error "Invalid manifest: unknown architecture '$arch'."
            return 1
        }
    fi
    if [[ -n "$type" || -n "$kind" ]]; then
        local t="${type:-$kind}" k="${kind:-$type}"
        [[ "$t" == "$k" ]] || {
            error "Invalid manifest: type and kind disagree ('$type' vs '$kind')."
            return 1
        }
        case "$t" in
            app|rootfs|distro|os) ;;
            *) error "Invalid manifest: type/kind must be app, rootfs, distro or os (got '$t')."; return 1 ;;
        esac
    fi
    if [[ -n "$exec" ]]; then
        [[ "$exec" != *$'\n'* && "$exec" != *$'\r'* ]] || {
            error "Invalid manifest: exec contains a newline."
            return 1
        }
        if [[ "$exec" == /* ]]; then
            [[ "$type" =~ ^(rootfs|distro|os)$ || "$kind" =~ ^(rootfs|distro|os)$ ]] || {
                error "Invalid manifest: absolute exec is only allowed for rootfs packages."
                return 1
            }
            [[ "$exec" =~ ^(/[^/]+)+$ && "$exec" != *..* ]] || {
                error "Invalid manifest: absolute exec has empty or '..' segments."
                return 1
            }
        else
            [[ "$exec" =~ ^([^/]+/)*[^/]+$ && "$exec" != *..* ]] || {
                error "Invalid manifest: exec has empty or '..' segments."
                return 1
            }
        fi
    fi
    local dep
    while IFS= read -r dep; do
        [[ -n "$dep" ]] || continue
        [[ ${#dep} -le 1024 ]] || {
            error "Invalid manifest: dependency declaration exceeds 1024 characters."
            return 1
        }
        _manifest_dep_valid "$dep" || {
            error "Invalid manifest: malformed dependency declaration: $dep"
            return 1
        }
    done < <(jq -c '.dependencies[]?' <<< "$raw" 2>/dev/null || true)

    local component
    for component in "$runtime" "$runtime_abi" "$abi"; do
        [[ -z "$component" ]] || { [[ ${#component} -le 128 ]] && _ulpm_valid_runtime_component "$component"; } || {
            error "Invalid manifest: runtime/abi must be a single path component (got '$component')."
            return 1
        }
    done
    if [[ -n "$profile" ]]; then
        case "$profile" in
            desktop-compat|gaming) ;;
            *) error "Invalid manifest: unknown compat_profile '$profile'."; return 1 ;;
        esac
    fi
    if [[ -n "$mode" ]]; then
        case "$mode" in
            auto|xephyr|gamescope|weston|cage|app) ;;
            *) error "Invalid manifest: unknown launch/session mode '$mode'."; return 1 ;;
        esac
    fi
    if jq -e '(.launch | type) == "object" and (.launch | has("session_cmd"))' <<< "$raw" >/dev/null 2>&1; then
        jq -e '(.launch.session_cmd | type) == "string"
            or ((.launch.session_cmd | type) == "array"
                and all(.launch.session_cmd[]; type == "string"))' <<< "$raw" >/dev/null 2>&1 || {
            error "Invalid manifest: launch.session_cmd must be a string or an array of strings."
            return 1
        }
    fi

    if jq -e 'has("provenance")' <<< "$raw" >/dev/null 2>&1; then
        local converter prov_source prov_hash
        converter="$(jq -r '.provenance.converter // empty' <<< "$raw")"
        prov_source="$(jq -r '.provenance.source // empty' <<< "$raw")"
        prov_hash="$(jq -r '.provenance.upstream_sha256 // empty' <<< "$raw")"
        case "$converter" in
            deb-pack|appimage|pack) ;;
            *) error "Invalid manifest: unknown provenance converter '$converter'."; return 1 ;;
        esac
        [[ -n "$prov_source" && "$prov_source" != *$'\n'* && "$prov_source" != *$'\r'* ]] || {
            error "Invalid manifest: provenance.source must be a non-empty single-line string."
            return 1
        }
        [[ ${#prov_source} -le 2048 ]] || {
            error "Invalid manifest: provenance.source exceeds 2048 characters."
            return 1
        }
        [[ "$prov_hash" =~ ^[0-9a-f]{64}$ ]] || {
            error "Invalid manifest: provenance.upstream_sha256 must be 64 lowercase hex characters."
            return 1
        }
        (( $(jq '.provenance.debian_dependencies // [] | length' <<< "$raw") <= 512 )) || {
            error "Invalid manifest: more than 512 Debian dependencies recorded."
            return 1
        }
        (( $(jq '.provenance.maintainer_scripts // [] | length' <<< "$raw") <= 4 )) || {
            error "Invalid manifest: too many maintainer scripts recorded."
            return 1
        }
        (( $(jq '.provenance.debian_packages // [] | length' <<< "$raw") <= 512 )) || {
            error "Invalid manifest: too many recorded Debian packages."
            return 1
        }
        jq -e '
            all((.provenance.debian_packages // [])[];
                (keys - ["name","version","arch","sha256","size","role"] | length) == 0
                and (.name | type == "string" and length > 0)
                and (.version | type == "string" and length > 0)
                and (.arch | type == "string" and length > 0)
                and (.sha256 | type == "string" and test("^[0-9a-f]{64}$"))
                and ((.size // 0) | type == "number" and . >= 0)
                and ((.role // "dependency") | . == "primary" or . == "dependency"))
        ' <<< "$raw" >/dev/null 2>&1 || {
            error "Invalid manifest: malformed provenance.debian_packages entry."
            return 1
        }
        jq -e '
            all((.provenance.host_packages // [])[];
                (keys - ["name","version","arch"] | length) == 0
                and (.name | type == "string" and length > 0)
                and (.version | type == "string")
                and (.arch | type == "string"))
        ' <<< "$raw" >/dev/null 2>&1 || {
            error "Invalid manifest: malformed provenance.host_packages entry."
            return 1
        }
        local dep script
        while IFS= read -r dep; do
            [[ -z "$dep" ]] || [[ "$dep" != *$'\n'* && "$dep" != *$'\r'* ]] || {
                error "Invalid manifest: provenance.debian_dependencies entries must be single-line strings."
                return 1
            }
            [[ ${#dep} -le 512 ]] || {
                error "Invalid manifest: a recorded Debian dependency exceeds 512 characters."
                return 1
            }
        done < <(jq -r '.provenance.debian_dependencies[]?' <<< "$raw" 2>/dev/null || true)
        while IFS= read -r script; do
            [[ -z "$script" ]] && continue
            case "$script" in
                preinst|postinst|prerm|postrm) ;;
                *) error "Invalid manifest: unknown maintainer script '$script'."; return 1 ;;
            esac
        done < <(jq -r '.provenance.maintainer_scripts[]?' <<< "$raw" 2>/dev/null || true)
    fi

    if jq -e 'has("permissions")' <<< "$raw" >/dev/null 2>&1; then
        _ulpm_permissions_normalize "$raw" >/dev/null || {
            error "Invalid manifest: permissions are invalid (see the diagnostic above)."
            return 1
        }
    fi

    printf '%s\n' "$raw"
}

manifest_validate_file() {
    local file="${1:-}" raw
    [[ -n "$file" && -f "$file" && ! -L "$file" ]] || {
        error "Manifest file is missing or is a symlink: ${file:-<empty>}"
        return 1
    }
    raw="$(cat -- "$file")" || return 1
    manifest_validate_json "$raw"
}

manifest_provenance_summary() {
    local raw="${1:-}"
    jq -r '
        .provenance |
        "Converted package provenance: \(.converter) from \(.source) (upstream sha256 \(.upstream_sha256))",
        (if ((.maintainer_scripts // []) | length) > 0
         then "maintainer scripts present (NOT executed): " + ((.maintainer_scripts // []) | join(", "))
         else empty end),
        (if ((.debian_dependencies // []) | length) > 0
         then "Debian dependencies recorded (not translated): " + ((.debian_dependencies // []) | join(", "))
         else empty end)
    ' <<< "$raw" 2>/dev/null || true
}

# Compare a validated manifest with an immutable resolution-plan entry.
manifest_matches_plan_entry() {
    local manifest="${1:-}" entry="${2:-}"
    local m_id m_name m_version m_arch m_type m_runtime m_abi m_deps
    local e_id e_name e_version e_arch e_type e_runtime e_abi e_deps
    m_id="$(jq -r '.id // empty' <<< "$manifest")"
    m_name="$(jq -r '.name // empty' <<< "$manifest")"
    m_version="$(_ulpm_canonical_version "$(jq -r '.version // empty' <<< "$manifest")")"
    m_arch="$(normalize_arch_name "$(jq -r '.arch // "all"' <<< "$manifest")")"
    m_type="$(jq -r '.type // .kind // "app"' <<< "$manifest")"
    m_runtime="$(jq -r '.runtime // ""' <<< "$manifest")"
    m_abi="$(jq -r '.runtime_abi // "default"' <<< "$manifest")"
    m_deps="$(jq -S -c '.dependencies // [] | sort_by(tostring)' <<< "$manifest")"

    e_id="$(jq -r '.id // empty' <<< "$entry")"
    e_name="$(jq -r '.name // empty' <<< "$entry")"
    e_version="$(_ulpm_canonical_version "$(jq -r '.version // empty' <<< "$entry")")"
    e_arch="$(normalize_arch_name "$(jq -r '.arch // "all"' <<< "$entry")")"
    e_type="$(jq -r '.type // "app"' <<< "$entry")"
    e_runtime="$(jq -r '.runtime // ""' <<< "$entry")"
    e_abi="$(jq -r '.runtime_abi // "default"' <<< "$entry")"
    e_deps="$(jq -S -c '.dependencies // [] | sort_by(tostring)' <<< "$entry")"

    if [[ "$m_id" != "$e_id" ]]; then
        error "Manifest id '$m_id' does not match the resolved plan ('$e_id')."
        return 1
    fi
    if [[ "$m_name" != "$e_name" ]]; then
        error "Manifest name '$m_name' does not match the resolved plan ('$e_name')."
        return 1
    fi
    if [[ "$m_version" != "$e_version" ]]; then
        error "Manifest version '$m_version' does not match the resolved plan ('$e_version')."
        return 1
    fi
    if [[ "$m_arch" != "$e_arch" ]]; then
        error "Manifest architecture '$m_arch' does not match the resolved plan ('$e_arch')."
        return 1
    fi
    if [[ "$m_type" != "$e_type" ]]; then
        error "Manifest type '$m_type' does not match the resolved plan ('$e_type')."
        return 1
    fi
    if [[ "$m_runtime" != "$e_runtime" ]]; then
        error "Manifest runtime '$m_runtime' does not match the resolved plan ('$e_runtime')."
        return 1
    fi
    if [[ "$m_abi" != "$e_abi" ]]; then
        error "Manifest runtime_abi '$m_abi' does not match the resolved plan ('$e_abi')."
        return 1
    fi
    if [[ "$m_deps" != "$e_deps" ]]; then
        error "Manifest dependencies do not match the resolved plan."
        return 1
    fi
    return 0
}
