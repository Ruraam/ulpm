#!/usr/bin/env bash
# ==============================================================================
# lib/repo.sh - Signed repository indexes, mirrors and package distribution
# ULPM v6.0.0 Architecture Engine (v5.3 Hardened Verification & Pinned Signatures)
# ==============================================================================

_repo_name_ok()    { [[ "${1:-}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ && "${1:-}" != *..* ]]; }
_repo_root()       { printf '%s\n' "${ULPM_CONFIG_HOME:-${XDG_CONFIG_HOME:-$HOME/.config}/ulpm}/repos"; }
_repo_cache_root() { printf '%s\n' "${ULPM_CACHE_HOME:-${XDG_CACHE_HOME:-$HOME/.cache}/ulpm}/repos"; }
_repo_config()     { printf '%s/%s.json\n' "$(_repo_root)" "$1"; }
_repo_key()        { printf '%s/%s.pub\n' "$(_repo_root)" "$1"; }
_repo_cache()      { printf '%s/%s\n' "$(_repo_cache_root)" "$1"; }

# Download base is the signed index base_url when present, otherwise the
# repository URL pinned in local configuration. Never an unsigned cache file.
_repo_validate_base_url() {
    local name="${1:-}" base="${2:-}" cfg url scheme authority host cfg_scheme cfg_authority cfg_host
    cfg="$(_repo_config "$name")"
    url="$(jq -r '.url // empty' "$cfg" 2>/dev/null || true)"
    [[ -n "$base" && "$base" != *$'\n'* && "$base" != *$'\r'* ]] || return 1

    case "$url" in
        /*|./*|../*|file://*)
            case "$base" in
                /*|file://*) return 0 ;;
                *)
                    error "Repository '$name': remote base_url '$base' is not allowed for a local repository."
                    return 1
                    ;;
            esac
            ;;
    esac

    [[ "$base" =~ ^(https?)://([^/?#]+) ]] || {
        error "Repository '$name': base_url must be an absolute HTTPS URL (got '$base')."
        return 1
    }
    scheme="${BASH_REMATCH[1],,}"
    authority="${BASH_REMATCH[2]}"
    [[ "$authority" != *@* ]] || {
        error "Repository '$name': base_url must not contain userinfo."
        return 1
    }
    host="${authority%%:*}"
    host="${host%.}"; host="${host,,}"

    [[ "$url" =~ ^(https?)://([^/?#]+) ]] || return 1
    cfg_scheme="${BASH_REMATCH[1],,}"
    cfg_authority="${BASH_REMATCH[2]}"
    cfg_host="${cfg_authority%%:*}"
    cfg_host="${cfg_host%.}"; cfg_host="${cfg_host,,}"
    [[ "$host" == "$cfg_host" ]] || {
        error "Repository '$name': base_url host '$host' does not match repository host '$cfg_host'."
        return 1
    }
    if [[ "$scheme" == "http" ]]; then
        [[ "$cfg_scheme" == "http" && "$(jq -r '.allow_insecure_http // false' "$cfg" 2>/dev/null)" == true ]] || {
            error "Repository '$name': HTTP base_url requires an explicit per-repository --allow-http opt-in."
            return 1
        }
    fi
    return 0
}

_repo_base_url_for() {
    local name="${1:-}" index cfg signed
    index="$(_repo_cache "$name")/index.json"
    cfg="$(_repo_config "$name")"
    [[ -f "$index" ]] || return 1
    # Re-verify the cached generation; a cache file alone is not trusted.
    _repo_verify_index "$name" "$index" "$(_repo_cache "$name")/index.json.sig" "$(_repo_key "$name")" >/dev/null 2>&1 || return 1
    signed="$(jq -r '.base_url // empty' "$index" 2>/dev/null || true)"
    if [[ -n "$signed" ]]; then
        _repo_validate_base_url "$name" "$signed" || return 1
        _repo_base_url "$signed"
        return 0
    fi
    jq -r '.url // empty' "$cfg" 2>/dev/null || true
}

_repo_type_from_url() {
    local u="$1"
    case "$u" in
        https://*|http://*)   printf 'https\n' ;;
        file://*|/*|./*|../*) printf 'local\n' ;;
        *)                    printf 'unknown\n' ;;
    esac
}

repo_version_gt() {
    local a="$1" b="$2"
    if declare -F semver_compare >/dev/null 2>&1; then
        local cmp=0
        semver_compare "$a" "$b" || cmp=$?
        (( cmp == 1 ))
        return $?
    elif command -v dpkg >/dev/null 2>&1; then
        dpkg --compare-versions "$a" gt "$b" 2>/dev/null
        return $?
    fi
    [[ "$(printf '%s\n%s\n' "$a" "$b" | sort -V | tail -n 1)" == "$a" && "$a" != "$b" ]]
}

_repo_get_fingerprint() {
    local key_file="$1"
    if declare -F crypto_fingerprint >/dev/null 2>&1; then
        crypto_fingerprint "$key_file" 2>/dev/null || true
    else
        openssl pkey -pubin -in "$key_file" -outform DER 2>/dev/null | sha256sum | awk '{print $1}'
    fi
}

_repo_fetch() {
    local url="$1" dest="$2"
    case "$url" in
        https://*|http://*)
            if declare -F check_dependencies >/dev/null 2>&1; then
                check_dependencies curl || return 1
            elif ! command -v curl >/dev/null 2>&1; then
                error "curl is required for remote repositories."
                return 1
            fi
            curl -fsSL --connect-timeout 15 --max-time 180 --retry 2 "$url" -o "$dest" || return 1
            ;;
        file://*)
            local f
            f="$(normalize_target "$url" 2>/dev/null || printf '%s' "${url#file://}")" || return 1
            [[ -f "$f" ]] || return 1
            cp -- "$f" "$dest" || return 1
            ;;
        /*|./*|../*)
            [[ -f "$url" ]] || return 1
            cp -- "$url" "$dest" || return 1
            ;;
        *)
            error "Repository URL must be HTTPS or a local directory/file URL: $url"
            return 1
            ;;
    esac
}

_repo_base_url() {
    local base="$1"
    base="${base%/}"
    printf '%s\n' "$base"
}

repo_download_payload() {
    local base="$1" file="$2" dest="$3" expected_sha="${4:-}"
    local p_type
    p_type="$(_repo_type_from_url "$base")"

    case "$p_type" in
        local)
            local clean_path="${base#file://}"
            [[ -f "$clean_path/$file" ]] || return 1
            cp -f -- "$clean_path/$file" "$dest" || return 1
            ;;
        https)
            _repo_fetch "${base%/}/$file" "$dest" || return 1
            ;;
        *)
            return 1
            ;;
    esac

    if [[ -n "$expected_sha" ]]; then
        local got
        got="$(sha256sum "$dest" 2>/dev/null | awk '{print $1}')"
        if [[ "$got" != "$expected_sha" ]]; then
            rm -f -- "$dest"
            return 2
        fi
    fi
    return 0
}

_repo_iso_epoch() {
    local ts="${1:-}" epoch round
    [[ "$ts" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || return 1
    epoch="$(date -u -d "$ts" +%s 2>/dev/null)" || return 1
    round="$(date -u -d "@$epoch" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)" || return 1
    [[ "$round" == "$ts" ]] || return 1
    printf '%s\n' "$epoch"
}

_repo_max_index_age() {
    local days="${ULPM_INDEX_MAX_AGE_DAYS:-30}"
    [[ "$days" =~ ^[0-9]+$ ]] && (( days > 0 )) || days=30
    printf '%s\n' "$((days * 86400))"
}

_repo_max_validity() {
    local days="${ULPM_INDEX_MAX_VALIDITY_DAYS:-366}"
    [[ "$days" =~ ^[0-9]+$ ]] && (( days > 0 )) || days=366
    (( days > 3650 )) && days=3650
    printf '%s\n' "$((days * 86400))"
}

_repo_check_freshness() {
    local name="$1" index="$2" generated expires now gen_epoch exp_epoch max_age
    generated="$(jq -r '.generated // empty' "$index" 2>/dev/null || true)"
    [[ -n "$generated" ]] || {
        error "Repository '$name' index has no generated timestamp."
        return 1
    }
    gen_epoch="$(_repo_iso_epoch "$generated")" || {
        error "Repository '$name' index has an invalid generated timestamp: $generated"
        return 1
    }
    now="$(date +%s)"
    (( gen_epoch <= now + 300 )) || {
        error "Repository '$name' index is generated in the future ($generated)."
        return 1
    }
    expires="$(jq -r '.expires // empty' "$index" 2>/dev/null || true)"
    if [[ -n "$expires" ]]; then
        exp_epoch="$(_repo_iso_epoch "$expires")" || {
            error "Repository '$name' index has an invalid expiry timestamp: $expires"
            return 1
        }
        (( exp_epoch >= gen_epoch )) || {
            error "Repository '$name' index expires before it was generated."
            return 1
        }
        local max_validity
        max_validity="$(_repo_max_validity)"
        (( exp_epoch - gen_epoch <= max_validity )) || {
            error "Repository '$name' index validity window exceeds $((max_validity / 86400)) day(s)."
            return 1
        }
        (( now <= exp_epoch )) || {
            error "Repository '$name' index expired at $expires."
            return 1
        }
    else
        max_age="$(_repo_max_index_age)"
        (( now - gen_epoch <= max_age )) || {
            error "Repository '$name' index is older than $((max_age / 86400)) day(s) (generated $generated)."
            return 1
        }
    fi
}

_repo_check_sequence() {
    local name="$1" index="$2" adopt="${3:-0}" cfg seq stored_seq stored_hash current_hash
    cfg="$(_repo_config "$name")"
    seq="$(jq -r '.sequence // empty' "$index" 2>/dev/null || true)"
    current_hash="$(sha256sum "$index" | awk '{print $1}')"
    stored_seq="$(jq -r '.last_sequence // empty' "$cfg" 2>/dev/null || true)"
    stored_hash="$(jq -r '.last_index_sha256 // empty' "$cfg" 2>/dev/null || true)"

    if [[ -z "$seq" ]]; then
        if [[ "$adopt" == 1 && -z "$stored_seq" ]]; then
            warn "Adopting a legacy index without sequence for repository '$name' (explicit request)."
            return 0
        fi
        error "Repository '$name' index has no sequence number."
        error "Migration: run 'ulpm repo update $name --adopt-legacy-index' once, or re-add the repository."
        return 1
    fi
    [[ "$seq" =~ ^[0-9]+$ ]] || {
        error "Repository '$name' index has an invalid sequence: $seq"
        return 1
    }
    [[ -n "$stored_seq" ]] || return 0
    if (( seq < stored_seq )); then
        error "Repository '$name' index sequence $seq is older than the stored sequence $stored_seq (possible replay)."
        return 1
    fi
    if (( seq == stored_seq )) && [[ "$current_hash" != "$stored_hash" ]]; then
        error "Repository '$name' reuses sequence $seq with different content (possible replay)."
        return 1
    fi
    return 0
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

_repo_verify_index() {
    local name="$1" index="$2" sig="$3" pub="$4" adopt="${5:-0}"
    [[ -f "$index" && -s "$index" && -f "$sig" && -s "$sig" && -f "$pub" && -r "$pub" ]] || {
        error "Repository index, signature, or pinned key missing for '$name'."
        return 1
    }
    if declare -F _crypto_is_ed25519_key >/dev/null 2>&1; then
        _crypto_is_ed25519_key "$pub" public || {
            error "Invalid pinned repository key for '$name'."
            return 1
        }
    fi

    local pinned_key
    pinned_key="$(_repo_key "$name")"
    if [[ -f "$pinned_key" && "$pub" != "$pinned_key" ]]; then
        if ! cmp -s "$pub" "$pinned_key"; then
            error "Presented key does not match pinned key for repository '$name'."
            return 1
        fi
    fi

    local expected_fingerprint actual_fingerprint
    expected_fingerprint="$(jq -r '.key_fingerprint_sha256 // empty' "$(_repo_config "$name")" 2>/dev/null || true)"
    actual_fingerprint="$(_repo_get_fingerprint "$pub")"

    if [[ -n "$expected_fingerprint" ]]; then
        [[ -n "$actual_fingerprint" && "$actual_fingerprint" == "$expected_fingerprint" ]] || {
            error "Pinned repository key fingerprint mismatch for '$name'."
            return 1
        }
    fi

    openssl pkeyutl -verify -rawin -pubin -inkey "$pub" -sigfile "$sig" -in "$index" >/dev/null 2>&1 || {
        error "Repository index signature verification failed for '$name'."
        return 1
    }

    jq -e '
        type == "object" and
        .format == "ulpm-repository-v1" and
        (.generated | type == "string" and length > 0) and
        ((.sequence // null) == null or
            (((.sequence | type) == "number") and .sequence >= 0 and ((.sequence | floor) == .sequence))) and
        ((.expires // null) == null or (.expires | type == "string" and length > 0)) and
        ((.base_url // null) == null or (.base_url | type == "string" and length > 0)) and
        ((.revocations // {}) | type == "object") and
        ((.revocations.keys // []) | type == "array" and
            all(.[]; type == "string" and test("^[0-9a-f]{64}$"))) and
        ((.revocations.packages // []) | type == "array" and
            all(.[]; (.id | type == "string" and test("^[A-Za-z0-9_][A-Za-z0-9._-]*$") and (contains("..") | not))
                and (.version | type == "string" and length > 0)
                and ((.arch // "all") | type == "string"))) and
        (.packages | type == "array") and
        (([.packages[] | (.id + "|" + .arch)] | unique | length) == (.packages | length)) and
        all(.packages[];
            (.id | type == "string" and test("^[A-Za-z0-9_][A-Za-z0-9._-]*$") and (contains("..") | not)) and
            (.name | type == "string" and length > 0 and (length <= 256)) and
            (.version | type == "string" and length > 0 and (length <= 128)) and
            (.arch | type == "string" and test("^(x86_64|amd64|x86-64|x64|i386|i486|i586|i686|x86|aarch64|arm64|arm-64|armv8|armv7|armv7l|armhf|arm32|riscv64|ppc64le|s390x|loongarch64|mips64|mips|sparc64|all|any|noarch|no-arch|universal)$"; "i")) and
            (.file | type == "string" and test("^[A-Za-z0-9._+-]+\\.lpk$") and (contains("..") | not)) and
            (.sha256 | test("^[0-9a-f]{64}$")) and
            ((.type // "app") | type == "string" and test("^(app|rootfs|distro|os)$")) and
            ((.dependencies // []) | type == "array") and
            ((.runtime // null) | type == "string" or type == "null") and
            ((.runtime_abi // null) | type == "string" or type == "null") and
            ((.abi // null) | type == "string" or type == "null") and
            ((keys - ["id","name","version","arch","file","sha256","description","type","dependencies","runtime","runtime_abi","abi"]) | length == 0) and
            all((.dependencies // [])[];
                (type == "string" and test("^[A-Za-z0-9_][A-Za-z0-9._-]*(\\(?(>=|<=|==|=|>|<)[A-Za-z0-9.+_~-]+\\)?)?$") and (contains("..") | not)) or
                (type == "object" and
                    (keys - ["id","version"] | length == 0) and
                    (.id | type == "string" and test("^[A-Za-z0-9_][A-Za-z0-9._-]*$") and (contains("..") | not)) and
                    ((.version // "") | type == "string")
                )
            )
        )
    ' "$index" >/dev/null 2>&1 || {
        error "Repository index schema invalid for '$name'."
        return 1
    }

    _repo_check_freshness "$name" "$index" || return 1
    _repo_check_sequence "$name" "$index" "$adopt" || return 1
}

repo_build_and_sign_index() {
    local dir="${1:-}" priv="${2:-}"
    [[ -n "$dir" && -d "$dir" && -n "$priv" && -f "$priv" && -r "$priv" ]] || {
        error 'Usage: repo_build_and_sign_index <package-directory> <publisher-private-key>'
        return 2
    }

    if declare -F _crypto_is_ed25519_key >/dev/null 2>&1; then
        _crypto_is_ed25519_key "$priv" private || {
            error 'Index signing key must be an Ed25519 private key.'
            return 1
        }
    fi

    check_dependencies jq unsquashfs openssl sha256sum || return 1

    local out="$dir/index.json" tmp sig_tmp
    tmp="$(mktemp "$dir/.index.XXXXXX")" || return 1
    sig_tmp="$(mktemp "$dir/.index.sig.XXXXXX")" || { rm -f -- "$tmp"; return 1; }

    _cleanup_repo_index() {
        rm -f -- "$tmp" "$sig_tmp"
    }

    local packages='[]' pkg manifest id name version arch file hash desc deps \
        runtime runtime_abi abi
    shopt -s nullglob
    local lpk_files=("$dir"/*.lpk)
    shopt -u nullglob

    for pkg in "${lpk_files[@]}"; do
        [[ -f "$pkg" ]] || continue
        if declare -F read_package_manifest >/dev/null 2>&1; then
            manifest="$(read_package_manifest "$pkg" 2>/dev/null || true)"
        else
            manifest="$(unsquashfs -cat "$pkg" meta/manifest.json 2>/dev/null || unsquashfs -cat "$pkg" lpk.json 2>/dev/null || true)"
        fi
        if [[ -z "$manifest" ]]; then
            warn "Skipping unreadable LPK: $(basename "$pkg")"
            continue
        fi
        if ! manifest_validate_json "$manifest" >/dev/null; then
            warn "Skipping LPK with an invalid manifest: $(basename "$pkg")"
            continue
        fi
        if declare -F verify_package >/dev/null 2>&1; then
            if ! verify_package "$pkg" >/dev/null 2>&1; then
                warn "Skipping LPK without a valid, trusted signature: $(basename "$pkg")"
                continue
            fi
        fi

        id="$(jq -r '.id // empty' <<< "$manifest")"
        name="$(jq -r '.name // empty' <<< "$manifest")"
        version="$(jq -r '.version // "1.0.0"' <<< "$manifest")"
        arch="$(normalize_arch_name "$(jq -r '.arch // "all"' <<< "$manifest")")"
        desc="$(jq -r '.description // ""' <<< "$manifest")"
        deps="$(jq -c '.dependencies // []' <<< "$manifest")"
        runtime="$(jq -r '.runtime // ""' <<< "$manifest")"
        runtime_abi="$(jq -r '.runtime_abi // ""' <<< "$manifest")"
        abi="$(jq -r '.abi // ""' <<< "$manifest")"
        local pkg_type
        pkg_type="$(jq -r '.type // .kind // "app"' <<< "$manifest")"

        if declare -F is_safe_app_id >/dev/null 2>&1; then
            if ! is_safe_app_id "$id" || [[ -z "$name" ]]; then
                warn "Skipping manifest with invalid id/name: $(basename "$pkg")"
                continue
            fi
        fi

        file="$(basename "$pkg")"
        [[ "$file" != *..* ]] || continue
        hash="$(sha256sum "$pkg" | awk '{print $1}')"

        packages="$(jq -c \
            --arg id "$id" --arg name "$name" --arg version "$version" \
            --arg arch "$arch" --arg file "$file" --arg sha256 "$hash" \
            --arg description "$desc" --argjson dependencies "$deps" \
            --arg runtime "$runtime" --arg runtime_abi "$runtime_abi" \
            --arg abi "$abi" --arg type "$pkg_type" \
            '. + [{
                id: $id, name: $name, version: $version, arch: $arch,
                file: $file, sha256: $sha256, description: $description,
                type: $type,
                dependencies: $dependencies,
                runtime: (if $runtime == "" then null else $runtime end),
                runtime_abi: (if $runtime_abi == "" then null else $runtime_abi end),
                abi: (if $abi == "" then null else $abi end)
            }]' <<< "$packages")" || { _cleanup_repo_index; return 1; }
    done

    if ! jq -e '([.[] | (.id + "|" + .arch)] | unique | length) == length' <<< "$packages" >/dev/null; then
        _cleanup_repo_index
        error 'Repository directory contains multiple versions for the same package ID and architecture; publish one current version per ID/architecture.'
        return 1
    fi

    local gen_time prev_sequence=0 sequence base_url expires revocations
    if [[ -n "${SOURCE_DATE_EPOCH:-}" ]]; then
        gen_time="$(date -u -d"@$SOURCE_DATE_EPOCH" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u +%Y-%m-%dT%H:%M:%SZ)"
    else
        gen_time="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    fi
    if [[ -f "$dir/index.json" ]]; then
        prev_sequence="$(jq -r '.sequence // 0' "$dir/index.json" 2>/dev/null || printf '0')"
        [[ "$prev_sequence" =~ ^[0-9]+$ ]] || prev_sequence=0
    fi
    sequence="$((prev_sequence + 1))"
    base_url="${ULPM_REPO_BASE_URL:-}"
    expires="${ULPM_REPO_INDEX_EXPIRES:-}"
    revocations='{"keys":[],"packages":[]}'
    if [[ -f "$dir/revocations.json" ]]; then
        revocations="$(jq -c '.' "$dir/revocations.json" 2>/dev/null)" || {
            _cleanup_repo_index
            error "Invalid revocations.json in repository directory."
            return 1
        }
    fi

    if ! jq -nS --arg generated "$gen_time" --argjson sequence "$sequence" \
        --arg base_url "$base_url" --arg expires "$expires" --argjson revocations "$revocations" \
        --argjson packages "$packages" \
        '{format: "ulpm-repository-v1", generated: $generated, sequence: $sequence,
          packages: ($packages | sort_by(.id, .arch))}
         + (if $expires != "" then {expires: $expires} else {} end)
         + (if $base_url != "" then {base_url: $base_url} else {} end)
         + {revocations: $revocations}' > "$tmp"; then
        _cleanup_repo_index
        return 1
    fi

    if ! openssl pkeyutl -sign -rawin -inkey "$priv" -in "$tmp" -out "$sig_tmp"; then
        _cleanup_repo_index
        return 1
    fi

    chmod 644 "$tmp" "$sig_tmp"
    sync_file "$tmp" 2>/dev/null || true
    sync_file "$sig_tmp" 2>/dev/null || true
    if ! mv -f -- "$tmp" "$out" || ! mv -f -- "$sig_tmp" "$dir/index.json.sig"; then
        _cleanup_repo_index
        return 1
    fi
    sync_dir "$dir" 2>/dev/null || true
    return 0
}

repo_search_entries() {
    local query="${1:-}"
    [[ -n "$query" ]] || return 0
    local root
    root="$(_repo_cache_root)"
    [[ -d "$root" ]] || return 0

    local f repo_name_check base_url
    shopt -s nullglob
    local indexes=("$root"/*/index.json)
    shopt -u nullglob

    for f in "${indexes[@]}"; do
        repo_name_check="$(basename "$(dirname "$f")")"
        base_url="$(_repo_base_url_for "$repo_name_check" 2>/dev/null || true)"

        jq -r --arg q "$query" --arg repo "$repo_name_check" --arg base "$base_url" '
            .packages[]
            | select(((.id + " " + .name + " " + (.description // ""))
            | ascii_downcase | contains($q | ascii_downcase)))
            | [.id, .name, .version, (if $base != "" then ($base + "/" + .file) else .file end), $repo] | @tsv
        ' "$f" 2>/dev/null || true
    done
}

_repo_revoke_trust() {
    local name="$1" cfg fp other=0 f trusted_dir t fp2 removed=0 personal=0
    cfg="$(_repo_config "$name")"
    fp="$(jq -r '.key_fingerprint_sha256 // empty' "$cfg" 2>/dev/null || true)"
    if [[ -z "$fp" ]]; then
        info "Repository '$name' had no pinned key fingerprint to revoke."
        return 0
    fi

    shopt -s nullglob
    for f in "$(_repo_root)"/*.json; do
        [[ "$(basename -- "$f" .json)" == "$name" ]] && continue
        if [[ "$(jq -r '.key_fingerprint_sha256 // empty' "$f" 2>/dev/null)" == "$fp" ]]; then
            other=1
            break
        fi
    done

    for f in "${ULPM_KEYS_DIR:-${ULPM_CONFIG_HOME:-${XDG_CONFIG_HOME:-$HOME/.config}/ulpm}/keys}"/*.pub; do
        [[ -f "$f" && ! -L "$f" ]] || continue
        [[ "$(_repo_get_fingerprint "$f")" == "$fp" ]] && personal=1
    done

    trusted_dir="${ULPM_CONFIG_HOME:-${XDG_CONFIG_HOME:-$HOME/.config}/ulpm}/trusted_keys"
    for t in "$trusted_dir"/*.pub; do
        [[ -f "$t" && ! -L "$t" ]] || continue
        fp2="$(_repo_get_fingerprint "$t")"
        if [[ "$fp2" == "$fp" ]]; then
            rm -f -- "$t" && removed=$((removed + 1))
        fi
    done
    shopt -u nullglob
    sync_dir "$trusted_dir" 2>/dev/null || true

    if (( other )); then
        info "Publisher key $fp remains trusted for another configured repository."
    elif (( personal )); then
        info "Publisher key $fp also exists as a personal key; the personal copy was kept."
    fi
    if (( removed > 0 )); then
        info "Revoked $removed trusted key copy(ies) added by repository '$name'."
    elif (( other == 0 && personal == 0 )); then
        info "No matching trusted key copy remained for repository '$name'."
    fi
}

cmd_repo() {
    local action="${1:-}"; shift || true
    case "$action" in
        list)
            local root
            root="$(_repo_root)"; mkdir -p -- "$root"
            local f name url enabled
            shopt -s nullglob
            local configs=("$root"/*.json)
            shopt -u nullglob
            if (( ${#configs[@]} == 0 )); then
                info 'No repositories configured.'
                return 0
            fi
            printf '%-18s %-8s %s\n' NAME STATUS URL
            for f in "${configs[@]}"; do
                name="$(basename -- "$f" .json)"
                url="$(jq -r '.url // "?"' "$f" 2>/dev/null || printf '?')"
                enabled="$(jq -r 'if has("enabled") then .enabled else true end' "$f" 2>/dev/null || printf false)"
                printf '%-18s %-8s %s\n' "$name" "$([[ "$enabled" == true ]] && printf enabled || printf disabled)" "$url"
            done
            ;;
        add)
            local name="${1:-}" url="${2:-}" pub="${3:-}" allow_http=0
            [[ "${4:-}" == "--allow-http" ]] && allow_http=1
            _repo_name_ok "$name" || {
                error 'Usage: ulpm repo add <name> <https-url|local-dir> <publisher-public-key.pub> [--allow-http]'
                return 2
            }
            [[ -n "$url" && -n "$pub" && -f "$pub" && -r "$pub" ]] || {
                error 'A repository URL and readable Ed25519 public key file are required.'
                return 2
            }
            if declare -F _crypto_is_ed25519_key >/dev/null 2>&1; then
                _crypto_is_ed25519_key "$pub" public || {
                    error 'Repository key must be an Ed25519 public key.'
                    return 1
                }
            fi
            case "$url" in
                https://*) ;;
                http://*)
                    if (( allow_http == 0 )); then
                        error "HTTP repository requires explicit opt-in: ulpm repo add $name $url $pub --allow-http"
                        return 1
                    fi
                    warn "Using plain HTTP for repository '$name' by explicit request; transport is not protected."
                    ;;
                /*|./*|../*|file://*)
                    local local_url
                    local_url="$(normalize_target "$url" 2>/dev/null || printf '%s' "${url#file://}")" || return 1
                    [[ -d "$local_url" ]] || {
                        error 'Local repository must be an existing directory containing index.json and index.json.sig.'
                        return 1
                    }
                    url="$(cd -- "$local_url" && pwd -P)" || return 1
                    ;;
                *)
                    error 'Repository URL must be HTTPS or a local directory.'
                    return 1
                    ;;
            esac
            local root dest key_tmp fingerprint
            root="$(_repo_root)"; mkdir -p -- "$root" || return 1
            dest="$(_repo_config "$name")"
            [[ ! -e "$dest" && ! -L "$dest" ]] || {
                error "Repository '$name' already exists; remove it first to replace its key."
                return 1
            }
            key_tmp="$(mktemp "$root/.${name}.pub.XXXXXX")" || return 1
            if ! cp -- "$pub" "$key_tmp" || ! chmod 644 "$key_tmp"; then
                rm -f -- "$key_tmp"
                return 1
            fi
            sync_file "$key_tmp" 2>/dev/null || true
            mv -- "$key_tmp" "$(_repo_key "$name")" || { rm -f -- "$key_tmp"; return 1; }
            sync_dir "$root" 2>/dev/null || true

            fingerprint="$(_repo_get_fingerprint "$(_repo_key "$name")")"

            local allow_http_json=false
            (( allow_http )) && allow_http_json=true
            if ! jq -n --arg name "$name" --arg url "${url%/}" --arg fingerprint "$fingerprint" \
                --argjson http "$allow_http_json" \
                '{schema: 1, name: $name, url: $url, key_fingerprint_sha256: $fingerprint, enabled: true, allow_insecure_http: $http}' > "$dest.tmp"; then
                rm -f -- "$dest.tmp" "$(_repo_key "$name")"
                return 1
            fi
            chmod 600 "$dest.tmp"
            sync_file "$dest.tmp" 2>/dev/null || true
            mv -f -- "$dest.tmp" "$dest" || {
                rm -f -- "$dest.tmp" "$(_repo_key "$name")"
                return 1
            }
            sync_dir "$root" 2>/dev/null || true

            info "Repository '$name' configured. Pinned publisher-key SHA-256: $fingerprint"
            if ! cmd_repo update "$name"; then
                warn "Repository remains configured but its index could not be verified."
                return 1
            fi
            if declare -F cmd_trust >/dev/null 2>&1; then
                cmd_trust "$pub" || {
                    error "Repository index is valid, but the publisher key could not be added to the LPK trust store."
                    return 1
                }
            fi
            ;;
        remove|rm)
            local name="${1:-}"
            _repo_name_ok "$name" || { error 'Usage: ulpm repo remove <name>'; return 2; }
            local cfg key cache root
            cfg="$(_repo_config "$name")"
            key="$(_repo_key "$name")"
            cache="$(_repo_cache "$name")"
            root="$(_repo_root)"
            [[ -f "$cfg" ]] || { error "Repository not found: $name"; return 1; }
            _repo_revoke_trust "$name" || warn "Could not fully revoke trust for repository '$name'."
            rm -f -- "$cfg" "$key" || return 1
            rm -rf -- "$cache"
            sync_dir "$root" 2>/dev/null || true
            info "Repository '$name' removed."
            ;;
        enable|disable)
            local name="${1:-}" cfg state tmp
            _repo_name_ok "$name" || { error "Usage: ulpm repo $action <name>"; return 2; }
            cfg="$(_repo_config "$name")"
            [[ -f "$cfg" ]] || { error "Repository not found: $name"; return 1; }
            state=true; [[ "$action" == disable ]] && state=false
            tmp="$(mktemp "$(dirname "$cfg")/.${name}.XXXXXX")" || return 1
            if jq --argjson enabled "$state" '.enabled = $enabled' "$cfg" > "$tmp" && \
                chmod 600 "$tmp" && { sync_file "$tmp" 2>/dev/null || true; } && mv -f -- "$tmp" "$cfg"; then
                :
            else
                rm -f -- "$tmp"
                return 1
            fi
            sync_dir "$(dirname "$cfg")" 2>/dev/null || true
            info "Repository '$name' $action."
            ;;
        verify)
            local requested="${1:-}" root f name count failures=0
            root="$(_repo_cache_root)"; mkdir -p -- "$root"
            shopt -s nullglob
            local indexes=("$root"/*/index.json)
            shopt -u nullglob
            for f in "${indexes[@]}"; do
                name="$(basename "$(dirname "$f")")"
                [[ -z "$requested" || "$requested" == "$name" ]] || continue
                if _repo_verify_index "$name" "$f" "$(_repo_cache "$name")/index.json.sig" "$(_repo_key "$name")"; then
                    count="$(jq '.packages | length' "$f")"
                    info "Verified repository '$name' ($count packages)."
                else
                    failures=$((failures + 1))
                fi
            done
            (( failures == 0 )) || return 1
            ;;
        update|refresh)
            local only="${1:-}" adopt=0 root f name url cache index_tmp sig_tmp
            [[ "${2:-}" == "--adopt-legacy-index" ]] && adopt=1
            root="$(_repo_root)"; mkdir -p -- "$root" "$(_repo_cache_root)"
            local -a configs=()
            if [[ -n "$only" ]]; then
                _repo_name_ok "$only" || { error 'Invalid repository name.'; return 2; }
                configs=("$(_repo_config "$only")")
                [[ -f "${configs[0]}" ]] || { error "Repository not found: $only"; return 1; }
            else
                shopt -s nullglob
                configs=("$root"/*.json)
                shopt -u nullglob
            fi
            (( ${#configs[@]} )) || { info 'No repositories configured.'; return 0; }
            local failures=0 updated=0
            for f in "${configs[@]}"; do
                name="$(basename -- "$f" .json)"
                [[ "$(jq -r 'if has("enabled") then .enabled else true end' "$f" 2>/dev/null)" == true ]] || continue
                url="$(jq -r '.url // empty' "$f" 2>/dev/null)"
                cache="$(_repo_cache "$name")"
                local cache_parent
                cache_parent="$(dirname -- "$cache")"
                mkdir -p -- "$cache_parent" || { failures=$((failures + 1)); continue; }

                # Recover an old generation left by a crash between directory swaps.
                shopt -s nullglob
                local -a old_gens=("$cache_parent/.${name}.old."*)
                shopt -u nullglob
                if [[ ! -e "$cache" ]] && (( ${#old_gens[@]} > 0 )); then
                    mv -- "${old_gens[${#old_gens[@]}-1]}" "$cache" || { failures=$((failures + 1)); continue; }
                    warn "Recovered the previous index generation for '$name' after an interrupted update."
                fi
                rm -rf -- "$cache_parent/.${name}.old."* "$cache_parent/.${name}.gen."* 2>/dev/null || true

                if [[ "$url" == http://* && "$(jq -r '.allow_insecure_http // false' "$f" 2>/dev/null)" != true ]]; then
                    error "Repository '$name' uses HTTP without explicit opt-in; run 'ulpm repo add ... --allow-http'."
                    failures=$((failures + 1))
                    continue
                fi

                local gen
                gen="$(mktemp -d "$cache_parent/.${name}.gen.XXXXXX")" || { failures=$((failures + 1)); continue; }
                index_tmp="$gen/index.json"
                sig_tmp="$gen/index.json.sig"
                local base
                base="$(_repo_base_url "$url")"
                local fetch_ok=1
                if [[ "$url" == /* || "$url" == ./* || "$url" == ../* || "$url" == file://* ]]; then
                    local dir
                    dir="$(normalize_target "$url" 2>/dev/null || printf '%s' "${url#file://}")" || dir=''
                    if [[ -d "$dir" ]]; then
                        cp -- "$dir/index.json" "$index_tmp" 2>/dev/null || fetch_ok=0
                        cp -- "$dir/index.json.sig" "$sig_tmp" 2>/dev/null || fetch_ok=0
                    else
                        fetch_ok=0
                    fi
                else
                    _repo_fetch "$base/index.json" "$index_tmp" || fetch_ok=0
                    _repo_fetch "$base/index.json.sig" "$sig_tmp" || fetch_ok=0
                fi
                if (( fetch_ok == 0 )) || ! _repo_verify_index "$name" "$index_tmp" "$sig_tmp" "$(_repo_key "$name")" "$adopt"; then
                    error "Could not update repository '$name'; keeping previous cached index."
                    rm -rf -- "$gen"
                    failures=$((failures + 1))
                    continue
                fi

                # Merge revocations before publishing the new generation. The
                # store is monotone, so a failed swap cannot lose revocations.
                local issuer_fp
                issuer_fp="$(jq -r '.key_fingerprint_sha256 // empty' "$f" 2>/dev/null || true)"
                [[ -n "$issuer_fp" ]] || issuer_fp="$(_repo_get_fingerprint "$(_repo_key "$name")")"
                if [[ -z "$issuer_fp" ]] || ! _ulpm_revocations_merge_index "$index_tmp" "$issuer_fp"; then
                    error "Could not persist revocations from repository '$name'; keeping previous index."
                    rm -rf -- "$gen"
                    failures=$((failures + 1))
                    continue
                fi

                local old_gen="$cache_parent/.${name}.old.$$"
                rm -rf -- "$old_gen"
                if [[ -e "$cache" ]] && ! mv -- "$cache" "$old_gen"; then
                    rm -rf -- "$gen"
                    failures=$((failures + 1))
                    continue
                fi
                if ! mv -- "$gen" "$cache"; then
                    [[ -e "$old_gen" && ! -e "$cache" ]] && mv -- "$old_gen" "$cache"
                    rm -rf -- "$gen"
                    failures=$((failures + 1))
                    continue
                fi
                rm -rf -- "$old_gen"
                if ! sync_dir "$cache_parent"; then
                    warn "Index generation for '$name' could not be made durable."
                fi

                local new_seq new_hash cfg_tmp
                new_seq="$(jq -r '.sequence // 0' "$cache/index.json")"
                new_hash="$(sha256sum "$cache/index.json" | awk '{print $1}')"
                cfg_tmp="$(mktemp "$(_repo_root)/.${name}.XXXXXX")" || { failures=$((failures + 1)); continue; }
                if jq --argjson seq "$new_seq" --arg hash "$new_hash" \
                    '.last_sequence = $seq | .last_index_sha256 = $hash' "$f" > "$cfg_tmp" && \
                    chmod 600 "$cfg_tmp" && sync_file "$cfg_tmp" && mv -f -- "$cfg_tmp" "$f"; then
                    sync_dir "$(_repo_root)" 2>/dev/null || true
                else
                    rm -f -- "$cfg_tmp"
                    error "Could not record index sequence for repository '$name'."
                    failures=$((failures + 1))
                    continue
                fi

                info "Updated '$name': $(jq '.packages | length' "$cache/index.json") packages (sequence $new_seq)."
                updated=$((updated + 1))
            done
            if (( failures != 0 )); then
                error "$failures repository update(s) failed; $updated succeeded."
                return 1
            fi
            ;;
        search)
            local query="${*:-}"
            [[ -n "$query" ]] || { error 'Usage: ulpm repo search <query>'; return 2; }
            cmd_repo update || warn 'Some repository indexes could not be refreshed; searching cached indexes.'
            local root; root="$(_repo_cache_root)"; local found=0 f
            shopt -s nullglob
            for f in "$root"/*/index.json; do
                local repo_name_check
                repo_name_check="$(basename "$(dirname "$f")")"
                _repo_verify_index "$repo_name_check" "$f" \
                    "$(_repo_cache "$repo_name_check")/index.json.sig" \
                    "$(_repo_key "$repo_name_check")" || {
                    warn "Ignoring invalid cached index: $repo_name_check"
                    continue
                }
                local search_matches
                search_matches="$(jq -r --arg q "$query" --arg repo "$repo_name_check" '
                    .packages[]
                    | select(((.id + " " + .name + " " + (.description // ""))
                    | ascii_downcase | contains($q | ascii_downcase)))
                    | [.id, .name, .version, .arch, .file, $repo] | @tsv
                ' "$f" 2>/dev/null || true)"
                if [[ -n "$search_matches" ]]; then
                    while IFS=$'\t' read -r id name version arch file repo_name; do
                        printf '%-32s %-22s %-12s %-8s [%s]\n' "$id" "$name" "$version" "$arch" "$repo_name"
                        found=1
                    done <<< "$search_matches"
                fi
            done
            shopt -u nullglob
            (( found == 1 )) || info 'No matching packages found in cached repository indexes.'
            ;;
        install)
            local target="${1:-}" repo_name="${2:-}"
            [[ -n "$target" ]] || { error 'Usage: ulpm repo install <app-id> [repository]'; return 2; }
            if declare -F cmd_transaction >/dev/null 2>&1; then
                if [[ -n "$repo_name" ]]; then
                    _repo_name_ok "$repo_name" || { error "Invalid repository name: $repo_name"; return 2; }
                    cmd_transaction install "$target" --repo "$repo_name"
                else
                    cmd_transaction install "$target"
                fi
            else
                error "Transaction manager module (transaction.sh) is missing."
                return 1
            fi
            ;;
        index|create-index)
            local dir="${1:-}" priv="${2:-}"
            [[ -n "$dir" && -d "$dir" && -n "$priv" && -f "$priv" && -r "$priv" ]] || {
                error 'Usage: ulpm repo index <package-directory> <publisher-private-key>'
                return 2
            }
            if repo_build_and_sign_index "$dir" "$priv"; then
                info "Signed deterministic repository index created: $dir/index.json ($(jq '.packages | length' "$dir/index.json") packages)."
            else
                error "Failed to create repository index for: $dir"
                return 1
            fi
            ;;
        *)
            error 'Usage: ulpm repo <list|add|remove|enable|disable|update|verify|search|install|index> ...'
            return 2
            ;;
    esac
}

cmd_upgrade() {
    local target="${1:-}"; shift 2>/dev/null || shift $#
    if [[ -n "$target" ]]; then
        if declare -F is_safe_app_id >/dev/null 2>&1; then
            is_safe_app_id "$target" || {
                error "Targeted upgrade expects a package ID: $target"
                return 2
            }
        fi
        if declare -F cmd_transaction >/dev/null 2>&1; then
            cmd_transaction install "$target"
            return $?
        fi
    fi

    local db="${ULPM_DB:-${ULPM_DATA_HOME:-$HOME/.local/share/ulpm}/installed.db}"
    [[ -f "$db" && -s "$db" ]] || { info 'No installed applications found.'; return 0; }

    cmd_repo update || warn 'Repository refresh had errors; using verified cached indexes.'

    local -a installed_entries=()
    local line
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -n "$line" ]] && installed_entries+=("$line")
    done < "$db"

    local id name version origin f repo cfg key row candidate_version best_version
    local -a repo_targets=()
    local raw_arch host_arch
    raw_arch="$(detect_arch)"
    host_arch="$(normalize_arch_name "$raw_arch")"
    local updated_standalone=0

    for line in "${installed_entries[@]}"; do
        IFS='|' read -r id name version _ origin _fingerprint <<< "$line"
        [[ -n "$id" ]] || continue

        if [[ "$origin" =~ ^https?:// ]]; then
            info "Checking standalone update for $name ($id)..."
            if cmd_install "$origin" < /dev/null; then
                (( updated_standalone++ ))
            fi
            continue
        fi

        [[ "$origin" == repo:* ]] || continue
        best_version=''
        shopt -s nullglob
        local indexes=("$(_repo_cache_root)"/*/index.json)
        shopt -u nullglob
        for f in "${indexes[@]}"; do
            repo="$(basename "$(dirname "$f")")"
            cfg="$(_repo_config "$repo")"
            key="$(_repo_key "$repo")"
            [[ -f "$cfg" && -f "$key" && "$(jq -r 'if has("enabled") then .enabled else true end' "$cfg" 2>/dev/null)" == true ]] || continue
            _repo_verify_index "$repo" "$f" "$(_repo_cache "$repo")/index.json.sig" "$key" >/dev/null 2>&1 || continue

            local rows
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

            [[ -n "$rows" ]] || continue

            while IFS= read -r row; do
                [[ -n "$row" ]] || continue
                candidate_version="$(jq -r '.version' <<< "$row")"
                local cmp=0
                semver_compare "$candidate_version" "${best_version:-0}" || cmp=$?
                if [[ -z "$best_version" ]] || (( cmp == 1 )); then
                    best_version="$candidate_version"
                fi
            done <<< "$rows"
        done

        local upgrade_cmp=0
        semver_compare "$best_version" "$version" || upgrade_cmp=$?
        if [[ -n "$best_version" && "$upgrade_cmp" -eq 1 ]]; then
            repo_targets+=("$id")
        fi
    done

    if (( ${#repo_targets[@]} > 0 )); then
        info "Preparing atomic transaction for ${#repo_targets[@]} repository upgrade(s)."
        if declare -F cmd_transaction >/dev/null 2>&1; then
            ULPM_SKIP_REPO_REFRESH=1 cmd_transaction install "${repo_targets[@]}"
        else
            error "Transaction manager module (transaction.sh) required for batch upgrades."
            return 1
        fi
    elif (( updated_standalone == 0 )); then
        info 'All tracked applications and repository packages are up to date.'
    fi
}
