#!/usr/bin/env bash
# ==============================================================================
# lib/deb.sh - Debian Package Downloader & Converter Engine
# ULPM v6.0.0 Architecture Engine (v5.3 Hardened Extraction & Isolated Assembly)
# ==============================================================================

# Extract a .deb archive through the bounded ar+tar policy
_deb_extract_archive() {
    local deb_path="$1" dest_dir="$2"
    if ! command -v ar >/dev/null 2>&1 || ! command -v tar >/dev/null 2>&1; then
        error "Bounded .deb extraction requires 'ar' and 'tar'."
        return 1
    fi
    local data_tar tar_tmp
    data_tar="$(ar t "$deb_path" 2>/dev/null | grep '^data\.tar' | head -n 1)"
    [[ -n "$data_tar" ]] || {
        error "No data archive found in $deb_path"
        return 1
    }

    tar_tmp="$(mktemp "${ULPM_CACHE_HOME:-/tmp}/deb_data.XXXXXX.tar")" || return 1
    ar p "$deb_path" "$data_tar" > "$tar_tmp" || { rm -f -- "$tar_tmp"; return 1; }

    if ! extract_any_payload "$tar_tmp" "$dest_dir"; then
        rm -f -- "$tar_tmp"
        error "Failed to safely unpack data archive from $deb_path"
        return 1
    fi
    rm -f -- "$tar_tmp"
}

_deb_read_control_field() {
    local deb_path="$1" field="$2"
    if command -v dpkg-deb >/dev/null 2>&1; then
        dpkg-deb -f "$deb_path" "$field" 2>/dev/null || true
    elif command -v ar >/dev/null 2>&1 && command -v tar >/dev/null 2>&1; then
        local ctrl_tar
        ctrl_tar="$(ar t "$deb_path" 2>/dev/null | grep '^control\.tar' | head -n 1)"
        [[ -n "$ctrl_tar" ]] || return 0

        local decomp_cmd="cat"
        case "$ctrl_tar" in
            *.zst) command -v zstd >/dev/null 2>&1 && decomp_cmd="zstd -dc" ;;
            *.xz)  command -v xz >/dev/null 2>&1 && decomp_cmd="xz -dc" ;;
            *.gz)  command -v gzip >/dev/null 2>&1 && decomp_cmd="gzip -dc" ;;
        esac

        ar p "$deb_path" "$ctrl_tar" | $decomp_cmd 2>/dev/null | \
        tar -xOf - ./control control 2>/dev/null | \
        awk -v f="$field" 'tolower($1) == tolower(f ":") { $1=""; sub(/^[[:space:]]+/, ""); print; exit }' || true
    fi
}

_deb_control_dependencies() {
    local deb_path="$1" field value
    for field in Depends Pre-Depends; do
        value="$(_deb_read_control_field "$deb_path" "$field")"
        [[ -n "$value" ]] || continue
        tr ',' '\n' <<< "$value" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//' | grep -v '^$' || true
    done
}

_deb_maintainer_scripts() {
    local deb_path="$1" ctrl_tar decomp_cmd="cat"
    if command -v dpkg-deb >/dev/null 2>&1; then
        dpkg-deb --ctrl-tarfile "$deb_path" 2>/dev/null | tar -tf - 2>/dev/null || true
    elif command -v ar >/dev/null 2>&1 && command -v tar >/dev/null 2>&1; then
        ctrl_tar="$(ar t "$deb_path" 2>/dev/null | grep '^control\.tar' | head -n 1)"
        [[ -n "$ctrl_tar" ]] || return 0
        case "$ctrl_tar" in
            *.zst) command -v zstd >/dev/null 2>&1 && decomp_cmd="zstd -dc" ;;
            *.xz)  command -v xz >/dev/null 2>&1 && decomp_cmd="xz -dc" ;;
            *.gz)  command -v gzip >/dev/null 2>&1 && decomp_cmd="gzip -dc" ;;
        esac
        ar p "$deb_path" "$ctrl_tar" | $decomp_cmd 2>/dev/null | tar -tf - 2>/dev/null || true
    fi | grep -E '(^|/)(preinst|postinst|prerm|postrm)$' | sed 's|.*/||' | sort -u
}

_deb_write_apprun() {
    local root_dir="$1" rel_target="$2"
    cat <<EOF > "$root_dir/AppRun"
#!/bin/sh
HERE="\$(dirname "\$(readlink -f "\$0")")"
export PATH="\$HERE/usr/bin:\$HERE/bin:\$HERE/usr/games:\$PATH"

EXTRA_LIBS=""
for d in "\$HERE"/usr/lib/*-linux-* "\$HERE"/lib/*-linux-* "\$HERE"/usr/lib64 "\$HERE"/lib64 "\$HERE"/usr/lib32 "\$HERE"/lib32; do
    if [ -d "\$d" ]; then
        EXTRA_LIBS="\${EXTRA_LIBS:+\$EXTRA_LIBS:}\$d"
    fi
done

export LD_LIBRARY_PATH="\$HERE/lib:\$HERE/usr/lib:\$HERE/lib64:\$HERE/usr/lib64\${EXTRA_LIBS+:+\$EXTRA_LIBS}\${LD_LIBRARY_PATH+:+\$LD_LIBRARY_PATH}"
exec "\$HERE/$rel_target" "\$@"
EOF
    chmod 0755 "$root_dir/AppRun"
}

resolve_github_deb_asset() {
    local target="${1:-}"
    local repo_path tag="" endpoint release_json arch arch_regex
    local candidate_urls selected_url

    [[ -n "$target" ]] || {
        error "A GitHub repository is required."
        return 1
    }

    if [[ "$target" == *"@"* ]]; then
        tag="${target##*@}"
        target="${target%@*}"
        [[ "$tag" =~ ^[A-Za-z0-9._-]+$ ]] || {
            error "Invalid GitHub release tag. Use letters, digits, dot, underscore or hyphen."
            return 1
        }
    fi

    repo_path="$(printf '%s' "$target" | sed -E 's#^https?://github\.com/##; s#/$##; s#\.git$##')"
    if [[ ! "$repo_path" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
        error "Invalid GitHub repository: '$repo_path'."
        return 1
    fi

    if [[ -n "$tag" ]]; then
        endpoint="repos/${repo_path}/releases/tags/${tag}"
    else
        endpoint="repos/${repo_path}/releases/latest"
    fi

    log "Querying GitHub release for '$repo_path'..."
    release_json="$(fetch_github_api "$endpoint" 15)" || {
        error "Failed to retrieve GitHub release metadata for '$repo_path'."
        return 1
    }

    check_dependencies jq || return 1

    arch="$(detect_arch)" || {
        error "Unable to detect target architecture."
        return 1
    }
    [[ -n "$arch" ]] || {
        error "Detected architecture is empty."
        return 1
    }

    case "$arch" in
        arm64|aarch64)
            arch_regex='(^|[._+ -])(arm64|aarch64|arm-64|armv8|arm64v8|all)([._+ -]|$)'
            ;;
        x86_64|amd64)
            arch_regex='(^|[._+ -])(amd64|x86_64|x86-64|x64|all)([._+ -]|$)'
            ;;
        armv7l|armhf|armv7)
            arch_regex='(^|[._+ -])(armhf|armv7|armv7l|arm32|armel|all)([._+ -]|$)'
            ;;
        i386|i686)
            arch_regex='(^|[._+ -])(i386|i686|x86|all)([._+ -]|$)'
            ;;
        *)
            arch_regex="(^|[._+ -])(${arch}|all)([._+ -]|$)"
            ;;
    esac

    candidate_urls="$(jq -r --arg regex "$arch_regex" '
        .assets[]?
        | select((.name // "") | endswith(".deb"))
        | select((.name // "") | test($regex; "i"))
        | .browser_download_url // empty
    ' <<< "$release_json")" || {
        error "Invalid GitHub release metadata for '$repo_path'."
        return 1
    }

    case "$arch" in
        arm64|aarch64)
            candidate_urls="$(grep -ivE '(^|[._+ -])(x86_64|x86-64|amd64|i386|i686)([._+ -]|$)' <<< "$candidate_urls" || true)"
            ;;
        x86_64|amd64)
            candidate_urls="$(grep -ivE '(^|[._+ -])(arm|armhf|arm64|aarch64|armv[0-9]+)([._+ -]|$)' <<< "$candidate_urls" || true)"
            ;;
        armv7l|armhf|armv7)
            candidate_urls="$(grep -ivE '(^|[._+ -])(x86_64|x86-64|amd64|i386|i686|arm64|aarch64)([._+ -]|$)' <<< "$candidate_urls" || true)"
            ;;
    esac

    selected_url="$(grep -ivE '(^|[._+ -])all([._+ -]|$)' <<< "$candidate_urls" | head -n 1 || true)"
    [[ -n "$selected_url" ]] || selected_url="$(head -n 1 <<< "$candidate_urls")"
    if [[ -z "$selected_url" ]]; then
        error "No compatible Debian package (.deb) found for architecture '$arch'."
        return 1
    fi

    printf '%s\n' "$selected_url"
}

_deb_limit() {
    local value="${1:-}" fallback="$2"
    [[ "$value" =~ ^[0-9]+$ ]] && (( value > 0 )) || value="$fallback"
    printf '%s\n' "$value"
}

# Resolve the complete APT install plan for the primary .deb without touching
# the host APT/dpkg state. Writes deb-plan.tsv and host-packages.tsv.
_deb_plan_required_deps() {
    local primary_deb="$1" build_dir="$2"
    local host_packages="libc6|base-files|dpkg|debconf|perl-base|coreutils"
    local status_file="$build_dir/apt-status"
    local host_status="${DPKG_ADMINDIR:-/var/lib/dpkg}/status"
    local primary_name primary_version plan line rest pkg_full name arch ver key
    local max_packages max_bytes resolve_timeout native_arch
    local -a apt_options=(
        -o Dir::State::status="$status_file"
        -o Dir::State::extended_states="$build_dir/apt-extended-states"
        -o Dir::Cache::pkgcache= -o Dir::Cache::srcpkgcache=
    )
    local -A seen=() planned=()
    local -a plan_lines=()
    native_arch="$(dpkg --print-architecture 2>/dev/null || detect_arch 2>/dev/null || true)"

    primary_name="$(_deb_read_control_field "$primary_deb" Package)"
    primary_version="$(_deb_read_control_field "$primary_deb" Version)"
    [[ -n "$primary_name" && -n "$primary_version" ]] || {
        error "Could not read primary Debian package metadata."
        return 1
    }
    if ! command -v apt-get >/dev/null 2>&1 || ! command -v apt-cache >/dev/null 2>&1; then
        if [[ -z "$(_deb_control_dependencies "$primary_deb")" ]]; then
            : > "$build_dir/deb-plan.tsv" || return 1
            : > "$build_dir/host-packages.tsv" || return 1
            info "Debian dependency plan: 0 package(s) (no APT and no declared dependencies)."
            return 0
        fi
        error "apt-get and apt-cache are required to resolve this package's Debian dependencies."
        return 1
    fi
    command -v timeout >/dev/null 2>&1 || { error "timeout is required for bounded Debian dependency resolution."; return 1; }

    : > "$status_file" || return 1
    : > "$build_dir/host-packages.tsv" || return 1
    if [[ -e "$host_status" ]]; then
        awk -v host_packages="$host_packages" '
            BEGIN { RS = ""; FS = "\n" }
            $0 ~ ("(^|\n)Package: (" host_packages ")(\n|$)") &&
            /(^|\n)Status: [^ ]+ ok installed(\n|$)/ {
                pkg=ver=arch=""
                for (i = 1; i <= NF; i++) {
                    if ($i ~ /^Package: /) pkg=$i
                    if ($i ~ /^Version: /) ver=$i
                    if ($i ~ /^Architecture: /) arch=$i
                    if ($i ~ /^(Package|Status|Version|Architecture|Multi-Arch|Provides):/) print $i
                }
                print ""
                sub(/^Package: /, "", pkg); sub(/^Version: /, "", ver); sub(/^Architecture: /, "", arch)
                print pkg "\t" ver "\t" arch >> "'"$build_dir"'/host-packages.tsv"
            }
        ' "$host_status" > "$status_file" || return 1
    fi

    resolve_timeout="$(_deb_limit "${ULPM_DEB_RESOLVE_TIMEOUT:-120}" 120)"
    log "Resolving the transitive Debian dependency plan..."
    if ! plan="$(LC_ALL=C timeout "$resolve_timeout" apt-get "${apt_options[@]}" --simulate --no-remove \
        --no-install-recommends --no-install-suggests install "$primary_deb" 2>&1)"; then
        printf '%s\n' "$plan" >&2
        error "Could not resolve required Debian dependencies for $(basename "$primary_deb")."
        return 1
    fi

    while IFS= read -r line; do
        [[ "$line" == Inst\ * ]] || continue
        rest="${line#Inst }"
        pkg_full="${rest%% *}"
        rest="${rest#* }"
        [[ "$rest" == \[* ]] && rest="${rest#*] }"
        [[ "$rest" == \(* ]] || continue
        ver="${rest#(}"
        ver="${ver%% *}"
        arch=""
        [[ "$rest" =~ \[([^]]+)\] ]] && arch="${BASH_REMATCH[1]}"
        name="${pkg_full%%:*}"
        [[ "$pkg_full" == *:* ]] && arch="${pkg_full#*:}"
        [[ "$name" == "$primary_name" ]] && continue
        if [[ " $host_packages " == *" $name "* ]]; then
            error "The host must provide a compatible version of $name ($ver)."
            return 1
        fi
        [[ -n "$arch" ]] || arch="$(_deb_read_control_field "$primary_deb" Architecture)"
        if [[ "$arch" != all && -n "$native_arch" && "$arch" != "$native_arch" ]]; then
            error "Dependency $name $ver has incompatible architecture '$arch' (host: $native_arch)."
            return 1
        fi
        key="$name|$ver|$arch"
        [[ -n "${seen[$key]:-}" ]] && continue
        seen[$key]=1
        planned[$name]=1
        plan_lines+=("$name"$'\t'"$ver"$'\t'"$arch")
    done <<< "$plan"

    max_packages="$(_deb_limit "${ULPM_DEB_MAX_PACKAGES:-256}" 256)"
    (( ${#plan_lines[@]} <= max_packages )) || {
        error "Debian dependency plan exceeds $max_packages packages (${#plan_lines[@]})."
        return 1
    }

    local sha size total=0
    local -a verified_lines=()
    for line in "${plan_lines[@]}"; do
        IFS=$'\t' read -r name ver arch <<< "$line"
        local meta
        meta="$(LC_ALL=C apt-cache "${apt_options[@]}" show "$name=$ver" 2>/dev/null | awk -v want="$ver" -v arch="$arch" '
            /^Version: / { v=$2 }
            /^Architecture: / { a=$2 }
            /^SHA256: / { sha=$2 }
            /^Size: / { size=$2 }
            /^$/ { if (v == want && (arch == "" || a == arch) && sha != "") { print sha "\t" size; v = ""; exit } v=a=sha=size="" }
            END { if (v == want && (arch == "" || a == arch) && sha != "") print sha "\t" size }
        ')"
        [[ -n "$meta" ]] || {
            error "APT metadata has no authenticated SHA256/size for $name $ver."
            return 1
        }
        sha="${meta%%$'\t'*}"
        size="${meta#*$'\t'}"
        [[ "$sha" =~ ^[0-9a-f]{64}$ && "$size" =~ ^[0-9]+$ ]] || {
            error "Invalid APT metadata for $name $ver."
            return 1
        }
        total=$((total + size))
        verified_lines+=("$name"$'\t'"$ver"$'\t'"$arch"$'\t'"$sha"$'\t'"$size")
    done

    max_bytes="$(_deb_limit "${ULPM_DEB_MAX_DOWNLOAD_BYTES:-4294967296}" 4294967296)"
    (( total <= max_bytes )) || {
        error "Debian dependency plan exceeds $max_bytes bytes ($total)."
        return 1
    }

    if (( ${#planned[@]} > 1 )); then
        local edges="" dep
        for name in "${!planned[@]}"; do
            while IFS= read -r dep; do
                dep="${dep%%:*}"
                dep="${dep#<}"; dep="${dep%>}"
                [[ -n "$dep" && -n "${planned[$dep]:-}" ]] && edges+="$dep $name"$'\n'
            done < <(LC_ALL=C apt-cache "${apt_options[@]}" depends --no-recommends --no-suggests "$name" 2>/dev/null \
                | awk '/Depends:|PreDepends:/ {print $2}')
        done
        if [[ -n "$edges" ]] && ! printf '%s' "$edges" | tsort >/dev/null 2>&1; then
            error "Cycle detected in the Debian dependency plan."
            return 1
        fi
    fi

    if (( ${#verified_lines[@]} > 0 )); then
        printf '%s\n' "${verified_lines[@]}" > "$build_dir/deb-plan.tsv" || return 1
    else
        : > "$build_dir/deb-plan.tsv" || return 1
    fi
    info "Debian dependency plan: ${#verified_lines[@]} package(s), $total bytes."
    return 0
}

_deb_download_required_deps() {
    local plan_file="$1" archive_dir="$2" build_dir="$3"
    [[ -s "$plan_file" ]] || return 0
    local count total max_packages max_bytes download_timeout
    count="$(wc -l < "$plan_file" | tr -d ' ')"
    total="$(awk -F'\t' '{s += $5} END {print s + 0}' "$plan_file")"
    max_packages="$(_deb_limit "${ULPM_DEB_MAX_PACKAGES:-256}" 256)"
    max_bytes="$(_deb_limit "${ULPM_DEB_MAX_DOWNLOAD_BYTES:-4294967296}" 4294967296)"
    download_timeout="$(_deb_limit "${ULPM_DEB_DOWNLOAD_TIMEOUT:-600}" 600)"
    (( count <= max_packages && total <= max_bytes )) || {
        error "Debian dependency download exceeds the configured bounds."
        return 1
    }
    mkdir -p -- "$archive_dir" || return 1

    local -a specs=()
    local name ver arch sha size
    while IFS=$'\t' read -r name ver arch sha size; do
        [[ -n "$name" ]] || continue
        if [[ "$arch" != all && -n "$arch" ]]; then
            specs+=("${name}:${arch}=${ver}")
        else
            specs+=("${name}=${ver}")
        fi
    done < "$plan_file"

    log "Downloading ${#specs[@]} Debian dependency package(s)..."
    if ! (cd "$archive_dir" && LC_ALL=C timeout "$download_timeout" apt-get \
        -o Dir::State::status="$build_dir/apt-status" \
        -o Dir::State::extended_states="$build_dir/apt-extended-states" \
        -o Dir::Cache::pkgcache= -o Dir::Cache::srcpkgcache= \
        download -- "${specs[@]}"); then
        error "Could not download the required Debian dependencies."
        return 1
    fi

    local f got expected key
    local -A planned_hashes=()
    while IFS=$'\t' read -r name ver arch sha size; do
        planned_hashes["$name|$ver|$arch"]="$sha"
    done < "$plan_file"
    shopt -s nullglob
    local -a downloaded=("$archive_dir"/*.deb)
    shopt -u nullglob
    (( ${#downloaded[@]} <= max_packages )) || {
        error "Downloaded more Debian archives than planned."
        return 1
    }
    total=0
    for f in "${downloaded[@]}"; do
        name="$(_deb_read_control_field "$f" Package)"
        ver="$(_deb_read_control_field "$f" Version)"
        arch="$(_deb_read_control_field "$f" Architecture)"
        expected="${planned_hashes["$name|$ver|$arch"]:-}"
        [[ -n "$expected" ]] || {
            error "Downloaded an unplanned Debian archive: $(basename "$f") ($name $ver $arch)"
            return 1
        }
        got="$(sha256sum "$f" | awk '{print $1}')"
        [[ "$got" == "$expected" ]] || {
            error "Downloaded archive does not match authenticated APT metadata: $(basename "$f")"
            return 1
        }
        size="$(stat -c '%s' "$f" 2>/dev/null || printf '0')"
        total=$((total + size))
    done
    (( total <= max_bytes )) || {
        error "Downloaded Debian archives exceed $max_bytes bytes."
        return 1
    }
}

cmd_deb_pack() {
    local -a pack_passthrough=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --no-scan|--fast|--shared)
                pack_passthrough+=("$1")
                shift
                ;;
            --runtime)
                if [[ -n "${2:-}" ]]; then
                    pack_passthrough+=("$1" "$2")
                    shift 2
                else
                    error "--runtime requires an argument."
                    return 1
                fi
                ;;
            *)
                break
                ;;
        esac
    done

    local pkg_input="${1:-}"
    local app_name_hint="${2:-}"
    local out_pkg="${3:-}"
    local pkg_ver="${4:-}"
    local build_dir

    [[ -n "$pkg_input" ]] || {
        error "Usage: ulpm deb-pack [flags] <pkg|file.deb|github_repo> [name] [out.lpk] [version]"
        return 1
    }

    local build_parent="${ULPM_CACHE_HOME:-${XDG_CACHE_HOME:-$HOME/.cache}/ulpm}"
    mkdir -p -- "$build_parent" || {
        error "Could not create temporary build parent: $build_parent"
        return 1
    }
    build_dir="$(mktemp -d "$build_parent/deb_build_XXXXXX")" || {
        error "Could not create temporary Debian build directory."
        return 1
    }

    _cmd_deb_pack_work "$pkg_input" "$app_name_hint" "$out_pkg" "$pkg_ver" "$build_dir" "${pack_passthrough[@]}"
}

_cmd_deb_pack_work() (
    local pkg_input="${1:-}"
    local app_name_hint="${2:-}"
    local out_pkg="${3:-}"
    local pkg_ver="${4:-}"
    local build_dir="${5:-}"
    shift 5 2>/dev/null || shift $#
    local -a extra_pack_flags=("$@")

    local deb_dir="$build_dir/debs"
    local root_dir="$build_dir/root"
    local app_name="$app_name_hint"
    local extracted_name="" deb_url deb_filename deb_file primary_deb=""
    local -a downloaded_debs=()
    local native_arch deb_arch

    trap 'rm -rf -- "$build_dir"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM HUP

    mkdir -p "$deb_dir" "$root_dir" || {
        error "Could not prepare temporary Debian build directories."
        return 1
    }

    # CASE 0: GitHub repository
    if [[ "$pkg_input" =~ ^https?://github\.com/ || "$pkg_input" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+(@.+)?$ ]]; then
        check_dependencies curl jq || return 1
        deb_url="$(resolve_github_deb_asset "$pkg_input")" || return 1
        deb_filename="$(basename "${deb_url%%\?*}")"
        [[ "$deb_filename" == *.deb && "$deb_filename" != ".deb" ]] || {
            error "The selected GitHub asset does not have a valid .deb filename."
            return 1
        }

        [[ "$deb_url" == https://github.com/* || "$deb_url" == https://objects.githubusercontent.com/* || "$deb_url" == https://release-assets.githubusercontent.com/* ]] || {
            error "Refusing unexpected GitHub asset URL: $deb_url"
            return 1
        }
        log "Downloading remote Debian asset: $deb_filename"
        local -a curl_opts=(-fL --retry 2 --connect-timeout 15 --max-time 600)
        if [[ -t 1 ]]; then
            curl_opts+=(--progress-bar)
        else
            curl_opts+=(-sS)
        fi
        curl "${curl_opts[@]}" "$deb_url" -o "$deb_dir/$deb_filename" || {
            error "Download failed: $deb_url"
            return 1
        }
        pkg_input="$deb_dir/$deb_filename"
    fi

    # CASE 1: Local .deb file
    if [[ -L "$pkg_input" ]]; then
        error "Refusing a symbolic link as Debian package input: $pkg_input"
        return 1
    fi

    if [[ -f "$pkg_input" && "$pkg_input" == *.deb ]]; then
        log "Processing local Debian package: $(basename "$pkg_input")"
        extracted_name="$(_deb_read_control_field "$pkg_input" Package)"
        [[ -n "$app_name" ]] || app_name="${extracted_name:-$(basename "$pkg_input" .deb)}"
        [[ -n "$pkg_ver" ]] || pkg_ver="$(_deb_read_control_field "$pkg_input" Version)"

        if [[ ! -f "$deb_dir/$(basename "$pkg_input")" ]]; then
            cp -- "$pkg_input" "$deb_dir/" || {
                error "Could not copy Debian package into build directory."
                return 1
            }
        fi
        primary_deb="$deb_dir/$(basename "$pkg_input")"
    else
        # CASE 2: APT package name
        check_dependencies apt-get apt-cache || return 1
        [[ -n "$app_name" ]] || app_name="$pkg_input"

        log "Downloading primary package '$pkg_input'..."
        (cd "$deb_dir" && apt-get download -- "$pkg_input") || {
            error "Failed to download primary package: $pkg_input"
            return 1
        }
        shopt -s nullglob
        local -a primary_candidates=("$deb_dir"/*.deb)
        shopt -u nullglob
        if (( ${#primary_candidates[@]} != 1 )); then
            error "Expected exactly one primary Debian archive for '$pkg_input'."
            return 1
        fi
        primary_deb="${primary_candidates[0]}"
        extracted_name="$(_deb_read_control_field "$primary_deb" Package)"
    fi

    [[ -n "$primary_deb" ]] || {
        error "Could not determine the primary Debian archive."
        return 1
    }
    _deb_plan_required_deps "$primary_deb" "$build_dir" || return 1
    _deb_download_required_deps "$build_dir/deb-plan.tsv" "$build_dir/dependencies" "$build_dir" || return 1

    shopt -s nullglob
    downloaded_debs=("$build_dir/dependencies"/*.deb "$primary_deb")
    shopt -u nullglob

    if (( ${#downloaded_debs[@]} == 0 )); then
        error "No Debian packages were downloaded or extracted."
        return 1
    fi

    if [[ -z "$pkg_ver" ]]; then
        for deb_file in "${downloaded_debs[@]}"; do
            local cur_pkg
            cur_pkg="$(_deb_read_control_field "$deb_file" Package)"
            if [[ "$cur_pkg" == "$app_name" || "$cur_pkg" == "$extracted_name" ]]; then
                pkg_ver="$(_deb_read_control_field "$deb_file" Version)"
                break
            fi
        done
        [[ -n "$pkg_ver" ]] || pkg_ver="$(_deb_read_control_field "${downloaded_debs[0]}" Version)"
    fi

    [[ -n "$pkg_ver" ]] || {
        error "Could not read the Debian Version field; refusing to convert."
        return 1
    }
    # Keep the Debian epoch and revision: 1:2.0-1 must stay distinguishable
    # from 2.0-1 in the manifest and version ordering.
    pkg_ver="$(printf '%s' "$pkg_ver" | tr -cd 'A-Za-z0-9.+_:~-')"

    local primary_deb="${downloaded_debs[0]}" upstream_hash provenance_json
    local -a debian_deps=() maintainer_scripts=()
    local dep script
    while IFS= read -r dep; do
        [[ -n "$dep" ]] && debian_deps+=("$dep")
    done < <(for deb_file in "${downloaded_debs[@]}"; do _deb_control_dependencies "$deb_file"; done | sort -u)
    while IFS= read -r script; do
        [[ -n "$script" ]] && maintainer_scripts+=("$script")
    done < <(for deb_file in "${downloaded_debs[@]}"; do _deb_maintainer_scripts "$deb_file"; done | sort -u)

    if (( ${#maintainer_scripts[@]} > 0 )); then
        warn "Debian maintainer scripts are NOT executed by ULPM: ${maintainer_scripts[*]}"
        warn "Their presence is recorded in the manifest provenance."
    fi
    if (( ${#debian_deps[@]} > 0 )); then
        warn "Debian dependencies are recorded but not translated into ULPM dependencies:"
        printf '  - %s\n' "${debian_deps[@]}" >&2
    fi

    upstream_hash="$(sha256sum "$primary_deb" | awk '{print $1}')"
    local primary_ver primary_arch primary_size debian_packages_json host_packages_json
    primary_ver="$(_deb_read_control_field "$primary_deb" Version)"
    primary_arch="$(_deb_read_control_field "$primary_deb" Architecture)"
    primary_size="$(stat -c '%s' "$primary_deb" 2>/dev/null || printf '0')"
    debian_packages_json="$(jq -Rn '
        [inputs | select(length > 0) | split("\t")
         | {name:.[0], version:.[1], arch:.[2], sha256:.[3], size:(.[4]|tonumber), role:"dependency"}]
    ' < "$build_dir/deb-plan.tsv")" || return 1
    host_packages_json="$(jq -Rn '
        [inputs | select(length > 0) | split("\t")
         | {name:.[0], version:.[1], arch:.[2]}]
    ' < "$build_dir/host-packages.tsv")" || return 1
    provenance_json="$(jq -cn --arg src "${deb_url:-$pkg_input}" --arg hash "$upstream_hash" \
        --arg pname "${extracted_name:-$app_name}" --arg pver "$primary_ver" --arg parch "$primary_arch" \
        --argjson psize "${primary_size:-0}" --argjson dpkgs "$debian_packages_json" --argjson hosts "$host_packages_json" \
        --argjson deps "$(printf '%s\n' "${debian_deps[@]}" | jq -R . | jq -s 'map(select(length > 0))')" \
        --argjson scripts "$(printf '%s\n' "${maintainer_scripts[@]}" | jq -R . | jq -s 'map(select(length > 0))')" \
        '{converter:"deb-pack", source:$src, upstream_sha256:$hash,
          debian_dependencies:$deps, maintainer_scripts:$scripts,
          debian_packages: ($dpkgs + [{name:$pname, version:$pver, arch:$parch,
                                      sha256:$hash, size:$psize, role:"primary"}]),
          host_packages:$hosts}')" || return 1

    log "Extracting ${#downloaded_debs[@]} package archive(s)..."
    native_arch="$(dpkg --print-architecture 2>/dev/null || detect_arch 2>/dev/null || true)"
    for deb_file in "${downloaded_debs[@]}"; do
        deb_arch="$(_deb_read_control_field "$deb_file" Architecture)"
        if [[ "$deb_arch" != all && -n "$native_arch" && "$deb_arch" != "$native_arch" ]]; then
            error "Incompatible package $(basename "$deb_file") (arch: $deb_arch; host: $native_arch)."
            return 1
        fi
        if ! _deb_extract_archive "$deb_file" "$root_dir"; then
            error "Failed to extract archive: $(basename "$deb_file")"
            return 1
        fi
    done

    local max_extracted extracted_bytes
    max_extracted="$(_deb_limit "${ULPM_DEB_MAX_EXTRACTED_BYTES:-8589934592}" 8589934592)"
    extracted_bytes="$(du -sb "$root_dir" 2>/dev/null | awk '{print $1}')"
    [[ "$extracted_bytes" =~ ^[0-9]+$ ]] || extracted_bytes=0
    if (( extracted_bytes > max_extracted )); then
        error "Extracted Debian payload exceeds $max_extracted bytes ($extracted_bytes)."
        return 1
    fi
    if [[ -z "$(find "$root_dir" -mindepth 1 -print -quit 2>/dev/null)" ]]; then
        error "No files could be extracted from the Debian package set."
        return 1
    fi

    local cand_bin entry_found=0 rel_target
    for cand_bin in "$root_dir/usr/bin/$app_name" "$root_dir/bin/$app_name" "$root_dir/usr/games/$app_name"; do
        if [[ -x "$cand_bin" && ! -d "$cand_bin" ]]; then
            rel_target="${cand_bin#"$root_dir/"}"
            _deb_write_apprun "$root_dir" "$rel_target"
            entry_found=1
            break
        fi
    done

    if (( entry_found == 0 )); then
        local scan_list
        scan_list="$(mktemp "${ULPM_CACHE_HOME:-/tmp}/deb_exec.XXXXXX")" || return 1
        find "$root_dir/usr/bin" "$root_dir/bin" "$root_dir/usr/games" -maxdepth 1 -type f -print0 2>/dev/null > "$scan_list"
        while IFS= read -r -d '' cand_bin; do
            if [[ -x "$cand_bin" && ! -d "$cand_bin" ]]; then
                rel_target="${cand_bin#"$root_dir/"}"
                _deb_write_apprun "$root_dir" "$rel_target"
                entry_found=1
                break
            fi
        done < "$scan_list"
        rm -f -- "$scan_list"
    fi

    # Strip host-provided system libraries
    find "$root_dir" \( -type f -o -type l \) \( \
        -name 'ld-linux*.so*' -o \
        -name 'ld-*.so*' -o \
        -name 'libc.so*' -o \
        -name 'libpthread.so*' -o \
        -name 'libdl.so*' -o \
        -name 'librt.so*' -o \
        -name 'libresolv.so*' -o \
        -name 'libutil.so*' -o \
        -name 'libm.so*' -o \
        -name 'libGL.so*' -o \
        -name 'libEGL.so*' -o \
        -name 'libGLX.so*' -o \
        -name 'libGLdispatch.so*' -o \
        -name 'libdrm.so*' -o \
        -name 'libvulkan.so*' -o \
        -name 'libasound.so*' -o \
        -name 'libpulse.so*' -o \
        -name 'libpipewire*.so*' -o \
        -name 'libwayland*.so*' \
    \) -delete 2>/dev/null || true

    log "Handing over assembled Debian payload to bundler (Version: $pkg_ver)..."
    cmd_pack "${extra_pack_flags[@]}" --provenance "$provenance_json" "$root_dir" "$app_name" "$out_pkg" "$pkg_ver"
)
