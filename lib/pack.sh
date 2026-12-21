#!/usr/bin/env bash
# ==============================================================================
# lib/pack.sh - Deterministic LPK Packaging & Dynamic ELF Library Bundler
# ULPM v6.1.0 — Session rootfs aware (absolute exec + launch.sh detection)
# ==============================================================================

_ulpm_pack_permissions() {
    local profile="${1:-}" perms
    perms="$(_ulpm_permissions_minimal)" || return 1
    if [[ -n "$profile" ]]; then
        perms="$(_ulpm_permissions_with_profile "$perms" "$profile")" || return 1
    fi
    printf '%s\n' "$perms"
}

validate_manifest() {
    local manifest="${1:-}"
    [[ -n "$manifest" && -f "$manifest" ]] || {
        error "Manifest file does not exist: ${manifest:-<empty>}"
        return 1
    }
    manifest_validate_file "$manifest" >/dev/null
}

_pack_is_rootfs_structure() {
    local root="${1:-}"
    [[ -n "$root" && -d "$root" && ! -L "$root" ]] || return 1
    [[ -d "$root/recalbox" ]] && return 0
    [[ -d "$root/etc" && -d "$root/usr" ]] || return 1
    [[ -d "$root/bin" || -L "$root/bin" || -d "$root/usr/bin" ]]
}

# Declared type wins; a conflict is an error, never a silent reclassification.
_pack_resolve_type() {
    local declared="${1:-}" structural="${2:-false}"
    case "$declared" in
        rootfs|distro|os)
            [[ "$structural" == "true" ]] || {
                error "Manifest declares '$declared' but the payload has no rootfs structure (etc + usr + bin)."
                return 1
            }
            printf 'rootfs\n'
            ;;
        app)
            [[ "$structural" == "true" ]] && {
                error "Manifest declares 'app' but the payload looks like a rootfs; refusing the type conflict."
                return 1
            }
            printf 'app\n'
            ;;
        '')
            [[ "$structural" == "true" ]] && printf 'rootfs\n' || printf 'app\n'
            ;;
        *)
            error "Unknown package type in manifest: $declared"
            return 1
            ;;
    esac
}

_pack_prepare_rootfs_mountpoints() {
    local root="${1:-}" path part cur
    local -a parts=()
    [[ -n "$root" && -d "$root" && ! -L "$root" ]] || {
        error "Invalid RootFS staging directory: ${root:-<empty>}"
        return 1
    }
    for path in proc sys dev tmp run var var/tmp home media mnt; do
        cur="$root"
        IFS='/' read -r -a parts <<< "$path"
        for part in "${parts[@]}"; do
            [[ -n "$part" ]] || continue
            cur="$cur/$part"
            if [[ -L "$cur" ]]; then
                error "RootFS mount point is a symlink: ${cur#"$root"}"
                return 1
            fi
            if [[ -e "$cur" ]]; then
                [[ -d "$cur" ]] || {
                    error "RootFS mount point is not a directory: ${cur#"$root"}"
                    return 1
                }
            else
                mkdir -- "$cur" || {
                    error "Could not create RootFS mount point: ${cur#"$root"}"
                    return 1
                }
            fi
        done
    done
}

_elf_needed_sonames() {
    local file="$1"
    if command -v readelf >/dev/null 2>&1; then
        readelf -d "$file" 2>/dev/null | awk '
            /\(NEEDED\)/ {
                for (i = 1; i <= NF; i++) {
                    if ($i ~ /^\[.*\]$/) { gsub(/[\[\]]/, "", $i); print $i; break }
                }
            }
        '
    elif command -v objdump >/dev/null 2>&1; then
        objdump -p "$file" 2>/dev/null | awk '$1 == "NEEDED" { print $2 }'
    else
        return 1
    fi | sort -u
}

_elf_find_library() {
    local soname="$1" root="$2" origin="$3" d p
    for d in "$origin" "$root/lib" "$root/usr/lib" "$root/lib64" "$root/usr/lib64"; do
        [[ -n "$d" && -f "$d/$soname" ]] && { printf '%s\n' "$d/$soname"; return 0; }
    done
    if command -v ldconfig >/dev/null 2>&1; then
        p="$(ldconfig -p 2>/dev/null | awk -v n="$soname" '$1 == n { print $NF; exit }')"
        [[ -n "$p" && -f "$p" ]] && { printf '%s\n' "$p"; return 0; }
    fi
    local -a dirs=(/lib /usr/lib /lib64 /usr/lib64 /usr/local/lib)
    shopt -s nullglob
    dirs+=(/lib/*-linux-gnu /usr/lib/*-linux-gnu)
    shopt -u nullglob
    for d in "${dirs[@]}"; do
        [[ -f "$d/$soname" ]] && { printf '%s\n' "$d/$soname"; return 0; }
    done
    return 1
}

bundle_elf_libraries() {
    local root_dir="${1:-}"
    # shellcheck disable=SC2034
    local bin_rel="${2:-}"
    local lib_dest
    [[ -n "$root_dir" && -d "$root_dir" ]] || {
        error "Invalid payload directory for ELF bundling: ${root_dir:-<empty>}"
        return 1
    }
    lib_dest="$root_dir/lib"
    mkdir -p -- "$lib_dest" || return 1

    local -a queue=()
    local -A queued=() seen=()
    local f soname path bname idx=0 needed
    while IFS= read -r -d '' f; do
        queue+=("$f")
        queued["$f"]=1
    done < <(find "$root_dir" -xdev -type f \( -perm -0100 -o -name '*.so' -o -name '*.so.*' \) -print0 2>/dev/null)

    while (( idx < ${#queue[@]} )); do
        f="${queue[$idx]}"
        idx=$((idx + 1))
        [[ "$(head -c 4 -- "$f" 2>/dev/null)" == $'\x7fELF' ]] || continue
        needed="$(_elf_needed_sonames "$f")" || {
            error "Cannot read ELF dependencies of '$f' (readelf or objdump required)."
            return 1
        }
        while IFS= read -r soname; do
            [[ -n "$soname" ]] || continue
            if [[ "$soname" =~ ^(ld-linux|ld-musl|libc\.so|libm\.so|libpthread\.so|libdl\.so|librt\.so|libresolv\.so|libutil\.so|libnss_|libGL|libEGL|libGLX|libGLdispatch|libdrm|libvulkan|libX11|libxcb|libXau|libasound|libpulse|libpipewire|libwayland) ]]; then
                continue
            fi
            [[ -n "${seen[$soname]:-}" ]] && continue
            seen[$soname]=1
            path="$(_elf_find_library "$soname" "$root_dir" "$(dirname -- "$f")")" || {
                error "Could not resolve ELF dependency '$soname' needed by '$f'."
                return 1
            }
            bname="$(basename -- "$path")"
            if [[ "$path" != "$lib_dest/$bname" && ! -e "$lib_dest/$bname" ]]; then
                cp -L -- "$path" "$lib_dest/$bname" || {
                    error "Could not bundle library '$path' needed by '$f'."
                    return 1
                }
            fi
            if [[ -z "${queued["$lib_dest/$bname"]:-}" ]]; then
                queue+=("$lib_dest/$bname")
                queued["$lib_dest/$bname"]=1
            fi
        done <<< "$needed"
    done
    return 0
}

appimage_squashfs_offset() {
    local f="$1" hdr shoff shentsize shnum
    hdr="$(readelf -h "$f" 2>/dev/null)" || return 1
    shoff="$(sed -nE 's/^ *Start of section headers: *([0-9]+).*/\1/p' <<< "$hdr" | head -n1)"
    shentsize="$(sed -nE 's/^ *Size of section headers: *([0-9]+).*/\1/p' <<< "$hdr" | head -n 1)"
    shnum="$(sed -nE 's/^ *Number of section headers: *([0-9]+).*/\1/p' <<< "$hdr" | head -n 1)"
    [[ "$shoff" =~ ^[0-9]+$ && "$shentsize" =~ ^[0-9]+$ && "$shnum" =~ ^[0-9]+$ ]] || return 1
    echo $((shoff + shentsize * shnum))
}

_extract_zip_safely() {
    local src="$1" dest="$2"
    if command -v python3 >/dev/null 2>&1; then
        python3 - "$src" "$dest" <<'PY'
import os
import pathlib
import stat
import sys
import zipfile

archive, destination = sys.argv[1], os.path.realpath(sys.argv[2])
os.makedirs(destination, exist_ok=True)
max_files = int(os.environ.get("ULPM_ARCHIVE_MAX_FILES", "100000"))
max_bytes = int(os.environ.get("ULPM_ARCHIVE_MAX_BYTES", str(8 * 1024**3)))

def safe_target(name):
    name = name.replace("\\", "/")
    path = pathlib.PurePosixPath(name)
    if (not name or "\x00" in name or path.is_absolute()
        or any(part in ("", ".", "..") for part in path.parts)
        or (len(name) > 1 and name[1] == ":")):
        raise ValueError("unsafe ZIP path: " + repr(name))
    target = os.path.realpath(os.path.join(destination, *path.parts))
    if target != destination and not target.startswith(destination + os.sep):
        raise ValueError("ZIP entry escapes destination: " + name)
    return target

try:
    with zipfile.ZipFile(archive) as zf:
        entries = zf.infolist()
        if len(entries) > max_files:
            raise ValueError("archive contains too many files")
        total_size = sum(item.file_size for item in entries)
        if total_size > max_bytes:
            raise ValueError("archive exceeds configured extraction limits")
        prepared = []
        for item in entries:
            target = safe_target(item.filename.rstrip("/"))
            mode = (item.external_attr >> 16) & 0xffff
            kind = stat.S_IFMT(mode)
            if stat.S_ISLNK(mode) or (kind and kind not in (stat.S_IFREG, stat.S_IFDIR)):
                raise ValueError("symlink/special ZIP entry is forbidden: " + item.filename)
            prepared.append((item, target, mode))
        for item, target, mode in prepared:
            if item.is_dir():
                os.makedirs(target, exist_ok=True)
        written_total = 0
        for item, target, mode in prepared:
            if item.is_dir():
                continue
            os.makedirs(os.path.dirname(target), exist_ok=True)
            current = os.path.dirname(target)
            while current != destination and current.startswith(destination + os.sep):
                if os.path.islink(current):
                    raise ValueError("symlink ancestor in extraction path: " + current)
                current = os.path.dirname(current)
            if os.path.lexists(target):
                if os.path.isdir(target) and not os.path.islink(target):
                    raise ValueError("file conflicts with existing directory: " + item.filename)
                os.unlink(target)
            fd = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            try:
                with os.fdopen(fd, "wb") as out, zf.open(item, "r") as inp:
                    while True:
                        chunk = inp.read(1024 * 1024)
                        if not chunk:
                            break
                        written_total += len(chunk)
                        if written_total > max_bytes:
                            raise ValueError("actual ZIP expansion exceeds configured size limit")
                        out.write(chunk)
                if mode:
                    os.chmod(target, (mode & 0o777) & ~0o6000)
            except Exception:
                try:
                    os.unlink(target)
                except OSError:
                    pass
                raise
except Exception as exc:
    print("Safe ZIP extraction failed: {}".format(exc), file=sys.stderr)
    sys.exit(1)
PY
    else
        error "Safe ZIP extraction requires python3; refusing the unbounded unzip fallback."
        return 1
    fi
}

extract_any_payload() {
    local src="${1:-}" dest="${2:-}"
    [[ -n "$src" && -n "$dest" ]] || {
        error "extract_any_payload requires source and destination."
        return 1
    }
    [[ -e "$src" ]] || {
        error "Source target does not exist: $src"
        return 1
    }
    mkdir -p -- "$dest" || return 1

    if [[ -d "$src" ]]; then
        cp -a -- "$src/." "$dest/"
    elif [[ "$src" =~ \.(appimage|AppImage)$ ]]; then
        check_dependencies unsquashfs || return 1
        local extracted=false app_size max_app listing nfiles total max_files max_bytes
        max_app="${ULPM_APPIMAGE_MAX_BYTES:-8589934592}"
        [[ "$max_app" =~ ^[0-9]+$ ]] && (( max_app > 0 )) || max_app=8589934592
        app_size="$(stat -c '%s' -- "$src" 2>/dev/null || printf '0')"
        if [[ ! "$app_size" =~ ^[0-9]+$ ]] || (( app_size > max_app )); then
            error "AppImage exceeds the ${max_app}-byte limit: $src"
            return 1
        fi
        max_files="${ULPM_ARCHIVE_MAX_FILES:-100000}"
        max_bytes="${ULPM_ARCHIVE_MAX_BYTES:-8589934592}"
        listing="$(unsquashfs -ll "$src" 2>/dev/null)" || {
            error "Could not list the AppImage payload: $src"
            return 1
        }
        read -r nfiles total < <(awk 'NR > 1 {n++; sum += $3} END {print n + 0, sum + 0}' <<< "$listing")
        if (( nfiles > max_files || total > max_bytes )); then
            error "AppImage payload exceeds extraction limits (${nfiles} files, ${total} bytes)."
            return 1
        fi

        if command -v readelf >/dev/null 2>&1; then
            local sq_off
            if sq_off="$(appimage_squashfs_offset "$src")"; then
                if unsquashfs -f -no-progress -d "$dest/squashfs-root" -o "$sq_off" "$src" >/dev/null 2>&1; then
                    extracted=true
                fi
            fi
        fi

        if [[ "$extracted" != "true" ]]; then
            unsquashfs -f -no-progress -d "$dest/squashfs-root" "$src" >/dev/null 2>&1 && extracted=true
        fi

        if [[ "$extracted" != "true" && "${ULPM_ALLOW_APPIMAGE_EXEC:-0}" == "1" ]]; then
            warn "Extracting AppImage using host runtime fallback..."
            (cd "$dest" && "$src" --appimage-extract >/dev/null 2>&1) && extracted=true
        fi

        if [[ "$extracted" != "true" ]]; then
            error "Safe AppImage extraction failed. Enable ULPM_ALLOW_APPIMAGE_EXEC=1 only if you trust this binary."
            return 1
        fi

        if [[ -d "$dest/squashfs-root" ]]; then
            cp -a -- "$dest/squashfs-root/." "$dest/" || return 1
            rm -rf -- "$dest/squashfs-root"
        fi
    elif [[ "$src" =~ \.deb$ ]]; then
        if declare -F _deb_extract_archive >/dev/null 2>&1; then
            _deb_extract_archive "$src" "$dest" || return 1
        elif command -v dpkg-deb >/dev/null 2>&1; then
            dpkg-deb -x "$src" "$dest" || return 1
        else
            error "Extraction failed: no bounded .deb extractor is available (dpkg-deb or the ULPM deb module)."
            return 1
        fi
    elif [[ "$src" =~ \.tar(\..*)?$|\.tgz$ ]]; then
        if command -v python3 >/dev/null 2>&1; then
            python3 - "$src" "$dest" <<'PY' || return 1
import os
import pathlib
import stat
import sys
import tarfile

archive, destination = sys.argv[1], os.path.realpath(sys.argv[2])
os.makedirs(destination, exist_ok=True)
max_files = int(os.environ.get("ULPM_ARCHIVE_MAX_FILES", "100000"))
max_bytes = int(os.environ.get("ULPM_ARCHIVE_MAX_BYTES", str(8 * 1024**3)))

def safe_target(name):
    name = name.replace("\\", "/")
    path = pathlib.PurePosixPath(name)
    if (not name or "\x00" in name or path.is_absolute()
        or any(part in ("", ".", "..") for part in path.parts)
        or (len(name) > 1 and name[1] == ":")):
        raise ValueError("unsafe TAR path: " + repr(name))
    target = os.path.realpath(os.path.join(destination, *path.parts))
    if target != destination and not target.startswith(destination + os.sep):
        raise ValueError("TAR entry escapes destination: " + name)
    return target

def check_parent(target):
    current = os.path.dirname(target)
    while current != destination and current.startswith(destination + os.sep):
        if os.path.islink(current):
            raise ValueError("symlink ancestor in extraction path: " + current)
        current = os.path.dirname(current)

try:
    with tarfile.open(archive, "r:*") as tf:
        members = tf.getmembers()
        if len(members) > max_files:
            raise ValueError("archive contains too many files")
        for member in members:
            target = safe_target(member.name.rstrip("/"))
            if member.isdir():
                check_parent(target)
                if os.path.islink(target):
                    raise ValueError("directory entry is a symlink: " + member.name)
                os.makedirs(target, exist_ok=True)
            elif member.isfile():
                check_parent(target)
                os.makedirs(os.path.dirname(target), exist_ok=True)
                if os.path.lexists(target):
                    if os.path.isdir(target) and not os.path.islink(target):
                        raise ValueError("file conflicts with directory: " + member.name)
                    os.unlink(target)
                written = 0
                fd = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
                try:
                    with os.fdopen(fd, "wb") as out, tf.extractfile(member) as inp:
                        while True:
                            chunk = inp.read(1024 * 1024)
                            if not chunk:
                                break
                            written += len(chunk)
                            if written > max_bytes:
                                raise ValueError("TAR expansion exceeds configured size limit")
                            out.write(chunk)
                    os.chmod(target, (member.mode & 0o777) & ~0o6000)
                except Exception:
                    try:
                        os.unlink(target)
                    except OSError:
                        pass
                    raise
            else:
                raise ValueError("symlink/special TAR entry is forbidden: " + member.name)
except Exception as exc:
    print("Safe TAR extraction failed: {}".format(exc), file=sys.stderr)
    sys.exit(1)
PY
        else
            error "Safe TAR extraction requires python3; refusing the unbounded tar fallback."
            return 1
        fi
        chmod -R u+w -- "$dest" 2>/dev/null || true
    elif [[ "$src" =~ \.zip$ ]]; then
        _extract_zip_safely "$src" "$dest"
    else
        error "Unsupported source format: $src"
        return 1
    fi
}

_is_executable_payload() {
    local target="$1"
    [[ -f "$target" && -x "$target" ]] || return 1

    if command -v file >/dev/null 2>&1; then
        file -b "$target" 2>/dev/null | grep -qiE 'ELF.*(executable|shared object)|script'
        return $?
    fi

    local first_bytes
    first_bytes="$(head -c 16 -- "$target" 2>/dev/null || true)"
    if [[ "$first_bytes" == $'\x7fELF'* ]]; then
        return 0
    fi
    if [[ "$first_bytes" =~ ^[[:space:]]*\#! ]]; then
        return 0
    fi
    return 1
}

normalize_tree_for_reproducibility() {
    local dir="$1"
    [[ -d "$dir" ]] || return 0
    local fixed_epoch="${SOURCE_DATE_EPOCH:-0}"

    find "$dir" -exec touch -h -d "@$fixed_epoch" {} + 2>/dev/null || \
    find "$dir" -exec touch -h -t 197001010000.00 {} + 2>/dev/null || true

    find "$dir" -type d -exec chmod 0755 {} + 2>/dev/null || true
    find "$dir" -type f -perm -0100 -exec chmod 0755 {} + 2>/dev/null || true
    find "$dir" -type f ! -perm -0100 -exec chmod 0644 {} + 2>/dev/null || true
}

# ------------------------------------------------------------------------------
# Factored SquashFS Creation & Cryptographic Sealing Helper
# ------------------------------------------------------------------------------

_pack_and_seal() {
    local stage_dir="$1"
    local out_lpk="$2"
    local zstd_level="$3"

    normalize_tree_for_reproducibility "$stage_dir"

    log "Generating deterministic SquashFS archive ($out_lpk)..."
    rm -f -- "$out_lpk"

    local mkfs_epoch="${SOURCE_DATE_EPOCH:-0}"
    local mksq_args=(
        "$stage_dir"
        "$out_lpk"
        -comp zstd
        -Xcompression-level "$zstd_level"
        -noappend
        -all-root
        -mkfs-time "$mkfs_epoch"
        -no-xattrs
        -quiet
    )
    if mksquashfs -help 2>&1 | grep -q -- '-reproducible'; then
        mksq_args+=(-reproducible)
    fi

    if ! mksquashfs "${mksq_args[@]}"; then
        error "Failed to create SquashFS archive."
        rm -f -- "$out_lpk"
        return 1
    fi

    log "Sealing package with Ed25519 signature..."
    if ! cmd_sign "$out_lpk" ""; then
        error "Package created but cryptographic signature failed: $out_lpk"
        rm -f -- "$out_lpk"
        return 1
    fi

    return 0
}

cmd_pack() {
    local no_scan=false
    local shared_runtime=false
    local runtime_ref=""
    local compat_profile=""
    local provenance_json="null"
    local dependencies_json='[]'
    [[ "${ULPM_NO_SCAN:-0}" == "1" ]] && no_scan=true

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --no-scan|--fast)
                no_scan=true
                export ULPM_NO_SCAN=1
                shift
                ;;
            --shared)
                shared_runtime=true
                shift
                ;;
            --compat)
                if [[ -n "${2:-}" ]]; then
                    compat_profile="$2"
                    shift 2
                else
                    error "--compat requires a profile name (desktop-compat, gaming)."
                    return 1
                fi
                ;;
            --provenance)
                if [[ -n "${2:-}" ]] && jq -e 'type == "object"' <<< "$2" >/dev/null 2>&1; then
                    provenance_json="$2"
                    shift 2
                else
                    error "--provenance requires a JSON object."
                    return 1
                fi
                ;;
            --runtime)
                if [[ -n "${2:-}" ]]; then
                    runtime_ref="$2"
                    shift 2
                else
                    error "--runtime requires a runtime identifier."
                    return 1
                fi
                ;;
            --dependency|--depends)
                if [[ -n "${2:-}" ]]; then
                    local dep_arg="$2"
                    if [[ "$dep_arg" =~ ^([A-Za-z0-9_][A-Za-z0-9._-]*)(>=|<=|==|=|>|<)([A-Za-z0-9.+_~-]+)$ ]]; then
                        local dep_op="${BASH_REMATCH[2]}"
                        [[ "$dep_op" == "==" ]] && dep_op="="
                        dependencies_json="$(jq -c --arg id "${BASH_REMATCH[1]}" --arg version "${dep_op}${BASH_REMATCH[3]}" \
                            '. + [{id:$id, version:$version}]' <<< "$dependencies_json")" || return 1
                    elif [[ "$dep_arg" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ && "$dep_arg" != *..* ]]; then
                        dependencies_json="$(jq -c --arg id "$dep_arg" '. + [$id]' <<< "$dependencies_json")" || return 1
                    else
                        error "Invalid dependency '$dep_arg'; use ID or ID>=VERSION."
                        return 2
                    fi
                    shift 2
                else
                    error "--dependency requires a package ID."
                    return 1
                fi
                ;;
            --)
                shift
                break
                ;;
            *)
                break
                ;;
        esac
    done

    local src="${1:-}"
    local raw_name="${2:-}"
    local out_lpk="${3:-}"
    local ver="${4:-1.0.0}"

    [[ -n "$src" ]] || {
        error "Usage: ulpm pack [--no-scan] [--shared] [--runtime <id>] [--compat <profile>] [--provenance <json>] [--dependency <id>] <source> [name] [out.lpk] [version]"
        return 1
    }
    [[ -e "$src" ]] || {
        error "Source target does not exist: $src"
        return 1
    }
    src="$(realpath -- "$src")" || {
        error "Cannot resolve source path: $src"
        return 1
    }
    if [[ "$src" =~ \.(appimage|AppImage)$ && "$provenance_json" == "null" ]]; then
        provenance_json="$(jq -cn --arg src "$src" --arg hash "$(sha256sum "$src" | awk '{print $1}')" \
            '{converter:"appimage",source:$src,upstream_sha256:$hash}')" || return 1
    fi
    check_dependencies mksquashfs jq openssl file || return 1

    local zstd_level="${ULPM_ZSTD_LEVEL:-15}"
    if ! [[ "$zstd_level" =~ ^[0-9]+$ ]] || (( zstd_level < 1 || zstd_level > 22 )); then
        error "ULPM_ZSTD_LEVEL must be an integer between 1 and 22."
        return 1
    fi

    local arch
    arch="$(normalize_arch_name "$(detect_arch)")" || arch="amd64"

    local cache_base build_stage
    cache_base="${ULPM_CACHE_HOME:-${XDG_CACHE_HOME:-$HOME/.cache}/ulpm}"
    mkdir -p -- "$cache_base" || return 1
    build_stage="$(mktemp -d "$cache_base/pack_stage_XXXXXX")" || return 1

    _cleanup_pack_stage() {
        [[ -n "${build_stage:-}" && -d "$build_stage" ]] && rm -rf -- "$build_stage"
    }

    # ==========================================================================
    # CASE 1: PRE-STRUCTURED DIRECTORY
    # ==========================================================================
    if [[ -d "$src" ]] && [[ -f "$src/meta/manifest.json" || -f "$src/manifest.json" ]]; then
        info "Pre-structured package directory detected ($src)."

        if ! cp -a -- "$src/." "$build_stage/"; then
            _cleanup_pack_stage
            return 1
        fi

        local manifest_path="$build_stage/meta/manifest.json"
        [[ -f "$manifest_path" ]] || manifest_path="$build_stage/manifest.json"

        if [[ "$dependencies_json" != '[]' || -n "$runtime_ref" || "$shared_runtime" == true ]]; then
            local merged_manifest
            merged_manifest="$(mktemp "$cache_base/manifest.XXXXXX.json")" || { _cleanup_pack_stage; return 1; }
            jq --arg runtime "$runtime_ref" --argjson shared "$shared_runtime" --argjson deps "$dependencies_json" \
                '.dependencies = (((.dependencies // []) + $deps) | unique_by(if type == "string" then . else .id end))
                | .runtime = (if $runtime != "" then $runtime else .runtime end)
                | .shared = ((.shared // false) or $shared)' \
                "$manifest_path" > "$merged_manifest" || { rm -f -- "$merged_manifest"; _cleanup_pack_stage; return 1; }
            cat -- "$merged_manifest" > "$manifest_path" || { rm -f -- "$merged_manifest"; _cleanup_pack_stage; return 1; }
            rm -f -- "$merged_manifest"
        fi

        if [[ -n "$compat_profile" ]]; then
            local compat_json merged_compat
            compat_json="$(_ulpm_compat_profile_json "$compat_profile")" || { _cleanup_pack_stage; return 1; }
            merged_compat="$(mktemp "$cache_base/manifest_compat.XXXXXX.json")" || { _cleanup_pack_stage; return 1; }
            jq --arg profile "$compat_profile" --argjson prof "$compat_json" \
                '.compat_profile = $profile
                | .permissions = (((.permissions // {}) * $prof))' \
                "$manifest_path" > "$merged_compat" || { rm -f -- "$merged_compat"; _cleanup_pack_stage; return 1; }
            cat -- "$merged_compat" > "$manifest_path" || { rm -f -- "$merged_compat"; _cleanup_pack_stage; return 1; }
            rm -f -- "$merged_compat"
        fi
        if [[ "$provenance_json" != "null" ]]; then
            local prov_tmp
            prov_tmp="$(mktemp "$cache_base/manifest_prov.XXXXXX.json")" || { _cleanup_pack_stage; return 1; }
            if ! jq --argjson prov "$provenance_json" '.provenance = $prov' "$manifest_path" > "$prov_tmp"; then
                rm -f -- "$prov_tmp"
                _cleanup_pack_stage
                return 1
            fi
            if ! cat -- "$prov_tmp" > "$manifest_path"; then
                rm -f -- "$prov_tmp"
                _cleanup_pack_stage
                return 1
            fi
            rm -f -- "$prov_tmp"
            rm -f -- "$prov_tmp"
        fi
        validate_manifest "$manifest_path" || { _cleanup_pack_stage; return 1; }

        local app_name pkg_type
        app_name="$(jq -r '.name // .id // empty' "$manifest_path" 2>/dev/null || true)"
        pkg_type="$(jq -r '.type // .kind // empty' "$manifest_path" 2>/dev/null || true)"
        app_name="${raw_name:-${app_name:-$(basename "$src")}}"
        app_name="${app_name#io.lpk.}"
        app_name="$(printf '%s' "$app_name" | tr -cd 'a-zA-Z0-9._-')"

        out_lpk="${out_lpk:-${app_name}_${arch}.lpk}"
        [[ "$out_lpk" == *.lpk ]] || out_lpk="${out_lpk}.lpk"
        local out_parent
        out_parent="$(dirname -- "$out_lpk")"
        mkdir -p -- "$out_parent" || { _cleanup_pack_stage; return 1; }
        out_lpk="$(realpath -m -- "$out_lpk")" || { _cleanup_pack_stage; return 1; }

        local staged_root="$build_stage"
        [[ -d "$build_stage/root" ]] && staged_root="$build_stage/root"
        local structural_rootfs=false
        _pack_is_rootfs_structure "$staged_root" && structural_rootfs=true
        local resolved_type
        resolved_type="$(_pack_resolve_type "$pkg_type" "$structural_rootfs")" || {
            _cleanup_pack_stage
            return 1
        }
        local is_system_rootfs=false
        if [[ "$resolved_type" == "rootfs" ]]; then
            _pack_prepare_rootfs_mountpoints "$staged_root" || { _cleanup_pack_stage; return 1; }
            is_system_rootfs=true
        fi

        if [[ "$no_scan" == "true" || "$is_system_rootfs" == "true" || "${ULPM_NO_SCAN:-0}" == "1" ]]; then
            info "RootFS / Recalbox or fast-mode: skipping library scan."
        else
            local target_payload="$build_stage"
            [[ -d "$build_stage/root" ]] && target_payload="$build_stage/root"
            bundle_elf_libraries "$target_payload" ""
        fi

        if ! _pack_and_seal "$build_stage" "$out_lpk" "$zstd_level"; then
            _cleanup_pack_stage
            return 1
        fi

        info "Pack complete (Pre-structured): $out_lpk"
        _cleanup_pack_stage
        return 0
    fi

    # ==========================================================================
    # CASE 2: RAW DIRECTORY OR ARCHIVE (Assembly mode Schema v5)
    # ==========================================================================
    local base app_name app_id
    base="$(basename -- "$src")"
    base="${base%%.*}"
    app_name="${raw_name:-$base}"
    app_name="${app_name#io.lpk.}"
    app_name="$(printf '%s' "$app_name" | tr -cd 'a-zA-Z0-9._-')"
    [[ -n "$app_name" ]] || {
        error "Application name is empty or contains invalid characters."
        _cleanup_pack_stage
        return 1
    }
    [[ "$ver" =~ ^[A-Za-z0-9.+_:~-]+$ ]] || {
        error "Invalid version string: $ver"
        _cleanup_pack_stage
        return 1
    }

    app_id="io.lpk.${app_name,,}"
    out_lpk="${out_lpk:-${app_name}_${arch}.lpk}"
    [[ "$out_lpk" == *.lpk ]] || out_lpk="${out_lpk}.lpk"
    local out_parent
    out_parent="$(dirname -- "$out_lpk")"
    mkdir -p -- "$out_parent" || { _cleanup_pack_stage; return 1; }
    out_lpk="$(realpath -m -- "$out_lpk")" || { _cleanup_pack_stage; return 1; }

    mkdir -p -- "$build_stage/meta" "$build_stage/root" || { _cleanup_pack_stage; return 1; }

    log "Extracting assets from $src..."
    extract_any_payload "$src" "$build_stage/root" || { _cleanup_pack_stage; return 1; }

    # Rootfs detection must run on the extracted tree, never on an empty stage.
    local is_rootfs_payload=false
    if _pack_is_rootfs_structure "$build_stage/root"; then
        is_rootfs_payload=true
        info "RootFS payload detected (etc/ + usr/ or Recalbox)."
        _pack_prepare_rootfs_mountpoints "$build_stage/root" || { _cleanup_pack_stage; return 1; }
    fi

    local detected_exec="" f
    # [ULPM v6.1] Absolute priority: launch.sh inside a rootfs
    if [[ "$is_rootfs_payload" == "true" ]]; then
        local cand_launch
        for cand_launch in "usr/bin/launch.sh" "bin/launch.sh"; do
            if [[ -x "$build_stage/root/$cand_launch" && ! -d "$build_stage/root/$cand_launch" ]]; then
                detected_exec="$cand_launch"
                break
            fi
        done
    fi
    if [[ -z "$detected_exec" ]]; then
        if [[ -x "$build_stage/root/AppRun" && ! -d "$build_stage/root/AppRun" ]]; then
            detected_exec="AppRun"
        elif [[ -x "$build_stage/root/bin/main" && ! -d "$build_stage/root/bin/main" ]]; then
            detected_exec="bin/main"
        elif [[ -x "$build_stage/root/main" && ! -d "$build_stage/root/main" ]]; then
            detected_exec="main"
        elif [[ -x "$build_stage/root/bin/$app_name" && ! -d "$build_stage/root/bin/$app_name" ]]; then
            detected_exec="bin/$app_name"
        elif [[ -x "$build_stage/root/usr/bin/$app_name" && ! -d "$build_stage/root/usr/bin/$app_name" ]]; then
            detected_exec="usr/bin/$app_name"
        else
            local scan_list
            scan_list="$(mktemp "${ULPM_CACHE_HOME:-/tmp}/exec_scan.XXXXXX")" || { _cleanup_pack_stage; return 1; }
            find "$build_stage/root" -xdev -maxdepth 4 -type f \( -perm -0100 -o -perm -0111 \) -print0 2>/dev/null > "$scan_list"
            while IFS= read -r -d '' f; do
                if _is_executable_payload "$f"; then
                    detected_exec="${f#"$build_stage/root/"}"
                    break
                fi
            done < "$scan_list"
            rm -f -- "$scan_list"
        fi
    fi

    if [[ -z "$detected_exec" ]]; then
        error "No executable binary or entrypoint identified in payload."
        _cleanup_pack_stage
        return 1
    fi
    info "Detected entrypoint: $detected_exec"

    if [[ "$is_rootfs_payload" == "true" ]]; then
        info "RootFS payload: skipping dynamic library bundling."
    elif [[ "$no_scan" != "true" && "${ULPM_NO_SCAN:-0}" != "1" ]]; then
        bundle_elf_libraries "$build_stage/root" "$detected_exec" || {
            _cleanup_pack_stage
            return 1
        }
    else
        info "Skipping dynamic library scan."
    fi

    # [ULPM v6.1] RootFS: exec must be absolute (rootfs is bound to / in bwrap)
    local exec_field="$detected_exec"
    if [[ "$is_rootfs_payload" == "true" && -n "$exec_field" && "$exec_field" != /* ]]; then
        exec_field="/$exec_field"
    fi
    local pkg_type="app"
    [[ "$is_rootfs_payload" == "true" ]] && pkg_type="rootfs"

    local permissions_json
    permissions_json="$(_ulpm_pack_permissions "$compat_profile")" || { _cleanup_pack_stage; return 1; }

    local format_version="${ULPM_FORMAT_VERSION:-5}"
    jq -n \
        --argjson fv "$format_version" \
        --arg id "$app_id" \
        --arg name "$app_name" \
        --arg ver "$ver" \
        --arg arch "$arch" \
        --arg exec "$exec_field" \
        --arg pkg_type "$pkg_type" \
        --arg runtime "$runtime_ref" \
        --arg compat "$compat_profile" \
        --argjson shared "$shared_runtime" \
        --argjson dependencies "$dependencies_json" \
        --argjson perms "$permissions_json" \
        --argjson provenance "$provenance_json" \
        '{
            format_version: $fv,
            id: $id,
            name: $name,
            version: $ver,
            arch: $arch,
            type: $pkg_type,
            exec: $exec,
            launch: { mode: "auto" },
            runtime: (if $runtime != "" then $runtime else null end),
            compat_profile: (if $compat != "" then $compat else null end),
            dependencies: $dependencies,
            shared: $shared,
            permissions: $perms
        } + (if $provenance == null then {} else {provenance: $provenance} end)' > "$build_stage/meta/manifest.json" || {
            error "Failed to write Schema v5 manifest."
            _cleanup_pack_stage
            return 1
        }

    validate_manifest "$build_stage/meta/manifest.json" || { _cleanup_pack_stage; return 1; }

    if ! _pack_and_seal "$build_stage" "$out_lpk" "$zstd_level"; then
        _cleanup_pack_stage
        return 1
    fi

    info "Pack complete: $out_lpk"
    _cleanup_pack_stage
    return 0
}

# ------------------------------------------------------------------------------
# Package Manifest Reader & Package Inspection (Dual Support v5.3 / v6.0)
# ------------------------------------------------------------------------------

read_package_manifest() {
    local package="${1:-}" cap tmp manifest=""
    check_dependencies unsquashfs jq || return 1
    cap="$(_ulpm_manifest_cap)"
    tmp="$(mktemp "${TMPDIR:-/tmp}/ulpm-manifest.XXXXXX")" || return 1
    if ulpm_read_member_capped "$package" meta/manifest.json "$cap" "$tmp"; then
        manifest="$(cat -- "$tmp")"
    elif ulpm_read_member_capped "$package" lpk.json "$cap" "$tmp"; then
        manifest="$(cat -- "$tmp")"
    else
        rm -f -- "$tmp"
        return 1
    fi
    rm -f -- "$tmp"
    jq -e 'type == "object"' <<< "$manifest" >/dev/null 2>&1 || return 1
    printf '%s\n' "$manifest"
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

    manifest="$(read_package_manifest "$package")" || {
        error 'Could not read package manifest.'
        return 1
    }
    manifest_validate_json "$manifest" >/dev/null || return 1
    if jq -e 'has("provenance")' <<< "$manifest" >/dev/null 2>&1; then
        while IFS= read -r _prov_line; do [[ -n "$_prov_line" ]] && warn "$_prov_line"; done < <(manifest_provenance_summary "$manifest")
    fi
    printf '%s\n' "$manifest" | jq .
}