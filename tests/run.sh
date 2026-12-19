#!/usr/bin/env bash
# ==============================================================================
# ULPM lightweight test suite (no external test framework required)
# ==============================================================================
set -Eeuo pipefail
export NO_COLOR=1

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
TEST_TMP="$(mktemp -d "${TMPDIR:-/tmp}/ulpm-tests.XXXXXX")"
trap 'rm -rf -- "$TEST_TMP"' EXIT

export HOME="$TEST_TMP/home"
export XDG_CONFIG_HOME="$HOME/.config"
export XDG_DATA_HOME="$HOME/.local/share"
export XDG_CACHE_HOME="$HOME/.cache"
export XDG_STATE_HOME="$HOME/.local/state"
mkdir -p "$HOME"

export ULPM_LIB_DIR="$ROOT_DIR/lib"
export ULPM_DATA_HOME="$XDG_DATA_HOME/ulpm"
export ULPM_CONFIG_HOME="$XDG_CONFIG_HOME/ulpm"
export ULPM_CACHE_HOME="$XDG_CACHE_HOME/ulpm"
export ULPM_STATE_HOME="$XDG_STATE_HOME/ulpm"
export ULPM_APPS_DIR="$ULPM_DATA_HOME/apps"
export ULPM_KEYS_DIR="$ULPM_CONFIG_HOME/keys"
export ULPM_DB="$ULPM_DATA_HOME/installed.db"
mkdir -p "$ULPM_DATA_HOME" "$ULPM_CONFIG_HOME" "$ULPM_CACHE_HOME" "$ULPM_STATE_HOME" \
    "$ULPM_APPS_DIR" "$ULPM_KEYS_DIR"

# shellcheck source=lib/utils.sh
source "$ULPM_LIB_DIR/utils.sh"
# shellcheck source=lib/crypto.sh
source "$ULPM_LIB_DIR/crypto.sh"
# shellcheck source=lib/sandbox.sh
source "$ULPM_LIB_DIR/sandbox.sh"
# shellcheck source=lib/manage.sh
source "$ULPM_LIB_DIR/manage.sh"
# shellcheck source=lib/deps.sh
source "$ULPM_LIB_DIR/deps.sh"
# shellcheck source=lib/transaction.sh
source "$ULPM_LIB_DIR/transaction.sh"


TESTS=0
FAILURES=0
SKIPPED=0

pass() {
    TESTS=$((TESTS + 1))
    printf 'ok %d - %s\n' "$TESTS" "$1"
}

fail() {
    TESTS=$((TESTS + 1))
    FAILURES=$((FAILURES + 1))
    printf 'not ok %d - %s\n' "$TESTS" "$1" >&2
}

skip() {
    TESTS=$((TESTS + 1))
    SKIPPED=$((SKIPPED + 1))
    printf 'ok %d - # SKIP %s\n' "$TESTS" "$1"
}

assert_true() {
    local label="$1"
    shift
    if "$@"; then pass "$label"; else fail "$label"; fi
}

assert_false() {
    local label="$1"
    shift
    if "$@"; then fail "$label"; else pass "$label"; fi
}

assert_eq() {
    local label="$1" expected="$2" actual="$3"
    if [[ "$expected" == "$actual" ]]; then
        pass "$label"
    else
        fail "$label (expected '$expected', got '$actual')"
    fi
}

# Identifier validation
for bad_name in '' '.' '..' 'a/b' 'a|b' '-unsafe' $'a\nb'; do
    assert_false "reject unsafe app name '${bad_name//$'\n'/\\n}'" is_safe_app_name "$bad_name"
done
assert_true "accept normal app name" is_safe_app_name "firefox-esr"

# Sandbox fail-closed policy
assert_false "refuse unsandboxed execution by default" \
    env ULPM_UNSAFE_NO_SANDBOX=0 bash -c "source '$ULPM_LIB_DIR/utils.sh'; source '$ULPM_LIB_DIR/sandbox.sh'; _ulpm_refuse_unsandboxed test >/dev/null 2>&1"
assert_true "allow explicit unsafe override" \
    env ULPM_UNSAFE_NO_SANDBOX=1 bash -c "source '$ULPM_LIB_DIR/utils.sh'; source '$ULPM_LIB_DIR/sandbox.sh'; _ulpm_refuse_unsandboxed test >/dev/null 2>&1"

# Dependency plans: constraints are intersected and the plan is typed
write_test_repo() {
    local repo="$1" packages="$2"
    mkdir -p "$ULPM_CACHE_HOME/repos/$repo" "$ULPM_CONFIG_HOME/repos"
    jq -n --arg repo "$repo" --argjson packages "$packages" \
        '{repo:$repo, packages:$packages}' > "$ULPM_CACHE_HOME/repos/$repo/index.json"
    printf 'https://invalid.example/%s\n' "$repo" > "$ULPM_CACHE_HOME/repos/$repo/base-url"
    : > "$ULPM_CONFIG_HOME/repos/$repo.pub"
    printf '{"enabled":true}\n' > "$ULPM_CONFIG_HOME/repos/$repo.json"
}

_plan_versions() {
    _deps_resolve_plan "$@" 2>/dev/null | jq -r '"\(.id)=\(.version)"' | sort | tr '\n' ' '
}

write_test_repo t1 '[
 {"id":"app1","name":"app1","version":"1.0.0","arch":"all","file":"app1.lpk","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","dependencies":["lib1<=1.0.0"]},
 {"id":"lib1","name":"lib1","version":"1.0.0","arch":"all","file":"lib1-1.lpk","sha256":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"},
 {"id":"lib1","name":"lib1","version":"2.0.0","arch":"all","file":"lib1-2.lpk","sha256":"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"}
]'
assert_eq "dependency <= is not upgraded to the newest version" \
    "app1=1.0.0 lib1=1.0.0 " "$(_plan_versions app1)"

PLAN_FULL="$(_deps_resolve_plan app1)"
PLAN_ENTRY="$(head -n 1 <<< "$PLAN_FULL")"
assert_eq "plan entry is typed" \
    "arch constraint file id name repo sha256 version" \
    "$(jq -r 'keys | sort | join(" ")' <<< "$PLAN_ENTRY")"
assert_eq "plan entry records the selected repository" "t1" "$(jq -r '.repo' <<< "$PLAN_ENTRY")"
assert_eq "plan entry records the constraint" "<=1.0.0" "$(jq -r '.constraint' <<< "$PLAN_ENTRY")"

write_test_repo t2 '[
 {"id":"app2","name":"app2","version":"1.0.0","arch":"all","file":"app2.lpk","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","dependencies":["lib2=1.4.2"]},
 {"id":"lib2","name":"lib2","version":"1.4.2","arch":"all","file":"lib2-142.lpk","sha256":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"},
 {"id":"lib2","name":"lib2","version":"1.5.0","arch":"all","file":"lib2-150.lpk","sha256":"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"}
]'
assert_eq "exact dependency pin is honoured" "app2=1.0.0 lib2=1.4.2 " "$(_plan_versions app2)"

write_test_repo t3 '[
 {"id":"app3","name":"app3","version":"1.0.0","arch":"all","file":"app3.lpk","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","dependencies":["lib3>=1.0.0","lib3<=1.5.0"]},
 {"id":"lib3","name":"lib3","version":"1.2.0","arch":"all","file":"lib3-12.lpk","sha256":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"},
 {"id":"lib3","name":"lib3","version":"2.0.0","arch":"all","file":"lib3-20.lpk","sha256":"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"}
]'
assert_eq "two constraints on one id are intersected" "app3=1.0.0 lib3=1.2.0 " "$(_plan_versions app3)"

write_test_repo t4 '[
 {"id":"app4","name":"app4","version":"1.0.0","arch":"all","file":"app4.lpk","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","dependencies":["lib4>=2.0.0","lib4<=1.5.0"]},
 {"id":"lib4","name":"lib4","version":"1.0.0","arch":"all","file":"lib4-10.lpk","sha256":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"},
 {"id":"lib4","name":"lib4","version":"2.5.0","arch":"all","file":"lib4-25.lpk","sha256":"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"}
]'
_plan_out=""; _plan_rc=0
_plan_out="$(_deps_resolve_plan app4 2>&1)" || _plan_rc=$?
assert_eq "unsatisfiable intersection fails during resolution" "1" "$_plan_rc"
case "$_plan_out" in
    *"No compatible version of 'lib4'"*) pass "unsatisfiable intersection reports a clear diagnostic" ;;
    *) fail "unsatisfiable intersection reports a clear diagnostic (got: $_plan_out)" ;;
esac

write_test_repo alpha '[
 {"id":"app5","name":"app5","version":"1.0.0","arch":"all","file":"app5.lpk","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","dependencies":["ext5"]}
]'
write_test_repo beta '[
 {"id":"ext5","name":"ext5","version":"1.0.0","arch":"all","file":"ext5.lpk","sha256":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}
]'
_plan_out=""; _plan_rc=0
_plan_out="$(_deps_resolve_plan --repo alpha app5 2>&1)" || _plan_rc=$?
assert_eq "--repo constrains the whole dependency chain" "1" "$_plan_rc"
case "$_plan_out" in
    *alpha*) pass "--repo failure names the constrained repository" ;;
    *) fail "--repo failure names the constrained repository (got: $_plan_out)" ;;
esac

# Cryptography, trailer and publisher fingerprint
if ! command -v openssl >/dev/null 2>&1; then
    fail "openssl is required for crypto tests"
else
    if cmd_keygen testkey >/dev/null 2>&1; then
        pass "generate Ed25519 keypair"
    else
        fail "generate Ed25519 keypair"
    fi

    PAYLOAD="$TEST_TMP/payload.lpk"
    head -c 4096 /dev/urandom > "$PAYLOAD"
    cp -- "$PAYLOAD" "$TEST_TMP/unsigned.lpk"

    if cmd_sign "$PAYLOAD" "$ULPM_KEYS_DIR/testkey.priv" >/dev/null 2>&1; then
        pass "sign package trailer"
    else
        fail "sign package trailer"
    fi

    assert_true "verify signed package" verify_package "$PAYLOAD"
    assert_true "detect signature magic" has_sig_magic "$PAYLOAD"

    expected_fp="$(crypto_fingerprint "$ULPM_KEYS_DIR/testkey.pub")"
    actual_fp="$(package_publisher_fingerprint "$PAYLOAD" 2>/dev/null || true)"
    assert_eq "publisher fingerprint matches key fingerprint" "$expected_fp" "$actual_fp"

    cp -- "$PAYLOAD" "$TEST_TMP/tampered.lpk"
    printf 'X' | dd of="$TEST_TMP/tampered.lpk" bs=1 seek=10 conv=notrunc status=none 2>/dev/null
    verify_rc=0
    verify_package "$TEST_TMP/tampered.lpk" >/dev/null 2>&1 || verify_rc=$?
    assert_eq "detect tampered payload" "1" "$verify_rc"

    unsigned_rc=0
    verify_package "$TEST_TMP/unsigned.lpk" >/dev/null 2>&1 || unsigned_rc=$?
    assert_eq "detect unsigned package" "2" "$unsigned_rc"

    assert_false "no fingerprint for unsigned package" \
        package_publisher_fingerprint "$TEST_TMP/unsigned.lpk"
fi

# Issue #5: confine manifest-controlled paths
RUNTIMES_BASE="$TEST_TMP/runtimes-escape"
mkdir -p "$RUNTIMES_BASE/runtimes" \
    "$RUNTIMES_BASE/host-escape/latest/$(detect_arch)/default/usr" \
    "$RUNTIMES_BASE/runtimes/good/1.0/usr" \
    "$RUNTIMES_BASE/runtimes/org.example.runtime/1.0/$(detect_arch)/default/usr"

_run_with_runtimes() {
    env ULPM_RUNTIMES_DIR="$RUNTIMES_BASE/runtimes" \
        bash -c "source '$ULPM_LIB_DIR/utils.sh'; source '$ULPM_LIB_DIR/sandbox.sh'; $1" >/dev/null 2>&1
}

assert_false "reject runtime id traversal (..)" \
    _run_with_runtimes "resolve_shared_runtime '../host-escape' latest default"
assert_false "reject runtime id containing a slash" \
    _run_with_runtimes "resolve_shared_runtime 'org/example' latest default"
assert_false "reject absolute runtime id" \
    _run_with_runtimes "resolve_shared_runtime '/tmp/evil' latest default"
assert_false "reject runtime_abi traversal" \
    _run_with_runtimes "resolve_shared_runtime 'good' '1.0' '..'"
assert_true "accept a normal runtime identifier" \
    _run_with_runtimes "resolve_shared_runtime 'org.example.runtime' '1.0' 'default'"

PAYLOAD_MNT="$TEST_TMP/payload-mnt"
HOST_ROOT="$TEST_TMP/host-root-escape"
mkdir -p "$PAYLOAD_MNT" "$HOST_ROOT/etc" "$HOST_ROOT/usr" "$HOST_ROOT/bin"
ln -s "$HOST_ROOT" "$PAYLOAD_MNT/root"
if declare -F _ulpm_payload_root >/dev/null 2>&1; then
    assert_false "refuse payload root symlink escaping the package mount" \
        _ulpm_payload_root "$PAYLOAD_MNT"
else
    fail "payload root confinement helper is missing"
fi

PAYLOAD_MNT_OK="$TEST_TMP/payload-mnt-ok"
mkdir -p "$PAYLOAD_MNT_OK/root"
if declare -F _ulpm_payload_root >/dev/null 2>&1; then
    assert_eq "accept a real payload root inside the package mount" \
        "$PAYLOAD_MNT_OK/root" "$(_ulpm_payload_root "$PAYLOAD_MNT_OK" 2>/dev/null || true)"
else
    fail "payload root confinement helper is missing"
fi

if command -v mksquashfs >/dev/null 2>&1 && command -v unsquashfs >/dev/null 2>&1; then
    MANIFEST_STAGE="$TEST_TMP/manifest-link"
    mkdir -p "$MANIFEST_STAGE/stage/meta" "$MANIFEST_STAGE/stage/bin"
    printf '#!/bin/sh\nexit 0\n' > "$MANIFEST_STAGE/stage/bin/demo"
    chmod 755 "$MANIFEST_STAGE/stage/bin/demo"
    printf '{"id":"io.lpk.manifestlink","name":"manifestlink","version":"1.0.0","arch":"all","exec":"bin/demo"}\n' \
        > "$MANIFEST_STAGE/real-manifest.json"
    ln -s "$MANIFEST_STAGE/real-manifest.json" "$MANIFEST_STAGE/stage/meta/manifest.json"
    mksquashfs "$MANIFEST_STAGE/stage" "$MANIFEST_STAGE/pkg.lpk" -noappend -quiet >/dev/null 2>&1
    cmd_sign "$MANIFEST_STAGE/pkg.lpk" "$ULPM_KEYS_DIR/testkey.priv" >/dev/null 2>&1

    manifest_out=""
    manifest_rc=0
    manifest_out="$(ULPM_UNSAFE_NO_SANDBOX=1 lpk_run_isolated --no-gui "$MANIFEST_STAGE/pkg.lpk" 2>&1)" || manifest_rc=$?
    assert_eq "refuse a symlinked manifest before execution" "1" "$manifest_rc"
    case "$manifest_out" in
        *"symlinked package manifest"*) pass "report the symlinked manifest" ;;
        *) fail "report the symlinked manifest (got: ${manifest_out//$'\n'/ })" ;;
    esac
else
    skip "manifest symlink regression (squashfs-tools not installed)"
fi

TOCTOU_A="$TEST_TMP/toctou-a.lpk"
TOCTOU_B="$TEST_TMP/toctou-b.lpk"
head -c 2048 /dev/urandom > "$TOCTOU_A"
head -c 2048 /dev/urandom > "$TOCTOU_B"
cmd_sign "$TOCTOU_A" "$ULPM_KEYS_DIR/testkey.priv" >/dev/null 2>&1
cmd_sign "$TOCTOU_B" "$ULPM_KEYS_DIR/testkey.priv" >/dev/null 2>&1
TOCTOU_A_HASH="$(sha256sum "$TOCTOU_A" | awk '{print $1}')"
if declare -F _ulpm_private_verified_copy >/dev/null 2>&1; then
    TOCTOU_COPY="$(_ulpm_private_verified_copy "$TOCTOU_A" "$TEST_TMP/toctou-private" 2>/dev/null || true)"
    cp -- "$TOCTOU_B" "$TOCTOU_A"
    assert_eq "verified private copy is immune to source substitution" \
        "$TOCTOU_A_HASH" "$(sha256sum "$TOCTOU_COPY" 2>/dev/null | awk '{print $1}')"
else
    fail "private verified copy helper is missing"
fi

# Publisher pinning policy and database persistence
assert_true "accept first install without pin" _manage_check_publisher_pin '' 'newfp' demo
assert_true "accept unchanged pin" _manage_check_publisher_pin 'samefp' 'samefp' demo
assert_false "reject publisher key change" _manage_check_publisher_pin 'oldfp' 'newfp' demo
assert_false "reject unsigned upgrade over a pinned app" _manage_check_publisher_pin 'oldfp' '' demo
assert_true "allow explicit key rotation" \
    env ULPM_ALLOW_KEY_ROTATION=1 bash -c "source '$ULPM_LIB_DIR/utils.sh'; source '$ULPM_LIB_DIR/manage.sh'; _manage_check_publisher_pin oldfp newfp demo >/dev/null 2>&1"

DB_FILE="$TEST_TMP/installed.db"
FP="0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
assert_true "store database entry with fingerprint" \
    _db_upsert_entry "$DB_FILE" 'io.lpk.demo' 'demo' '1.0.0' 'local' "$FP"
assert_eq "read stored publisher fingerprint" "$FP" \
    "$(_db_get_publisher_fingerprint "$DB_FILE" 'io.lpk.demo' 'demo')"

printf '%s\n' 'io.lpk.legacy|legacy|0.9.0|1700000000|local' > "$TEST_TMP/legacy.db"
assert_false "legacy 5-field entry has no fingerprint" \
    _db_get_publisher_fingerprint "$TEST_TMP/legacy.db" 'io.lpk.legacy' 'legacy'

# End-to-end install: publisher pinning across an upgrade
if command -v mksquashfs >/dev/null 2>&1 && command -v unsquashfs >/dev/null 2>&1; then
    E2E_DIR="$TEST_TMP/e2e"
    mkdir -p "$E2E_DIR/apps" "$E2E_DIR/cache/tmp"
    ULPM_DB="$E2E_DIR/installed.db"
    ULPM_APPS_DIR="$E2E_DIR/apps"
    ULPM_LOCK="$E2E_DIR/installed.db.lock"
    ULPM_CACHE_HOME="$E2E_DIR/cache"
    export ULPM_DB ULPM_APPS_DIR ULPM_LOCK ULPM_CACHE_HOME

    build_test_lpk() {
        local version="$1" out="$2" stage="$E2E_DIR/stage-$1"
        mkdir -p "$stage/meta" "$stage/bin"
        printf '#!/bin/sh\necho demo\n' > "$stage/bin/demo"
        chmod 755 "$stage/bin/demo"
        printf '{"id":"io.lpk.e2e","name":"e2e-demo","version":"%s","arch":"all","exec":"bin/demo"}\n' "$version" \
            > "$stage/meta/manifest.json"
        rm -f "$out"
        mksquashfs "$stage" "$out" -noappend -quiet >/dev/null
    }

    if cmd_keygen e2e-k1 >/dev/null 2>&1 && cmd_keygen e2e-k2 >/dev/null 2>&1; then
        E2E_P1="$E2E_DIR/demo-1.0.0.lpk"
        E2E_P2="$E2E_DIR/demo-1.0.1.lpk"
        build_test_lpk 1.0.0 "$E2E_P1"
        build_test_lpk 1.0.1 "$E2E_P2"
        cmd_sign "$E2E_P1" "$ULPM_KEYS_DIR/e2e-k1.priv" >/dev/null 2>&1
        cmd_sign "$E2E_P2" "$ULPM_KEYS_DIR/e2e-k2.priv" >/dev/null 2>&1

        assert_true "e2e install signed package" cmd_install "$E2E_P1"

        if ULPM_ALLOW_KEY_ROTATION=0 cmd_install "$E2E_P2" >/dev/null 2>&1; then
            fail "e2e reject silent publisher key rotation"
        else
            pass "e2e reject silent publisher key rotation"
        fi

        if ULPM_ALLOW_KEY_ROTATION=1 cmd_install "$E2E_P2" >/dev/null 2>&1; then
            pass "e2e allow explicit publisher key rotation"
        else
            fail "e2e allow explicit publisher key rotation"
        fi

        E2E_FP2="$(package_publisher_fingerprint "$E2E_P2" 2>/dev/null || true)"
        assert_eq "e2e store rotated fingerprint in database" "$E2E_FP2" \
            "$(cut -d'|' -f6 "$ULPM_DB")"

        # Transaction fidelity: commit the planned entry, never re-select.
        TXN_DIR="$E2E_DIR/txn-plan"
        TXN_PKGS="$TXN_DIR/pkgs"
        TXN_CACHE="$TXN_DIR/cache"
        TXN_LOG="$TXN_DIR/installed.log"
        mkdir -p "$TXN_PKGS" "$TXN_CACHE/repos/r" "$TXN_DIR/apps" "$TXN_DIR/data" "$TXN_DIR/state"
        printf 'lib9-1.0.0\n' > "$TXN_PKGS/lib9.lpk"
        printf 'file://%s\n' "$TXN_PKGS" > "$TXN_CACHE/repos/r/base-url"
        TXN_HASH="$(sha256sum "$TXN_PKGS/lib9.lpk" | awk '{print $1}')"
        TXN_OK=0
        (
            export ULPM_DB="$TXN_DIR/installed.db"
            export ULPM_APPS_DIR="$TXN_DIR/apps"
            export ULPM_LOCK="$TXN_DIR/installed.db.lock"
            export ULPM_LOCK_FILE="$ULPM_LOCK"
            export ULPM_CACHE_HOME="$TXN_DIR/cache"
            export ULPM_DATA_HOME="$TXN_DIR/data"
            export ULPM_STATE_HOME="$TXN_DIR/state"
            export XDG_DATA_HOME="$TXN_DIR/data"
            export TXN_CACHE TXN_PKGS TXN_LOG TXN_HASH
            _repo_cache() { printf '%s/%s\n' "$TXN_CACHE/repos" "$1"; }
            _deps_resolve_plan() {
                jq -cn --arg h "$TXN_HASH" \
                    '{id:"lib9",name:"lib9",version:"1.0.0",arch:"all",repo:"r",file:"lib9.lpk",sha256:$h,constraint:"*"}'
            }
            _repo_fetch() { cp -- "${1#file://}" "$2"; }
            check_package_signature() { return 0; }
            read_package_manifest() { printf '{"id":"lib9","version":"1.0.0"}\n'; }
            cmd_install() { cat -- "$1" >> "$TXN_LOG"; }
            cmd_repo() { return 0; }
            ULPM_SKIP_REPO_REFRESH=1 cmd_transaction install app9 >/dev/null 2>&1
        ) && TXN_OK=1
        assert_eq "e2e transaction completes with the planned package" "1" "$TXN_OK"
        assert_eq "e2e transaction commits the planned version" "lib9-1.0.0" "$(cat "$TXN_LOG" 2>/dev/null || true)"

        if PROOT_TMP_DIR="$E2E_DIR" bash "$ROOT_DIR/bin/ulpm" run --no-gui "$E2E_P1" \
            > "$E2E_DIR/failclosed.out" 2>&1; then
            fail "e2e refuse unsandboxed execution"
        else
            pass "e2e refuse unsandboxed execution"
        fi
        if grep -q 'Refusing to execute' "$E2E_DIR/failclosed.out"; then
            pass "e2e print fail-closed diagnostic"
        else
            fail "e2e print fail-closed diagnostic"
        fi

        if PROOT_TMP_DIR="$E2E_DIR" ULPM_UNSAFE_NO_SANDBOX=1 bash "$ROOT_DIR/bin/ulpm" run --no-gui "$E2E_P1" \
            > "$E2E_DIR/unsafe.out" 2>&1; then
            pass "e2e honor explicit unsafe override"
        else
            fail "e2e honor explicit unsafe override"
        fi
        if grep -q 'demo' "$E2E_DIR/unsafe.out"; then
            pass "e2e direct execution reached application"
        else
            fail "e2e direct execution reached application"
        fi
    else
        fail "e2e generate test keypairs"
    fi
else
    skip "end-to-end install/run tests (squashfs-tools not installed)"
fi

printf '\n%d tests, %d failure(s), %d skipped\n' "$TESTS" "$FAILURES" "$SKIPPED"
(( FAILURES == 0 ))
