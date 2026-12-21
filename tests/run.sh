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
# shellcheck source=lib/permissions.sh
source "$ULPM_LIB_DIR/permissions.sh"
# shellcheck source=lib/manifest.sh
source "$ULPM_LIB_DIR/manifest.sh"
# shellcheck source=lib/sandbox.sh
source "$ULPM_LIB_DIR/sandbox.sh"
# shellcheck source=lib/run.sh
source "$ULPM_LIB_DIR/run.sh"
# shellcheck source=lib/manage.sh
source "$ULPM_LIB_DIR/manage.sh"
# shellcheck source=lib/deps.sh
source "$ULPM_LIB_DIR/deps.sh"
# shellcheck source=lib/transaction.sh
source "$ULPM_LIB_DIR/transaction.sh"
# shellcheck source=lib/stream.sh
source "$ULPM_LIB_DIR/stream.sh"

# shellcheck source=lib/pack.sh
source "$ULPM_LIB_DIR/pack.sh"
# shellcheck source=lib/deb.sh
source "$ULPM_LIB_DIR/deb.sh"

TESTS=0
PASSED=0
FAILURES=0
SKIPPED=0

pass() {
    TESTS=$((TESTS + 1))
    PASSED=$((PASSED + 1))
    printf 'ok %d - %s\n' "$TESTS" "$1"
}

fail() {
    TESTS=$((TESTS + 1))
    FAILURES=$((FAILURES + 1))
    printf 'not ok %d - %s\n' "$TESTS" "$1" >&2
}

skip() {
    TESTS=$((TESTS + 1))
    if [[ "${ULPM_REQUIRE_ALL_TESTS:-0}" == "1" ]]; then
        FAILURES=$((FAILURES + 1))
        printf 'not ok %d - required test could not run: %s\n' "$TESTS" "$1" >&2
    else
        SKIPPED=$((SKIPPED + 1))
        printf 'skip %d - %s\n' "$TESTS" "$1"
    fi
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

_make_dry_run() {
    make -n "$1" >/dev/null 2>&1
}
if command -v make >/dev/null 2>&1; then
    assert_true "make check target resolves" _make_dry_run check
    assert_true "make ci target resolves" _make_dry_run ci
else
    skip "make targets (make not installed)"
fi

assert_true "command dispatch: --version" bash "$ROOT_DIR/bin/ulpm" --version
assert_true "command dispatch: help" bash "$ROOT_DIR/bin/ulpm" help
assert_false "command dispatch: unknown command fails" \
    bash "$ROOT_DIR/bin/ulpm" definitely-not-a-command

if command -v make >/dev/null 2>&1; then
    MAKE_DESTDIR="$TEST_TMP/destdir"
    assert_true "make install succeeds" make -C "$ROOT_DIR" DESTDIR="$MAKE_DESTDIR" install
    assert_true "make install installs the binary" \
        test -f "$MAKE_DESTDIR/usr/local/share/ulpm/bin/ulpm"
    assert_true "make install installs a module" \
        test -f "$MAKE_DESTDIR/usr/local/share/ulpm/lib/utils.sh"
    assert_true "make uninstall succeeds" make -C "$ROOT_DIR" DESTDIR="$MAKE_DESTDIR" uninstall
    assert_false "make uninstall removes the installed tree" \
        test -e "$MAKE_DESTDIR/usr/local/share/ulpm"
else
    for _make_skip in 1 2 3 4 5; do
        skip "make install/uninstall (make not installed)"
    done
fi

# Identifier validation
assert_true "bin/ulpm is executable in the tree" test -x "$ROOT_DIR/bin/ulpm"
assert_true "bin/ulrm is executable in the tree" test -x "$ROOT_DIR/bin/ulrm"
assert_true "install.sh is executable in the tree" test -x "$ROOT_DIR/install.sh"
for bad_name in '' '.' '..' 'a/b' 'a|b' '-unsafe' $'a\nb'; do
    assert_false "reject unsafe app name '${bad_name//$'\n'/\\n}'" is_safe_app_name "$bad_name"
done
assert_true "accept normal app name" is_safe_app_name "firefox-esr"

# Sandbox fail-closed policy
assert_false "refuse unsandboxed execution by default" \
    env ULPM_UNSAFE_NO_SANDBOX=0 bash -c "source '$ULPM_LIB_DIR/utils.sh'; source '$ULPM_LIB_DIR/sandbox.sh'; _ulpm_refuse_unsandboxed test >/dev/null 2>&1"
assert_true "allow explicit unsafe override" \
    env ULPM_UNSAFE_NO_SANDBOX=1 bash -c "source '$ULPM_LIB_DIR/utils.sh'; source '$ULPM_LIB_DIR/sandbox.sh'; _ulpm_refuse_unsandboxed test >/dev/null 2>&1"

# D-Bus validation and the --strict ceiling
assert_true "accept a normal D-Bus rule" _ulpm_valid_dbus_rule 'org.freedesktop.portal.Desktop'
assert_true "accept a trailing D-Bus wildcard" _ulpm_valid_dbus_rule 'org.example.App.*'
assert_false "reject a D-Bus rule with spaces" _ulpm_valid_dbus_rule 'org.example App'
assert_false "reject a D-Bus rule with empty element" _ulpm_valid_dbus_rule 'org..example'
assert_false "reject a D-Bus rule smuggling an option" _ulpm_valid_dbus_rule '--bind=/tmp'
assert_false "reject a newline in a D-Bus rule" _ulpm_valid_dbus_rule $'org.example\n--own=org.evil'

assert_true "validate the manifest D-Bus rule set" \
    _ulpm_dbus_rules_valid '{"permissions":{"dbus":{"session":{"talk":["org.freedesktop.Notifications"],"own":["org.example.*"]}}}}'
assert_false "reject an invalid manifest D-Bus rule" \
    _ulpm_dbus_rules_valid '{"permissions":{"dbus":{"session":{"talk":["--bind=/tmp"]}}}}'
DBUS_ARGS="$(_ulpm_dbus_proxy_args io.lpk.demo /run/bus /tmp/proxy.sock '{"permissions":{"dbus":{"session":{"talk":["org.freedesktop.Notifications"],"own":["org.example.*"]}}}}')"
assert_true "proxy arguments include manifest talk rules" grep -Fxq -- '--talk=org.freedesktop.Notifications' <<< "$DBUS_ARGS"
assert_true "proxy arguments include manifest own rules" grep -Fxq -- '--own=org.example.*' <<< "$DBUS_ARGS"

MAX_PERMS="$(_ulpm_permissions_normalize '{"permissions":{"network":true,"gpu":true,"audio":true,"gui":true,"filesystem":{"home":"read-write","downloads":"read-write","removable":"read-write","custom":[{"path":"/tmp/ulpm-bind","mode":"read-write"}]},"devices":{"dri":true,"input":true,"hidraw":true,"usb":true,"kvm":true,"framebuffer":true},"dbus":{"system":true,"session":{"talk":["org.example.*"],"own":["org.example.*"]}},"ipc":{"shared_memory":true}}}')"
STRICT_PERMS="$(_ulpm_apply_strict_ceiling "$MAX_PERMS")"
for key in network gpu audio; do
    assert_eq "strict ceiling cuts $key" "false" "$(jq -r --arg k "$key" '.[$k]' <<< "$STRICT_PERMS")"
done
for key in dri input hidraw usb kvm framebuffer; do
    assert_eq "strict ceiling cuts device $key" "false" "$(jq -r --arg k "$key" '.devices[$k]' <<< "$STRICT_PERMS")"
done
assert_eq "strict ceiling cuts system dbus" "false" "$(jq -r '.dbus.system' <<< "$STRICT_PERMS")"
assert_eq "strict ceiling cuts session dbus rules" "0" "$(jq -r '.dbus.session.talk | length' <<< "$STRICT_PERMS")"
assert_eq "strict ceiling cuts shared memory" "false" "$(jq -r '.ipc.shared_memory' <<< "$STRICT_PERMS")"
assert_eq "strict ceiling cuts custom binds" "0" "$(jq -r '.filesystem.custom | length' <<< "$STRICT_PERMS")"
assert_eq "strict ceiling cuts removable media" "none" "$(jq -r '.filesystem.removable' <<< "$STRICT_PERMS")"
assert_eq "strict ceiling keeps Wayland-capable GUI" "true" "$(jq -r '.gui' <<< "$STRICT_PERMS")"

STRICT_BW=()
DISPLAY=:0 _ulpm_bind_gui_sockets isolated "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}" STRICT_BW false
STRICT_BW_JOINED="${STRICT_BW[*]}"
case "$STRICT_BW_JOINED" in
    *ULPM_HOST_DISPLAY*) fail "strict does not forward X11 display" ;;
    *) pass "strict does not forward X11 display" ;;
esac
STRICT_BW2=()
DISPLAY=:0 _ulpm_bind_gui_sockets isolated "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}" STRICT_BW2 true
case "${STRICT_BW2[*]}" in
    *ULPM_HOST_DISPLAY*) pass "non-strict still forwards X11 display" ;;
    *) fail "non-strict still forwards X11 display" ;;
esac

CONSENT_MIN="$(_ulpm_permissions_minimal)"
CONSENT_SHOW="$(jq -c '.dbus.session.talk=["org.example.Talk"] | .dbus.session.own=["org.freedesktop.secrets.*"] | .gui=true' <<< "$MAX_PERMS")"
CONSENT_TEXT="$(_ulpm_consent_text io.lpk.demo "$CONSENT_SHOW" "" 'abcdef0123456789' app 2>/dev/null || true)"
case "$CONSENT_TEXT" in
    *"dbus own"*) pass "consent shows own D-Bus rules" ;;
    *) fail "consent shows own D-Bus rules" ;;
esac
case "$CONSENT_TEXT" in
    *"dbus defaults"*) pass "consent shows default D-Bus grants" ;;
    *) fail "consent shows default D-Bus grants" ;;
esac
case "$CONSENT_TEXT" in
    *"publisher fingerprint"*) pass "consent shows the publisher fingerprint" ;;
    *) fail "consent shows the publisher fingerprint" ;;
esac
ROOTFS_CONSENT_TEXT="$(_ulpm_consent_text io.lpk.demo "$CONSENT_MIN" "" 'abcdef' rootfs 2>/dev/null || true)"
case "$ROOTFS_CONSENT_TEXT" in
    *"execution mode: rootfs"*) pass "consent announces rootfs execution" ;;
    *) fail "consent announces rootfs execution" ;;
esac
ESC_RULE=$'org.example.\033[31m'
ESC_PERMS="$(jq -c --arg rule "$ESC_RULE" '.dbus.session.talk=[$rule]' <<< "$CONSENT_MIN")"
ESC_TEXT="$(_ulpm_permissions_describe "$ESC_PERMS" 2>/dev/null || true)"
case "$ESC_TEXT" in
    *$'\033'*) fail "consent renders ESC inert" ;;
    *) pass "consent renders ESC inert" ;;
esac
case "$ESC_TEXT" in
    *'^['*) pass "consent displays the escaped control sequence" ;;
    *) fail "consent displays the escaped control sequence" ;;
esac
assert_false "no unconditional Recalbox share bind" \
    grep -q '/recalbox/share' "$ULPM_LIB_DIR/sandbox.sh"

# GitHub token boundary
assert_true "allow token for HTTPS github.com" _stream_github_auth_allowed 'https://github.com/o/r/releases/download/x.lpk'
assert_true "allow token for HTTPS githubusercontent" _stream_github_auth_allowed 'https://objects.githubusercontent.com/blob'
assert_false "refuse token for third-party host" _stream_github_auth_allowed 'https://evil.example/x.lpk'
assert_false "refuse token over plain HTTP" _stream_github_auth_allowed 'http://github.com/o/r/x.lpk'
assert_false "refuse token for lookalike host" _stream_github_auth_allowed 'https://github.com.evil.example/x.lpk'
assert_false "refuse token with userinfo trick" _stream_github_auth_allowed 'https://github.com@evil.example/x.lpk'
assert_false "refuse token on non-standard port" _stream_github_auth_allowed 'https://github.com:8443/x.lpk'
assert_eq "no auth header for third-party URL" "" "$(_stream_auth_header 'https://evil.example/x.lpk' tok 2>/dev/null || true)"
assert_eq "auth header for GitHub HTTPS URL" "Authorization: Bearer tok" \
    "$(_stream_auth_header 'https://github.com/o/r/x.lpk' tok)"

RELEASE_JSON='{"assets":[{"name":"demo_arm64.lpk","browser_download_url":"https://github.com/o/r/demo_arm64.lpk"}]}'
assert_eq "select matching architecture asset" "https://github.com/o/r/demo_arm64.lpk" \
    "$(_stream_select_release_asset "$RELEASE_JSON" '(^|[._+ -])(arm64|aarch64)([._+ -]|$)' '(^|[._+ -])(all|any)([._+ -]|$)')"
assert_eq "no fallback to wrong-architecture asset" "" \
    "$(_stream_select_release_asset "$RELEASE_JSON" '(^|[._+ -])(amd64|x86_64)([._+ -]|$)' '(^|[._+ -])(all|any)([._+ -]|$)' 2>/dev/null || true)"
RELEASE_UNIVERSAL='{"assets":[{"name":"demo_all.lpk","browser_download_url":"https://github.com/o/r/demo_all.lpk"}]}'
assert_eq "universal asset is accepted" "https://github.com/o/r/demo_all.lpk" \
    "$(_stream_select_release_asset "$RELEASE_UNIVERSAL" '(^|[._+ -])(amd64|x86_64)([._+ -]|$)' '(^|[._+ -])(all|any)([._+ -]|$)')"

_redirect_fetch_test() (
    local log="$TEST_TMP/curl-redirect.log" out="$TEST_TMP/curl-redirect.out"
    : > "$log"
    curl() {
        local url="" out_file="" headers="" had_auth=0
        while (( $# )); do
            case "$1" in
                -o) out_file="$2"; shift 2 ;;
                -D) headers="$2"; shift 2 ;;
                -K) had_auth=1; shift 2 ;;
                -w) shift 2 ;;
                --connect-timeout|--retry) shift 2 ;;
                http://*|https://*) url="$1"; shift ;;
                *) shift ;;
            esac
        done
        printf '%s auth=%s\n' "$url" "$had_auth" >> "$log"
        case "$url" in
            https://github.com/start)
                printf 'HTTP/1.1 302 Found\r\nLocation: https://evil.example/next\r\n\r\n' > "$headers"
                printf '302'
                ;;
            https://evil.example/next)
                printf 'HTTP/1.1 200 OK\r\n\r\n' > "$headers"
                : > "$out_file"
                printf '200'
                ;;
            *) return 1 ;;
        esac
    }
    _stream_auth_header() {
        [[ "$1" == "https://github.com/start" ]] && printf 'Authorization: Bearer tok\n'
    }
    _stream_curl_fetch https://github.com/start "$out" tok
)
assert_true "redirect fetch completes" _redirect_fetch_test
assert_eq "auth header is dropped after cross-host redirect" \
    "https://github.com/start auth=1
https://evil.example/next auth=0" \
    "$(cat "$TEST_TMP/curl-redirect.log")"

# ulrm must keep GitHub authentication ephemeral
ULRM_REPO="$TEST_TMP/ulrm-repo"
ULRM_FAKE="$TEST_TMP/ulrm-fakebin"
ULRM_GIT_LOG="$TEST_TMP/ulrm-git.log"
mkdir -p "$ULRM_REPO/packages" "$ULRM_REPO/github-pages/.git" "$ULRM_FAKE"
cmd_keygen release_key >/dev/null 2>&1
printf '{"format":"ulpm-repository-v1","generated":"%s","sequence":1,"packages":[],"revocations":{"keys":[],"packages":[]}}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$ULRM_REPO/packages/index.json"
openssl pkeyutl -sign -rawin -inkey "$ULPM_KEYS_DIR/release_key.priv" \
    -in "$ULRM_REPO/packages/index.json" -out "$ULRM_REPO/packages/index.json.sig" 2>/dev/null
cp -- "$ULPM_KEYS_DIR/release_key.pub" "$ULRM_REPO/packages/release_key.pub"
cat > "$ULRM_FAKE/ulpm" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod 755 "$ULRM_FAKE/ulpm"
printf '[remote "origin"]\n\turl = https://x-access-token:supersecret@github.com/owner/repo.git\n' \
    > "$ULRM_REPO/github-pages/.git/config"
cat > "$ULRM_FAKE/git" <<'EOF'
#!/bin/sh
dir=""
if [ "$1" = "-C" ]; then dir="$2"; shift 2; fi
{
    printf 'git'
    for a in "$@"; do printf ' %s' "$a"; done
    printf '\nAUTH_ENV=%s\n' "${GIT_CONFIG_KEY_0:+set}"
} >> "${ULRM_GIT_LOG:?}"
if [ "$1" = "remote" ] && [ "$2" = "set-url" ]; then
    sed -i "s|url = .*|url = $4|" "$dir/.git/config"
fi
if [ "$1" = "diff" ] && [ "$2" = "--cached" ] && [ "$3" = "--quiet" ]; then
    exit 1
fi
exit 0
EOF
cat > "$ULRM_FAKE/rsync" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod 755 "$ULRM_FAKE/git" "$ULRM_FAKE/rsync"
ULRM_OK=0
(
    # shellcheck disable=SC2030
    export REPO_DIR="$ULRM_REPO" PACKAGES_DIR="$ULRM_REPO/packages" KEY_NAME=release_key \
        PUBLISH_METHOD=github GITHUB_REPO=owner/repo GITHUB_BRANCH=gh-pages \
        GITHUB_TOKEN=supersecret ULRM_GIT_LOG PATH="$ULRM_FAKE:$PATH"
    bash "$ROOT_DIR/bin/ulrm" publish > "$ULRM_REPO/publish.out" 2>&1
) && ULRM_OK=1
assert_eq "ulrm publish completes" "1" "$ULRM_OK"
assert_false "ulrm removes persisted token from .git/config" \
    grep -Fq 'supersecret' "$ULRM_REPO/github-pages/.git/config"
assert_false "ulrm never logs the token" \
    grep -Fq 'supersecret' "$ULRM_GIT_LOG" "$ULRM_REPO/publish.out"
assert_false "ulrm never puts the token in git argv" \
    grep -Fq 'supersecret' "$ULRM_GIT_LOG"
assert_true "ulrm provides ephemeral git authentication" \
    grep -Fq 'AUTH_ENV=set' "$ULRM_GIT_LOG"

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

write_test_repo t-enabled '[
 {"id":"app-disabled","name":"app-disabled","version":"1.0.0","arch":"all","file":"app-disabled.lpk","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","dependencies":["lib-disabled"]},
 {"id":"lib-disabled","name":"lib-disabled","version":"1.0.0","arch":"all","file":"lib-disabled-1.lpk","sha256":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}
]'
write_test_repo t-disabled '[
 {"id":"lib-disabled","name":"lib-disabled","version":"9.0.0","arch":"all","file":"lib-disabled-9.lpk","sha256":"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"}
]'
jq '.enabled = false' "$ULPM_CONFIG_HOME/repos/t-disabled.json" > "$ULPM_CONFIG_HOME/repos/t-disabled.tmp" \
    && mv -f -- "$ULPM_CONFIG_HOME/repos/t-disabled.tmp" "$ULPM_CONFIG_HOME/repos/t-disabled.json"
assert_eq "disabled repository is not selected during resolution" \
    "app-disabled=1.0.0 lib-disabled=1.0.0 " "$(_plan_versions app-disabled)"

assert_false "the enabled fallback pattern is gone from lib/" \
    grep -Rq -- '.enabled // true' "$ULPM_LIB_DIR"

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
    "arch constraint dependencies file id name repo runtime runtime_abi sha256 type version" \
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

write_test_repo t-multi-a '[
 {"id":"app-multi-a","name":"app-multi-a","version":"1.0.0","arch":"all","file":"app-multi-a.lpk","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},
 {"id":"dep-multi-a","name":"dep-multi-a","version":"1.0.0","arch":"all","file":"dep-multi-a.lpk","sha256":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}
]'
write_test_repo t-multi-b '[
 {"id":"app-multi-b","name":"app-multi-b","version":"1.0.0","arch":"all","file":"app-multi-b.lpk","sha256":"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"}
]'
_plan_rc=0
_deps_resolve_plan --repo t-multi-a app-multi-a app-multi-b >/dev/null 2>&1 || _plan_rc=$?
assert_eq "--repo applies to every root, not only the first" "1" "$_plan_rc"

write_test_repo t-aff-a '[
 {"id":"app-affinity","name":"app-affinity","version":"1.0.0","arch":"all","file":"app-affinity.lpk","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","dependencies":["dep-affinity"]}
]'
write_test_repo t-aff-b '[
 {"id":"dep-affinity","name":"dep-affinity","version":"1.0.0","arch":"all","file":"dep-affinity.lpk","sha256":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}
]'
assert_false "a repository added for an app does not silently supply its dependencies" \
    _deps_resolve_plan app-affinity >/dev/null 2>&1
# Permissions: least-privilege defaults and consent
MIN_PERMS="$(_ulpm_permissions_minimal)"
for key in network gpu audio gui; do
    assert_eq "default $key is denied" "false" "$(jq -r --arg k "$key" '.[$k]' <<< "$MIN_PERMS")"
done
assert_eq "default home is isolated" "isolated" "$(jq -r '.filesystem.home' <<< "$MIN_PERMS")"
assert_eq "default downloads are denied" "none" "$(jq -r '.filesystem.downloads' <<< "$MIN_PERMS")"
assert_eq "default removable media is denied" "none" "$(jq -r '.filesystem.removable' <<< "$MIN_PERMS")"
for key in dri input hidraw usb kvm framebuffer; do
    assert_eq "default device $key is denied" "false" "$(jq -r --arg k "$key" '.devices[$k]' <<< "$MIN_PERMS")"
done
assert_eq "default system dbus is denied" "false" "$(jq -r '.dbus.system' <<< "$MIN_PERMS")"
assert_eq "default shared memory is denied" "false" "$(jq -r '.ipc.shared_memory' <<< "$MIN_PERMS")"
assert_eq "empty manifest normalizes to least privilege" \
    "$(jq -S -c . <<< "$MIN_PERMS")" "$(jq -S -c . <<< "$(_ulpm_permissions_normalize '{}')")"
assert_eq "legacy network:true remains an explicit request" "true" \
    "$(jq -r '.network' <<< "$(_ulpm_permissions_normalize '{"network":true}')")"
assert_eq "pack bakes least privilege by default" \
    "$(jq -S -c . <<< "$MIN_PERMS")" "$(jq -S -c . <<< "$(_ulpm_pack_permissions)")"
assert_eq "pack desktop-compat enables what it names" "true" \
    "$(jq -r '.network' <<< "$(_ulpm_pack_permissions desktop-compat)")"
assert_false "pack desktop-compat is not the silent default" \
    bash -c "[[ '$(jq -S -c . <<< "$(_ulpm_pack_permissions)")' == '$(jq -S -c . <<< "$(_ulpm_pack_permissions desktop-compat)")' ]]"

# Authoritative manifest validation
VALID_MANIFEST='{"format_version":5,"id":"io.lpk.valid","name":"valid","version":"1.2.3","arch":"arm64","exec":"bin/main","type":"app","dependencies":["io.lpk.sdk>=2.0.0",{"id":"io.lpk.runtime","version":"<=3.1"}],"runtime":"org.example.runtime","runtime_abi":"glibc-2.39","shared":false,"permissions":{"network":true},"compat_profile":"desktop-compat","description":"demo","chromium":false,"launch":{"mode":"auto","session_cmd":["--foo","bar"]}}'
assert_eq "valid manifest is returned unchanged" "$VALID_MANIFEST" "$(manifest_validate_json "$VALID_MANIFEST" 2>/dev/null)"
assert_false "empty manifest object is rejected" manifest_validate_json '{}'
assert_false "manifest with an empty id and no name is rejected" manifest_validate_json '{"id":""}'
assert_true "manifest with only a non-empty name is accepted" manifest_validate_json '{"name":"onlyname"}'
assert_true "launch mode without session_cmd is accepted" manifest_validate_json '{"name":"x","launch":{"mode":"auto"}}'
assert_false "invalid launch.session_cmd type is rejected" manifest_validate_json '{"name":"x","launch":{"session_cmd":42}}'
assert_false "invalid launch.session_cmd array element is rejected" manifest_validate_json '{"name":"x","launch":{"session_cmd":["ok",1]}}'
assert_false "reject unknown top-level manifest field" \
    manifest_validate_json '{"id":"io.lpk.x","unexpected":true}'
assert_false "reject unknown permission field" \
    manifest_validate_json '{"permissions":{"telepathy":true}}'
assert_false "reject unknown nested permission field" \
    manifest_validate_json '{"permissions":{"filesystem":{"secret":"/tmp"}}}'
assert_false "reject unknown custom bind field" \
    manifest_validate_json '{"permissions":{"filesystem":{"custom":[{"path":"/tmp/x","mode":"read","extra":1}]}}}'
assert_false "reject invalid format_version" manifest_validate_json '{"format_version":99}'
assert_false "reject non-integer format_version" manifest_validate_json '{"format_version":1.5}'
assert_false "reject unknown architecture" manifest_validate_json '{"arch":"toaster"}'
assert_true "accept a documented architecture alias" manifest_validate_json '{"name":"x","arch":"noarch"}'
assert_false "reject absolute exec for an app" manifest_validate_json '{"type":"app","exec":"/usr/bin/demo"}'
assert_true "accept absolute exec for a rootfs" manifest_validate_json '{"name":"x","type":"rootfs","exec":"/usr/bin/demo"}'
assert_false "reject exec traversal" manifest_validate_json '{"exec":"bin/../etc/passwd"}'
assert_false "reject malformed dependency string" manifest_validate_json '{"dependencies":["io.lpk.x>="]}'
assert_true "accept constrained dependency string" manifest_validate_json '{"name":"x","dependencies":["io.lpk.x>=1.0.0"]}'
assert_false "reject unknown dependency object field" \
    manifest_validate_json '{"dependencies":[{"id":"io.lpk.x","version":">=1","repo":"other"}]}'
assert_false "reject runtime path traversal" manifest_validate_json '{"runtime":"../host"}'
assert_false "reject unknown compat profile" manifest_validate_json '{"compat_profile":"everything"}'
assert_false "reject unknown launch field" manifest_validate_json '{"launch":{"mode":"auto","shell":"/bin/sh"}}'
assert_false "reject type/kind disagreement" manifest_validate_json '{"type":"app","kind":"rootfs"}'
assert_false "reject invalid launch mode" manifest_validate_json '{"launch":{"mode":"surprise"}}'
assert_false "reject non-boolean permission" manifest_validate_json '{"permissions":{"network":"yes"}}'
_MANIFEST_BOUND_DESC="$(head -c 4096 /dev/zero | tr '\0' 'a')"
assert_true "accept description at the 4096-character bound" \
    manifest_validate_json "{\"name\":\"x\",\"description\":\"$_MANIFEST_BOUND_DESC\"}"
assert_false "reject description above the 4096-character bound" \
    manifest_validate_json "{\"name\":\"x\",\"description\":\"${_MANIFEST_BOUND_DESC}a\"}"
assert_true "accept 512 dependencies" \
    manifest_validate_json "$(jq -cn '{name:"x",dependencies:[range(512)|"io.lpk.d\(.)"]}')"
assert_false "reject 513 dependencies" \
    manifest_validate_json "$(jq -cn '{name:"x",dependencies:[range(513)|"io.lpk.d\(.)"]}')"
assert_true "accept 256 custom binds" \
    _ulpm_permissions_normalize "$(jq -cn '{permissions:{filesystem:{custom:[range(256)|{path:"/tmp/ulpm-bind-\(.)",mode:"read"}]}}}')"
assert_false "reject 257 custom binds" \
    _ulpm_permissions_normalize "$(jq -cn '{permissions:{filesystem:{custom:[range(257)|{path:"/tmp/ulpm-bind-\(.)",mode:"read"}]}}}')"
assert_true "accept a valid conversion provenance" manifest_validate_json \
    '{"name":"x","provenance":{"converter":"deb-pack","source":"https://example.com/a.deb","upstream_sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}'
assert_false "reject provenance without an upstream hash" manifest_validate_json \
    '{"name":"x","provenance":{"converter":"deb-pack","source":"https://example.com/a.deb"}}'
assert_false "reject unknown provenance field" manifest_validate_json \
    '{"name":"x","provenance":{"converter":"deb-pack","source":"x","upstream_sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","extra":1}}'

if command -v mksquashfs >/dev/null 2>&1 && command -v unsquashfs >/dev/null 2>&1; then
    BAD_MANIFEST_STAGE="$TEST_TMP/bad-manifest-stage"
    BAD_MANIFEST_PKG="$TEST_TMP/bad-manifest.lpk"
    mkdir -p "$BAD_MANIFEST_STAGE/meta" "$BAD_MANIFEST_STAGE/bin"
    printf '#!/bin/sh\nexit 0\n' > "$BAD_MANIFEST_STAGE/bin/demo"
    chmod 755 "$BAD_MANIFEST_STAGE/bin/demo"
    printf '{"id":"io.lpk.bad","name":"bad","unexpected":true}\n' > "$BAD_MANIFEST_STAGE/meta/manifest.json"
    mksquashfs "$BAD_MANIFEST_STAGE" "$BAD_MANIFEST_PKG" -noappend -quiet >/dev/null 2>&1
    assert_false "inspect rejects an unknown manifest field" cmd_inspect "$BAD_MANIFEST_PKG"
else
    skip "manifest enforcement in inspect (squashfs-tools not installed)"
fi


assert_eq "normalize custom ro mode to read" "read" \
    "$(jq -r '.filesystem.custom[0].mode' <<< "$(_ulpm_permissions_normalize '{"permissions":{"filesystem":{"custom":[{"path":"/tmp/ulpm-bind","mode":"ro"}]}}}')")"
assert_false "reject unknown custom bind mode" \
    _ulpm_permissions_normalize '{"permissions":{"filesystem":{"custom":[{"path":"/tmp/ulpm-bind","mode":"readonly"}]}}}'
assert_false "reject unknown home mode" \
    _ulpm_permissions_normalize '{"permissions":{"filesystem":{"home":"wide-open"}}}'
assert_false "reject unknown downloads mode" \
    _ulpm_permissions_normalize '{"permissions":{"filesystem":{"downloads":"writeonly"}}}'

mkdir -p "$HOME/.ssh" "$TEST_TMP/ordinary-project"
ln -sfn "$HOME/.ssh" "$TEST_TMP/innocent-looking"
_rc=0; _ulpm_resolve_bind_source "$HOME/.ssh" >/dev/null 2>&1 || _rc=$?
assert_eq "refuse sensitive bind source" "2" "$_rc"
_rc=0; _ulpm_resolve_bind_source "$TEST_TMP/innocent-looking" >/dev/null 2>&1 || _rc=$?
assert_eq "refuse sensitive bind through symlink" "2" "$_rc"
assert_eq "allow ordinary bind source" "$TEST_TMP/ordinary-project" \
    "$(_ulpm_resolve_bind_source "$TEST_TMP/ordinary-project")"

# Descendants, aliases and ULPM state must be refused too.
mkdir -p "$HOME/.ssh/nested/deep" "$HOME/.var/app/io.lpk.denylist" \
    "$HOME/.local/share/keyrings" "$ULPM_DATA_HOME/apps/denylist-app"
printf 'key\n' > "$HOME/.ssh/id_ed25519"
printf 'key\n' > "$HOME/.ssh/nested/deep/id_rsa"
printf 'keyring\n' > "$HOME/.local/share/keyrings/login.keyring"
ln -sfn "$HOME/.ssh/nested" "$TEST_TMP/ssh-descendant-alias"
for _sensitive_case in \
    "$HOME/.ssh/id_ed25519" \
    "$HOME/.ssh/nested/deep/id_rsa" \
    "$TEST_TMP/ssh-descendant-alias/deep/id_rsa" \
    "$ULPM_DATA_HOME" \
    "$ULPM_DATA_HOME/apps/denylist-app" \
    "$HOME/.var/app/io.lpk.denylist" \
    "$HOME/.local/share/keyrings/login.keyring"; do
    _rc=0
    _ulpm_resolve_bind_source "$_sensitive_case" >/dev/null 2>&1 || _rc=$?
    assert_eq "refuse sensitive descendant: ${_sensitive_case#"$TEST_TMP"/}" "2" "$_rc"
done
if [[ -d /run/lock ]]; then
    ln -sfn /var/run "$TEST_TMP/run-alias"
    _rc=0
    _ulpm_resolve_bind_source "$TEST_TMP/run-alias/lock" >/dev/null 2>&1 || _rc=$?
    assert_eq "refuse /run through the /var/run alias" "2" "$_rc"
fi
assert_false "reject custom destination under /etc" _ulpm_valid_bind_dest /etc/passwd
assert_false "reject custom destination under /usr" _ulpm_valid_bind_dest /usr/share/demo
assert_false "reject custom destination under /var" _ulpm_valid_bind_dest /var/lib/demo
assert_true "allow custom destination under home" _ulpm_valid_bind_dest "$HOME/Projects"

DL_HOME="$TEST_TMP/downloads-home"
mkdir -p "$DL_HOME/Downloads"
assert_eq "accept a real Downloads directory" "$DL_HOME/Downloads" \
    "$(HOME="$DL_HOME" bash -c "source '$ULPM_LIB_DIR/utils.sh'; source '$ULPM_LIB_DIR/permissions.sh'; source '$ULPM_LIB_DIR/sandbox.sh'; resolve_host_downloads_dir")"
rm -rf "$DL_HOME/Downloads"; : > "$DL_HOME/Downloads"
assert_false "never fall back to the whole home when Downloads is invalid" \
    env HOME="$DL_HOME" bash -c "source '$ULPM_LIB_DIR/utils.sh'; source '$ULPM_LIB_DIR/permissions.sh'; source '$ULPM_LIB_DIR/sandbox.sh'; resolve_host_downloads_dir >/dev/null"
rm -f "$DL_HOME/Downloads"; mkdir -p "$DL_HOME/.ssh"; ln -s "$DL_HOME/.ssh" "$DL_HOME/Downloads"
assert_false "refuse a Downloads symlink to a sensitive directory" \
    env HOME="$DL_HOME" bash -c "source '$ULPM_LIB_DIR/utils.sh'; source '$ULPM_LIB_DIR/permissions.sh'; source '$ULPM_LIB_DIR/sandbox.sh'; resolve_host_downloads_dir >/dev/null"

EXPO_MIN="$(_ulpm_host_exposure_args "$MIN_PERMS" | tr '\n' ' ')"
assert_eq "least privilege only gets private /dev/shm" "--tmpfs /dev/shm " "$EXPO_MIN"
EXPO_FULL="$(_ulpm_host_exposure_args "$(_ulpm_permissions_normalize '{"permissions":{"filesystem":{"removable":"read-write"},"dbus":{"system":true},"ipc":{"shared_memory":true},"devices":{"framebuffer":true}}}')" | tr '\n' ' ')"
assert_eq "host exposures follow explicit grants" \
    "--dev-bind /dev/shm /dev/shm --bind-try /media /media --bind-try /run/media /run/media --bind-try /mnt /mnt --bind-try /run/dbus/system_bus_socket /run/dbus/system_bus_socket --dev-bind-try /dev/fb0 /dev/fb0 " \
    "$EXPO_FULL"

CONSENT_REQ="$(_ulpm_permissions_normalize '{"permissions":{"network":true}}')"
assert_true "write consent record" _ulpm_consent_write io.lpk.consent "$CONSENT_REQ" pubfp ""
assert_eq "consent directory is private" "700" "$(stat -c '%a' "$(_ulpm_consents_dir)")"
assert_eq "consent file is private" "600" "$(stat -c '%a' "$(_ulpm_consent_file io.lpk.consent)")"
assert_eq "load matching consent" "$CONSENT_REQ" \
    "$(_ulpm_consent_load io.lpk.consent "$CONSENT_REQ" pubfp)"
assert_false "reject consent from another publisher" \
    _ulpm_consent_load io.lpk.consent "$CONSENT_REQ" otherfp
assert_false "reject consent after permissions widened" \
    _ulpm_consent_load io.lpk.consent "$(_ulpm_permissions_normalize '{"permissions":{"network":true,"gpu":true}}')" pubfp
assert_eq "non-interactive first run uses least privilege" \
    "$(jq -S -c . <<< "$MIN_PERMS")" \
    "$(jq -S -c . <<< "$(_ulpm_consent_resolve io.lpk.unconsented "$CONSENT_REQ" pubfp)")"

# Repository index freshness, anti-replay and revocation (#12)
# shellcheck source=lib/repo.sh
source "$ULPM_LIB_DIR/repo.sh"
_TXN12_OLD_CONFIG="$ULPM_CONFIG_HOME"; _TXN12_OLD_CACHE="$ULPM_CACHE_HOME"
_TXN12_OLD_CONSENTS="${ULPM_CONSENTS_DIR:-}"
export ULPM_CONFIG_HOME="$TEST_TMP/repo12-config"
export ULPM_CACHE_HOME="$TEST_TMP/repo12-cache"
export ULPM_CONSENTS_DIR="$ULPM_CONFIG_HOME/consents"
mkdir -p "$ULPM_CONFIG_HOME/repos" "$ULPM_CACHE_HOME/repos" "$ULPM_CONSENTS_DIR"
: > "$ULPM_CONFIG_HOME/repos/disabled-only.pub"
printf '{"enabled":false,"url":"%s"}\n' "$TEST_TMP/does-not-exist" \
    > "$ULPM_CONFIG_HOME/repos/disabled-only.json"
assert_true "disabled repository is not updated" cmd_repo update disabled-only
REPO12_SRC="$TEST_TMP/repo12-src"
REPO12_REMOTE="$TEST_TMP/repo12-remote"
REPO12_REMOTE2="$TEST_TMP/repo12-remote2"
mkdir -p "$REPO12_SRC" "$REPO12_REMOTE" "$REPO12_REMOTE2"
ULPM_KEYS_DIR="$TEST_TMP/repo12-keys" cmd_keygen repo-key >/dev/null 2>&1
REPO12_PRIV="$TEST_TMP/repo12-keys/repo-key.priv"
REPO12_PUB="$TEST_TMP/repo12-keys/repo-key.pub"
cp -- "$REPO12_PUB" "$TEST_TMP/repo12-publisher.pub"
ULPM_KEYS_DIR="$TEST_TMP/repo12-keys2" cmd_keygen repo-key2 >/dev/null 2>&1
REPO12_PRIV2="$TEST_TMP/repo12-keys2/repo-key2.priv"
REPO12_PUB2="$TEST_TMP/repo12-keys2/repo-key2.pub"
cp -- "$REPO12_PUB2" "$TEST_TMP/repo12-publisher2.pub"

_repo12_publish() {
    local remote="$1" priv="${2:-$REPO12_PRIV}"
    repo_build_and_sign_index "$REPO12_SRC" "$priv" >/dev/null 2>&1 || return 1
    cp -- "$REPO12_SRC/index.json" "$REPO12_SRC/index.json.sig" "$remote/" || return 1
}

_repo12_publish "$REPO12_REMOTE"
assert_true "add a local test repository" \
    cmd_repo add testrepo "$REPO12_REMOTE" "$TEST_TMP/repo12-publisher.pub"
assert_eq "initial sequence is recorded" "1" \
    "$(jq -r '.last_sequence' "$ULPM_CONFIG_HOME/repos/testrepo.json")"

printf 'https://evil.example/\n' > "$(_repo_cache testrepo)/base-url"
assert_eq "unsigned cache base-url is ignored" "$REPO12_REMOTE" "$(_repo_base_url_for testrepo)"

_repo12_tamper_sign() {
    local filter="$1" saved="$TEST_TMP/repo12-tampered-$RANDOM" seq
    mkdir -p "$saved"
    cp -- "$REPO12_REMOTE/index.json" "$REPO12_REMOTE/index.json.sig" "$saved/"
    seq=$(( $(jq -r '.last_sequence // 0' "$ULPM_CONFIG_HOME/repos/testrepo.json") + 1 ))
    jq --argjson seq "$seq" "$filter | .sequence = \$seq" "$REPO12_REMOTE/index.json" > "$REPO12_REMOTE/index.json.tmp" \
        && mv -f -- "$REPO12_REMOTE/index.json.tmp" "$REPO12_REMOTE/index.json"
    openssl pkeyutl -sign -rawin -inkey "$REPO12_PRIV" -in "$REPO12_REMOTE/index.json" \
        -out "$REPO12_REMOTE/index.json.sig" 2>/dev/null
    printf '%s\n' "$saved"
}
_repo12_restore_index() {
    local saved="$1"
    cp -- "$saved/index.json" "$saved/index.json.sig" "$REPO12_REMOTE/"
    rm -rf -- "$saved"
}

SAVED_INDEX="$(_repo12_tamper_sign '.generated = "now"')"
TXN12_RC=0; cmd_repo update testrepo >/dev/null 2>&1 || TXN12_RC=$?
assert_eq "relative generated timestamp is refused" "1" "$TXN12_RC"
_repo12_restore_index "$SAVED_INDEX"

SAVED_INDEX="$(_repo12_tamper_sign '.expires = "+100 years"')"
TXN12_RC=0; cmd_repo update testrepo >/dev/null 2>&1 || TXN12_RC=$?
assert_eq "relative expiry timestamp is refused" "1" "$TXN12_RC"
_repo12_restore_index "$SAVED_INDEX"

cp -- "$ULPM_CONFIG_HOME/repos/testrepo.json" "$TEST_TMP/repo12-cfg-backup"
jq '.url = "https://repo.example.com/ulpm" | .allow_insecure_http = false' \
    "$TEST_TMP/repo12-cfg-backup" > "$ULPM_CONFIG_HOME/repos/testrepo.json"
assert_false "HTTP base_url is refused without per-repository opt-in" \
    _repo_validate_base_url testrepo 'http://repo.example.com/ulpm'
assert_true "HTTPS base_url on the repository host is accepted" \
    _repo_validate_base_url testrepo 'https://repo.example.com/ulpm'
assert_false "file base_url is refused for a remote repository" \
    _repo_validate_base_url testrepo 'file:///tmp/evil'
assert_false "base_url host must match the repository host" \
    _repo_validate_base_url testrepo 'https://evil.example/'
cp -- "$TEST_TMP/repo12-cfg-backup" "$ULPM_CONFIG_HOME/repos/testrepo.json"

cp -- "$(_repo_cache testrepo)/index.json" "$TEST_TMP/repo12-cached-index"
jq '.base_url = "file:///tmp/evil"' "$TEST_TMP/repo12-cached-index" > "$(_repo_cache testrepo)/index.json"
assert_false "cached base_url is re-verified before use" _repo_base_url_for testrepo
cp -- "$TEST_TMP/repo12-cached-index" "$(_repo_cache testrepo)/index.json"


ULPM_REPO_INDEX_EXPIRES='2000-01-01T00:00:00Z' _repo12_publish "$REPO12_REMOTE"
TXN12_RC=0; cmd_repo update testrepo >/dev/null 2>&1 || TXN12_RC=$?
assert_eq "expired index is refused" "1" "$TXN12_RC"

unset ULPM_REPO_INDEX_EXPIRES
_repo12_publish "$REPO12_REMOTE"
assert_true "fresh index is accepted" cmd_repo update testrepo

REPO12_SAVED_SEQ="$TEST_TMP/repo12-seq3"
mkdir -p "$REPO12_SAVED_SEQ"
cp -- "$REPO12_REMOTE/index.json" "$REPO12_REMOTE/index.json.sig" "$REPO12_SAVED_SEQ/"
_repo12_publish "$REPO12_REMOTE"
assert_true "higher sequence is accepted" cmd_repo update testrepo
cp -- "$REPO12_SAVED_SEQ/index.json" "$REPO12_SAVED_SEQ/index.json.sig" "$REPO12_REMOTE/"
TXN12_RC=0; cmd_repo update testrepo >/dev/null 2>&1 || TXN12_RC=$?
assert_eq "replayed lower sequence is refused" "1" "$TXN12_RC"
assert_eq "replayed index did not replace the stored sequence" "4" \
    "$(jq -r '.last_sequence' "$ULPM_CONFIG_HOME/repos/testrepo.json")"

REPO12_GOOD="$TEST_TMP/repo12-good"
mkdir -p "$REPO12_GOOD"
cp -- "$REPO12_REMOTE/index.json" "$REPO12_REMOTE/index.json.sig" "$REPO12_GOOD/" 2>/dev/null || true
_repo12_publish "$REPO12_REMOTE"
cmd_repo update testrepo >/dev/null 2>&1 || true
REPO12_CUR_SEQ="$(jq -r '.sequence' "$REPO12_REMOTE/index.json")"
cp -- "$REPO12_REMOTE/index.json" "$REPO12_REMOTE/index.json.sig" "$REPO12_GOOD/"
jq --argjson seq "$REPO12_CUR_SEQ" '.sequence = $seq | .base_url = "https://tampered.example/"' \
    "$REPO12_GOOD/index.json" > "$REPO12_REMOTE/index.json"
openssl pkeyutl -sign -rawin -inkey "$REPO12_PRIV" -in "$REPO12_REMOTE/index.json" \
    -out "$REPO12_REMOTE/index.json.sig" 2>/dev/null
TXN12_RC=0; cmd_repo update testrepo >/dev/null 2>&1 || TXN12_RC=$?
assert_eq "same sequence with different content is refused" "1" "$TXN12_RC"
cp -- "$REPO12_GOOD/index.json" "$REPO12_GOOD/index.json.sig" "$REPO12_REMOTE/"

_repo12_publish "$REPO12_REMOTE2" "$REPO12_PRIV2"
assert_true "add a second repository for legacy migration" \
    cmd_repo add legacyrepo "$REPO12_REMOTE2" "$TEST_TMP/repo12-publisher2.pub"
jq 'del(.last_sequence, .last_index_sha256)' "$ULPM_CONFIG_HOME/repos/legacyrepo.json" > "$ULPM_CONFIG_HOME/repos/legacyrepo.tmp" \
    && mv -f -- "$ULPM_CONFIG_HOME/repos/legacyrepo.tmp" "$ULPM_CONFIG_HOME/repos/legacyrepo.json"
jq 'del(.sequence)' "$REPO12_REMOTE2/index.json" > "$REPO12_REMOTE2/index.legacy"
openssl pkeyutl -sign -rawin -inkey "$REPO12_PRIV2" -in "$REPO12_REMOTE2/index.legacy" \
    -out "$REPO12_REMOTE2/index.legacy.sig" 2>/dev/null
cp -- "$REPO12_REMOTE2/index.legacy" "$REPO12_REMOTE2/index.json"
cp -- "$REPO12_REMOTE2/index.legacy.sig" "$REPO12_REMOTE2/index.json.sig"
TXN12_RC=0; cmd_repo update legacyrepo >/dev/null 2>&1 || TXN12_RC=$?
assert_eq "legacy index without sequence is refused" "1" "$TXN12_RC"
assert_true "legacy index is accepted only with explicit adoption" \
    cmd_repo update legacyrepo --adopt-legacy-index
assert_eq "legacy adoption pins sequence zero" "0" \
    "$(jq -r '.last_sequence' "$ULPM_CONFIG_HOME/repos/legacyrepo.json")"

assert_false "HTTP repository add requires explicit opt-in" \
    cmd_repo add httprepo 'http://example.invalid/repo' "$TEST_TMP/repo12-publisher.pub"

REPO12_REVOKED_KEY='aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
REPO12_ISSUER2="$(_repo_get_fingerprint "$REPO12_PUB2")"
printf '{"keys":["%s","%s"],"packages":[{"id":"io.lpk.self","version":"1:2.0~rc1","arch":"x86_64"},{"id":"io.lpk.foreign","version":"1.0.0","arch":"all"}]}\n' \
    "$REPO12_ISSUER2" "$REPO12_REVOKED_KEY" > "$REPO12_SRC/revocations.json"
_repo12_publish "$REPO12_REMOTE2" "$REPO12_PRIV2"
assert_true "index with revocations is accepted" cmd_repo update legacyrepo
assert_true "self key revocation is recorded" _ulpm_key_is_revoked "$REPO12_ISSUER2"
assert_false "a repository cannot revoke another publisher key" _ulpm_key_is_revoked "$REPO12_REVOKED_KEY"
assert_true "revoked package matches a normalized architecture alias" \
    _ulpm_package_is_revoked io.lpk.self '1:2.0~rc1' amd64 "$REPO12_ISSUER2"
assert_false "revoked package does not match a stripped version" \
    _ulpm_package_is_revoked io.lpk.self '2.0rc1' all "$REPO12_ISSUER2"
assert_false "a repository cannot revoke another publisher package" \
    _ulpm_package_is_revoked io.lpk.foreign 1.0.0 all "$REPO12_REVOKED_KEY"

REPO12_PRE_REVOCATION="$TEST_TMP/repo12-pre-revocation"
mkdir -p "$REPO12_PRE_REVOCATION"
cp -- "$REPO12_REMOTE2/index.json" "$REPO12_REMOTE2/index.json.sig" "$REPO12_PRE_REVOCATION/"
rm -f "$REPO12_SRC/revocations.json"
_repo12_publish "$REPO12_REMOTE2" "$REPO12_PRIV2"
cmd_repo update legacyrepo >/dev/null 2>&1 || true
assert_true "revocation survives a later index that omits it" _ulpm_key_is_revoked "$REPO12_ISSUER2"
cp -- "$REPO12_PRE_REVOCATION/index.json" "$REPO12_PRE_REVOCATION/index.json.sig" "$REPO12_REMOTE2/"
TXN12_RC=0; cmd_repo update legacyrepo >/dev/null 2>&1 || TXN12_RC=$?
assert_eq "replaying a pre-revocation index is refused" "1" "$TXN12_RC"
assert_true "replayed index cannot undo a revocation" _ulpm_key_is_revoked "$REPO12_ISSUER2"

assert_true "operator can locally clear an issuer's revocations" \
    cmd_revocations clear --issuer "$REPO12_ISSUER2"
assert_false "cleared key revocation is gone" _ulpm_key_is_revoked "$REPO12_ISSUER2"
assert_false "cleared package revocation is gone" \
    _ulpm_package_is_revoked io.lpk.self '1:2.0~rc1' amd64 "$REPO12_ISSUER2"

printf '{"keys":["%s"],"packages":[{"id":"io.lpk.legacy","version":"1.0.0","arch":"all"}]}\n' \
    "$REPO12_REVOKED_KEY" > "$ULPM_CONFIG_HOME/revoked.json"
assert_false "legacy unscoped key revocation is not enforced" _ulpm_key_is_revoked "$REPO12_REVOKED_KEY"
assert_false "legacy unscoped package revocation is not enforced" \
    _ulpm_package_is_revoked io.lpk.legacy 1.0.0 all "$REPO12_REVOKED_KEY"
assert_eq "legacy entries are retained for inspection" "2" \
    "$(_ulpm_revocations_normalized | jq '.legacy | length')"

_count_trusted_fp() {
    local fp="$1" f n=0
    shopt -s nullglob
    for f in "$ULPM_CONFIG_HOME/trusted_keys"/*.pub; do
        [[ -f "$f" && ! -L "$f" ]] || continue
        [[ "$(_repo_get_fingerprint "$f")" == "$fp" ]] && n=$((n + 1))
    done
    shopt -u nullglob
    printf '%s\n' "$n"
}
REPO12_FP="$(_repo_get_fingerprint "$TEST_TMP/repo12-publisher.pub")"
REPO12_TRUSTED_BEFORE="$(_count_trusted_fp "$REPO12_FP")"
assert_true "repository key is trusted before removal" test "$REPO12_TRUSTED_BEFORE" -gt 0
assert_true "remove the test repository" cmd_repo remove testrepo
assert_eq "repo remove revokes the trusted key copy" "0" "$(_count_trusted_fp "$REPO12_FP")"

export ULPM_CONFIG_HOME="$_TXN12_OLD_CONFIG"
export ULPM_CACHE_HOME="$_TXN12_OLD_CACHE"
export ULPM_CONSENTS_DIR="$_TXN12_OLD_CONSENTS"
# Transaction recovery durability (#10)
_TXN10_OLD_STATE="${ULPM_STATE_HOME:-}"; _TXN10_OLD_CACHE="${ULPM_CACHE_HOME:-}"
_TXN10_OLD_CONFIG="${ULPM_CONFIG_HOME:-}"; _TXN10_OLD_DATA="${ULPM_DATA_HOME:-}"
_TXN10_OLD_DB="${ULPM_DB:-}"; _TXN10_OLD_APPS="${ULPM_APPS_DIR:-}"
_TXN10_OLD_XDG_DATA="${XDG_DATA_HOME:-}"; _TXN10_OLD_CONSENTS="${ULPM_CONSENTS_DIR:-}"

TXN10_ROOT="$TEST_TMP/txn10"
export ULPM_STATE_HOME="$TXN10_ROOT/state"
export ULPM_CACHE_HOME="$TXN10_ROOT/cache"
export ULPM_CONFIG_HOME="$TXN10_ROOT/config"
export ULPM_DATA_HOME="$TXN10_ROOT/data"
export ULPM_DB="$TXN10_ROOT/data/installed.db"
export ULPM_APPS_DIR="$TXN10_ROOT/apps"
export ULPM_CONSENTS_DIR="$ULPM_CONFIG_HOME/consents"
export XDG_DATA_HOME="$TXN10_ROOT/xdgdata"
mkdir -p "$ULPM_STATE_HOME/wal" "$ULPM_CACHE_HOME/transactions" "$ULPM_CONFIG_HOME" \
    "$ULPM_DATA_HOME/history" "$ULPM_APPS_DIR" "$XDG_DATA_HOME"

_make_txn10_snapshot() {
    local snap="$1" id="$2" name="$3" app_existed="$4" db_existed="$5" hist_existed="$6"
    rm -rf -- "$snap"
    mkdir -p "$snap/apps" "$snap/icons" "$snap/icons_512" "$snap/desktop" "$snap/consents"
    if [[ "$app_existed" == 1 ]]; then
        mkdir -p "$snap/apps/$name"
        printf 'old-app\n' > "$snap/apps/$name/content"
    fi
    if [[ "$db_existed" == true ]]; then
        printf 'old-db\n' > "$snap/installed.db"
    fi
    if [[ "$hist_existed" == true ]]; then
        mkdir -p "$snap/history"
        printf 'old-history\n' > "$snap/history/old.lpk"
    fi
    jq -n --arg id "$id" --arg name "$name" --argjson app "$app_existed" \
        --argjson db "$db_existed" --argjson hist "$hist_existed" \
        '{format:1,txn_id:"test",created:1,db_existed:$db,history_existed:$hist,
          items:[{id:$id,name:$name,existed:$app}]}' > "$snap/meta.json"
}

TXN10_SNAP="$ULPM_CACHE_HOME/transactions/oldtxn/snap"
TXN10_WAL="$ULPM_STATE_HOME/wal/oldtxn.wal"
_make_txn10_snapshot "$TXN10_SNAP" io.lpk.old oldapp 1 true true
mkdir -p "$ULPM_APPS_DIR/oldapp" "$ULPM_DATA_HOME/history"
printf 'new-app\n' > "$ULPM_APPS_DIR/oldapp/content"
printf 'new-db\n' > "$ULPM_DB"
printf 'new-history\n' > "$ULPM_DATA_HOME/history/new.lpk"
printf '%s\n' "$TXN10_SNAP" > "$TXN10_WAL"
assert_true "recover a snapshot from the old cache location" cmd_transaction_recover
assert_eq "recovery restores the historical app content" "old-app" "$(cat "$ULPM_APPS_DIR/oldapp/content")"
assert_eq "recovery restores the complete history" "old-history" "$(cat "$ULPM_DATA_HOME/history/old.lpk")"
assert_false "recovery removes history created during the transaction" test -e "$ULPM_DATA_HOME/history/new.lpk"
assert_false "verified recovery removes the journal" test -e "$TXN10_WAL"
assert_false "verified recovery removes the snapshot" test -e "$TXN10_SNAP"

TXN10_SNAP="$ULPM_CACHE_HOME/transactions/cleaned/snap"
TXN10_WAL="$ULPM_STATE_HOME/wal/cleaned.wal"
rm -rf "$TXN10_SNAP"
printf '%s\n' "$TXN10_SNAP" > "$TXN10_WAL"
TXN10_RC=0; cmd_transaction_recover >/dev/null 2>&1 || TXN10_RC=$?
assert_eq "missing snapshot is a loud failure" "1" "$TXN10_RC"
assert_true "missing snapshot keeps the journal" test -e "$TXN10_WAL"

TXN10_SNAP="$ULPM_STATE_HOME/transactions/corrupt/snap"
TXN10_WAL="$ULPM_STATE_HOME/wal/corrupt.wal"
_make_txn10_snapshot "$TXN10_SNAP" io.lpk.corrupt corruptapp 1 true false
printf '%s\n' '{"format":1,"db_existed":false,"history_existed":false,"items":[]}' > "$TXN10_SNAP/meta.json"
printf '%s\n' "$TXN10_SNAP" > "$TXN10_WAL"
TXN10_RC=0; cmd_transaction_recover >/dev/null 2>&1 || TXN10_RC=$?
assert_eq "corrupted metadata is a loud failure" "1" "$TXN10_RC"
assert_true "corrupted metadata keeps the journal" test -e "$TXN10_WAL"
assert_true "corrupted metadata keeps the snapshot" test -d "$TXN10_SNAP"

TXN10_SNAP="$ULPM_STATE_HOME/transactions/absent-db/snap"
_make_txn10_snapshot "$TXN10_SNAP" io.lpk.absentdb absentdb 0 false false
mkdir -p "$ULPM_APPS_DIR/absentdb"
printf 'created-during-txn\n' > "$ULPM_DB"
assert_true "rollback succeeds when the database was initially absent" \
    _txn_rollback "$TXN10_SNAP" "$ULPM_APPS_DIR" "$ULPM_DB" "$ULPM_DATA_HOME/history" "$XDG_DATA_HOME"
assert_false "rollback removes a database that did not exist before" test -e "$ULPM_DB"
assert_false "rollback removes an app directory that did not exist before" test -e "$ULPM_APPS_DIR/absentdb"

TXN10_SNAP="$ULPM_STATE_HOME/transactions/resume/snap"
_make_txn10_snapshot "$TXN10_SNAP" io.lpk.resume resumeapp 1 true false
mkdir -p "$ULPM_APPS_DIR/resumeapp"
printf 'partial\n' > "$ULPM_APPS_DIR/resumeapp/content"
TXN10_RC=0
( cp() { return 1; }; _txn_rollback "$TXN10_SNAP" "$ULPM_APPS_DIR" "$ULPM_DB" "$ULPM_DATA_HOME/history" "$XDG_DATA_HOME" ) >/dev/null 2>&1 || TXN10_RC=$?
assert_eq "interrupted rollback is not reported as success" "1" "$TXN10_RC"
assert_true "interrupted rollback keeps the snapshot" test -d "$TXN10_SNAP"
assert_true "a later recovery resumes and succeeds" \
    _txn_rollback "$TXN10_SNAP" "$ULPM_APPS_DIR" "$ULPM_DB" "$ULPM_DATA_HOME/history" "$XDG_DATA_HOME"
assert_eq "resumed rollback restores content" "old-app" "$(cat "$ULPM_APPS_DIR/resumeapp/content")"

_commit_crash_test() (
    local root="$TXN10_ROOT/commit"
    rm -rf -- "$root"
    mkdir -p "$root/cache/repos/r" "$root/apps" "$root/state/wal" "$root/data" "$root/pkgs" "$root/config"
    # shellcheck disable=SC2030
    export ULPM_DB="$root/installed.db" ULPM_APPS_DIR="$root/apps" ULPM_LOCK="$root/lock" \
        ULPM_CACHE_HOME="$root/cache" ULPM_DATA_HOME="$root/data" \
        ULPM_STATE_HOME="$root/state" ULPM_CONFIG_HOME="$root/config" \
        XDG_DATA_HOME="$root/data" XDG_CONFIG_HOME="$root/config"
    printf 'file://%s\n' "$root/pkgs" > "$root/cache/repos/r/base-url"
    printf 'one\n' > "$root/pkgs/one.lpk"
    printf 'two\n' > "$root/pkgs/two.lpk"
    local h1 h2
    h1="$(sha256sum "$root/pkgs/one.lpk" | awk '{print $1}')"
    h2="$(sha256sum "$root/pkgs/two.lpk" | awk '{print $1}')"

    # shellcheck disable=SC2317,SC2329
    _repo_cache() { printf '%s/%s\n' "$root/cache/repos" "$1"; }
    # shellcheck disable=SC2317,SC2329
    _repo_base_url_for() { printf 'file://%s\n' "$root/pkgs"; }
    _deps_resolve_plan() {
        printf '{"id":"one","name":"one","version":"1.0.0","arch":"all","repo":"r","file":"one.lpk","sha256":"%s","constraint":"*"}\n' "$h1"
        printf '{"id":"two","name":"two","version":"1.0.0","arch":"all","repo":"r","file":"two.lpk","sha256":"%s","constraint":"*"}\n' "$h2"
    }
    _repo_fetch() { cp -- "${1#file://}" "$2"; }
    check_package_signature() { return 0; }
    check_dependencies() { return 0; }
    refresh_desktop_environment() { return 0; }
    read_package_manifest() {
        local id
        id="$(cat -- "$1")"
        jq -n --arg id "$id" '{id:$id,name:$id,version:"1.0.0",arch:"all"}'
    }
    cmd_install() {
        local id
        id="$(cat -- "$1")"
        printf '%s\n' "$id" >> "$root/commit.log"
        mkdir -p "$ULPM_APPS_DIR/$id"
        printf '%s\n' "$id" > "$ULPM_APPS_DIR/$id/marker"
        printf '%s|%s|1.0.0|1|local|fp\n' "$id" "$id" >> "$ULPM_DB"
        [[ "$id" == "two" ]] && return 1
        return 0
    }
    cmd_repo() { return 0; }

    ULPM_SKIP_REPO_REFRESH=1 cmd_transaction install app >/dev/null 2>&1 && return 1
    [[ "$(tr '\n' ' ' < "$root/commit.log" 2>/dev/null)" == "one two " ]] || return 1
    [[ ! -e "$ULPM_DB" ]] || return 1
    [[ ! -e "$ULPM_APPS_DIR/one" ]] || return 1
    compgen -G "$ULPM_STATE_HOME/wal/*.wal" >/dev/null && return 1
    return 0
)
assert_true "commit crash rolls back completely (initially absent database)" _commit_crash_test

# shellcheck disable=SC2031
export ULPM_STATE_HOME="$_TXN10_OLD_STATE" ULPM_CACHE_HOME="$_TXN10_OLD_CACHE" \
    ULPM_CONFIG_HOME="$_TXN10_OLD_CONFIG" ULPM_DATA_HOME="$_TXN10_OLD_DATA" \
    ULPM_DB="$_TXN10_OLD_DB" ULPM_APPS_DIR="$_TXN10_OLD_APPS" \
    XDG_DATA_HOME="$_TXN10_OLD_XDG_DATA" ULPM_CONSENTS_DIR="$_TXN10_OLD_CONSENTS"

# Startup side effects and documented path overrides
CLI_STATE_HOME="$TEST_TMP/cli-state-home"
mkdir -p "$CLI_STATE_HOME"
_cli_no_state() {
    HOME="$CLI_STATE_HOME" \
    XDG_CONFIG_HOME="$CLI_STATE_HOME/.config" \
    XDG_DATA_HOME="$CLI_STATE_HOME/.local/share" \
    XDG_CACHE_HOME="$CLI_STATE_HOME/.cache" \
    XDG_STATE_HOME="$CLI_STATE_HOME/.local/state" \
    bash "$ROOT_DIR/bin/ulpm" "$@"
}
VERSION_OUT="$(_cli_no_state --version 2>/dev/null || true)"
case "$VERSION_OUT" in
    *"ulpm v"*) pass "ulpm --version reports a version" ;;
    *) fail "ulpm --version reports a version (got: $VERSION_OUT)" ;;
esac
assert_eq "ulpm --version creates no state tree" "" \
    "$(find "$CLI_STATE_HOME" -mindepth 1 -print -quit 2>/dev/null)"
_cli_no_state --help >/dev/null 2>&1 || true
assert_eq "ulpm --help creates no state tree" "" \
    "$(find "$CLI_STATE_HOME" -mindepth 1 -print -quit 2>/dev/null)"

CUSTOM_CLI="$TEST_TMP/cli-custom"
mkdir -p "$CUSTOM_CLI/data" "$CUSTOM_CLI/config" "$CUSTOM_CLI/cache" "$CUSTOM_CLI/state"
printf '%s\n' 'io.lpk.custom|customapp|1.0.0|1700000000|local|fp' > "$CUSTOM_CLI/data/installed.db"
CUSTOM_LIST="$(
    env -u ULPM_DB -u ULPM_APPS_DIR \
    HOME="$CLI_STATE_HOME" \
    ULPM_DATA_HOME="$CUSTOM_CLI/data" \
    ULPM_CONFIG_HOME="$CUSTOM_CLI/config" \
    ULPM_CACHE_HOME="$CUSTOM_CLI/cache" \
    ULPM_STATE_HOME="$CUSTOM_CLI/state" \
    bash "$ROOT_DIR/bin/ulpm" list 2>&1
)"
case "$CUSTOM_LIST" in
    *customapp*) pass "ULPM_*_HOME overrides are honoured" ;;
    *) fail "ULPM_*_HOME overrides are honoured (got: $CUSTOM_LIST)" ;;
esac
assert_false "explicit overrides do not populate the XDG default tree" \
    test -e "$CLI_STATE_HOME/.local/share/ulpm"

UN_HOME="$TEST_TMP/uninstall-home"
UN_LOG="$TEST_TMP/uninstall-rm.log"
UN_INJECTED="$TEST_TMP/injected-lib"
mkdir -p "$UN_HOME" "$UN_INJECTED"
(
    # shellcheck disable=SC2030,SC2031
    export HOME="$UN_HOME" XDG_CONFIG_HOME="$UN_HOME/.config" XDG_DATA_HOME="$UN_HOME/.local/share" \
        XDG_CACHE_HOME="$UN_HOME/.cache" XDG_STATE_HOME="$UN_HOME/.local/state" \
        LIB_DIR="$UN_INJECTED" UN_LOG NO_COLOR=1
    # shellcheck disable=SC2317,SC2329
    rm() { printf 'RM %s\n' "$*" >> "$UN_LOG"; }
    export -f rm
    bash "$ROOT_DIR/install.sh" --uninstall -y > "$TEST_TMP/uninstall-yes.out" 2>&1 || true
)
assert_false "uninstall never removes /usr/bin/ulpm" \
    grep -Fq '/usr/bin/ulpm' "$UN_LOG"
assert_false "uninstall ignores an inherited LIB_DIR" \
    grep -Fq "$UN_INJECTED" "$UN_LOG"

: > "$UN_LOG"
(
    # shellcheck disable=SC2030,SC2031
    export HOME="$UN_HOME" XDG_CONFIG_HOME="$UN_HOME/.config" XDG_DATA_HOME="$UN_HOME/.local/share" \
        XDG_CACHE_HOME="$UN_HOME/.cache" XDG_STATE_HOME="$UN_HOME/.local/state" \
        UN_LOG NO_COLOR=1
    # shellcheck disable=SC2317,SC2329
    rm() { printf 'RM %s\n' "$*" >> "$UN_LOG"; }
    export -f rm
    bash "$ROOT_DIR/install.sh" --uninstall > "$TEST_TMP/uninstall-no.out" 2>&1 || true
)
assert_true "non-interactive uninstall without -y is refused" \
    grep -Fq 'Uninstallation cancelled' "$TEST_TMP/uninstall-no.out"

CONFIRM_HOME="$TEST_TMP/confirm-home"
mkdir -p "$CONFIRM_HOME"
(
    # shellcheck disable=SC2030,SC2031
    export HOME="$CONFIRM_HOME" XDG_CONFIG_HOME="$CONFIRM_HOME/.config" \
        XDG_DATA_HOME="$CONFIRM_HOME/.local/share" XDG_CACHE_HOME="$CONFIRM_HOME/.cache" \
        XDG_STATE_HOME="$CONFIRM_HOME/.local/state" NO_COLOR=1
    bash "$ROOT_DIR/install.sh" --user --no-deps < /dev/null \
        > "$TEST_TMP/confirm-eof.out" 2>&1 || true
)
assert_false "EOF on a default-yes confirmation is a refusal" \
    test -e "$CONFIRM_HOME/.local/share/applications/ulpm-handler.desktop"

B15_LOG="$TEST_TMP/xdg-bin-home-rm.log"
(
    # shellcheck disable=SC2030,SC2031
    export HOME="$TEST_TMP/xdg-bin-home" XDG_CONFIG_HOME="$TEST_TMP/xdg-bin-home/.config" \
        XDG_DATA_HOME="$TEST_TMP/xdg-bin-home/.local/share" XDG_CACHE_HOME="$TEST_TMP/xdg-bin-home/.cache" \
        XDG_STATE_HOME="$TEST_TMP/xdg-bin-home/.local/state" XDG_BIN_HOME=/usr/bin B15_LOG NO_COLOR=1
    mkdir -p "$HOME"
    # shellcheck disable=SC2317,SC2329
    rm() { printf 'RM %s\n' "$*" >> "$B15_LOG"; }
    export -f rm
    bash "$ROOT_DIR/install.sh" --uninstall -y > "$TEST_TMP/xdg-bin-home.out" 2>&1 || true
)
assert_false "uninstall refuses an unsafe XDG_BIN_HOME before deleting" \
    grep -Fq '/usr/bin/ulpm' "$B15_LOG"

# Verified self-update
# shellcheck disable=SC2031
SELF_TEST_HOME="$HOME"
if command -v tar >/dev/null 2>&1 && command -v sha256sum >/dev/null 2>&1; then
    _build_self_archive() {
        local out="$1" kind="${2:-regular}" stage="$TEST_TMP/self-stage-$RANDOM"
        mkdir -p "$stage/top/lib" "$stage/top/bin"
        printf 'new-lib\n' > "$stage/top/lib/utils.sh"
        printf 'new-bin\n' > "$stage/top/bin/ulpm"
        case "$kind" in
            symlink) ln -s /bin/sh "$stage/top/bin/link" ;;
            hardlink) ln "$stage/top/lib/utils.sh" "$stage/top/lib/dup" ;;
        esac
        tar -czf "$out" -C "$stage" top
    }
    _self_update_run() (
        local tag="$1" archive="$2" root="$TEST_TMP/self-update"
        shift 2
        rm -rf -- "$root"
        mkdir -p "$root/lib" "$root/bin" "$root/cache"
        printf 'old-lib\n' > "$root/lib/utils.sh"
        printf 'old-bin\n' > "$root/bin/ulpm"
        # shellcheck disable=SC2030
        export ULPM_LIB_DIR="$root/lib" ULPM_ROOT_DIR="$root" ULPM_BIN="$root/bin/ulpm" \
            ULPM_CACHE_HOME="$root/cache" ULPM_VERSION=1.0.0
        fetch_github_api() {
            jq -n --arg tag "$tag" '{tag_name:$tag,tarball_url:"https://api.github.com/repos/o/r/tarball/x"}'
        }
        get_github_token() { return 1; }
        cmd_doctor() { return 0; }
        curl() {
            local dest=""
            while (( $# )); do
                case "$1" in
                    -o) dest="$2"; shift 2 ;;
                    -H) shift 2 ;;
                    *) shift ;;
                esac
            done
            cp -- "$archive" "$dest"
        }
        cmd_self_update "$@" > "$root/out" 2>&1
    )

    SELF_OK="$TEST_TMP/self-ok.tar.gz"
    SELF_LINK="$TEST_TMP/self-link.tar.gz"
    SELF_HARD="$TEST_TMP/self-hard.tar.gz"
    _build_self_archive "$SELF_OK" regular
    _build_self_archive "$SELF_LINK" symlink
    _build_self_archive "$SELF_HARD" hardlink
    SELF_SHA_OK="$(sha256sum "$SELF_OK" | awk '{print $1}')"
    SELF_SHA_LINK="$(sha256sum "$SELF_LINK" | awk '{print $1}')"
    SELF_SHA_HARD="$(sha256sum "$SELF_HARD" | awk '{print $1}')"
    SELF_BAD_SHA='0000000000000000000000000000000000000000000000000000000000000000'

    assert_false "self-update refuses an unconfirmed non-official repository" \
        _self_update_run v1.0.1 "$SELF_OK" evil/repo --sha256 "$SELF_SHA_OK"
    assert_true "non-official refusal names the target" \
        grep -Fq 'evil/repo' "$TEST_TMP/self-update/out"
    assert_false "self-update refuses a downgrade" \
        _self_update_run v0.9.0 "$SELF_OK" --sha256 "$SELF_SHA_OK"
    assert_true "downgrade refusal is explicit" \
        grep -Fq 'not strictly newer' "$TEST_TMP/self-update/out"
    assert_false "self-update requires a pinned checksum" \
        _self_update_run v1.0.1 "$SELF_OK"
    assert_true "missing checksum is explained" \
        grep -Fq 'pinned SHA-256 is required' "$TEST_TMP/self-update/out"
    assert_false "self-update refuses a checksum mismatch" \
        _self_update_run v1.0.1 "$SELF_OK" --sha256 "$SELF_BAD_SHA"
    assert_eq "checksum mismatch leaves the installation untouched" "old-lib" \
        "$(cat "$TEST_TMP/self-update/lib/utils.sh")"
    assert_false "self-update refuses an archive with a symlink" \
        _self_update_run v1.0.1 "$SELF_LINK" --sha256 "$SELF_SHA_LINK"
    assert_false "self-update refuses an archive with a hardlink" \
        _self_update_run v1.0.1 "$SELF_HARD" --sha256 "$SELF_SHA_HARD"
    assert_true "self-update applies a checksum-verified archive" \
        _self_update_run v1.0.1 "$SELF_OK" --sha256 "$SELF_SHA_OK"
    assert_eq "verified self-update replaced the library" "new-lib" \
        "$(cat "$TEST_TMP/self-update/lib/utils.sh")"
    assert_eq "verified self-update replaced the binary" "new-bin" \
        "$(cat "$TEST_TMP/self-update/bin/ulpm")"
    assert_false "self-update rollback guard refuses /" \
        _self_update_safe_target / 'library directory'
    assert_false "self-update rollback guard refuses HOME" \
        _self_update_safe_target "$SELF_TEST_HOME" 'library directory'
    assert_true "self-update rollback guard accepts a user install path" \
        _self_update_safe_target "$SELF_TEST_HOME/.local/lib/ulpm" 'library directory'
else
    skip "verified self-update (tar or sha256sum not installed)"
fi

# ulrm publish re-verification and converted-package provenance
ULRM41_ROOT="$TEST_TMP/ulrm41"
ULRM41_PKGS="$ULRM41_ROOT/packages"
ULRM41_FAKE="$ULRM41_ROOT/fakebin"
ULRM41_LOG="$ULRM41_ROOT/ulpm.log"
mkdir -p "$ULRM41_PKGS" "$ULRM41_FAKE" "$ULRM41_ROOT/remote"
cmd_keygen ulrm-release >/dev/null 2>&1
ULRM41_PRIV="$ULPM_KEYS_DIR/ulrm-release.priv"
ULRM41_PUB="$ULPM_KEYS_DIR/ulrm-release.pub"
cp -- "$ULRM41_PUB" "$ULRM41_PKGS/"
printf '{"format":"ulpm-repository-v1","generated":"%s","sequence":1,"packages":[],"revocations":{"keys":[],"packages":[]}}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$ULRM41_PKGS/index.json"
openssl pkeyutl -sign -rawin -inkey "$ULRM41_PRIV" -in "$ULRM41_PKGS/index.json" \
    -out "$ULRM41_PKGS/index.json.sig" 2>/dev/null
printf 'fake package\n' > "$ULRM41_PKGS/demo.lpk"
cat > "$ULRM41_FAKE/ulpm" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "${ULRM41_ULPM_LOG:?}"
case "${1:-}" in
    verify) exit "${FAKE_ULPM_VERIFY_RC:-0}" ;;
esac
exit 0
EOF
chmod 755 "$ULRM41_FAKE/ulpm"

_ulrm41() (
    local method="$1"
    shift
    # shellcheck disable=SC2030,SC2031
    export PATH="$ULRM41_FAKE:$PATH" \
        PUBLISH_METHOD="$method" REPO_DIR="$ULRM41_ROOT/repo" PACKAGES_DIR="$ULRM41_PKGS" \
        KEY_NAME="${TEST_KEY_NAME:-ulrm-release}" GITHUB_REPO="${TEST_GITHUB_REPO:-owner/repo}" \
        GITHUB_BRANCH="${TEST_GITHUB_BRANCH:-main}" REMOTE_PATH="${TEST_REMOTE_PATH:-$ULRM41_ROOT/remote}" \
        ULRM41_ULPM_LOG="$ULRM41_LOG" FAKE_ULPM_VERIFY_RC="${TEST_VERIFY_RC:-0}"
    bash "$ROOT_DIR/bin/ulrm" "$@"
)

ULRM41_OUT=""; ULRM41_RC=0
ULRM41_OUT="$(TEST_VERIFY_RC=0 _ulrm41 local publish 2>&1)" || ULRM41_RC=$?
if (( ULRM41_RC == 0 )); then
    pass "publish re-verifies packages and index"
else
    fail "publish re-verifies packages and index (got: ${ULRM41_OUT//$'\n'/ })"
fi
assert_true "publish used the structured verify command" grep -Fq 'verify' "$ULRM41_LOG"
assert_false "publish refuses placeholder repository target" \
    TEST_GITHUB_REPO=your-user/ulpm-packages _ulrm41 github publish
assert_false "publish refuses rsync option injection" \
    TEST_REMOTE_PATH='--rsh=/bin/sh' _ulrm41 rsync publish
assert_false "publish refuses a package that fails verification" \
    TEST_VERIFY_RC=1 _ulrm41 local publish
assert_false "KEY_NAME path traversal is refused" \
    TEST_KEY_NAME='../evil' _ulrm41 local rebuild
assert_false "add with no existing package is an error" \
    _ulrm41 local add /definitely/not/a/package.lpk

if command -v mksquashfs >/dev/null 2>&1 && command -v unsquashfs >/dev/null 2>&1; then
    PROV_STAGE="$TEST_TMP/provenance-stage"
    PROV_PKG="$TEST_TMP/provenance.lpk"
    mkdir -p "$PROV_STAGE/meta" "$PROV_STAGE/bin"
    printf '#!/bin/sh\nexit 0\n' > "$PROV_STAGE/bin/demo"
    chmod 755 "$PROV_STAGE/bin/demo"
    jq -n '{id:"io.lpk.converted",name:"converted",version:"1.0.0",arch:"all",exec:"bin/demo",
        provenance:{converter:"deb-pack",source:"https://example.com/a.deb",upstream_sha256:"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}' \
        > "$PROV_STAGE/meta/manifest.json"
    mksquashfs "$PROV_STAGE" "$PROV_PKG" -noappend -quiet >/dev/null 2>&1
    PROV_INSPECT="$(cmd_inspect "$PROV_PKG" 2>&1 || true)"
    case "$PROV_INSPECT" in
        *"Converted package provenance"*) pass "inspect marks a converted package" ;;
        *) fail "inspect marks a converted package" ;;
    esac
else
    skip "converted package provenance in inspect (squashfs-tools not installed)"
fi

# Installer: pipe mode must not guess a local tree from $PWD
PIPE_HOME="$TEST_TMP/pipe-home"
FAKE_INSTALL_TREE="$TEST_TMP/fake-install-tree"
mkdir -p "$PIPE_HOME" "$FAKE_INSTALL_TREE"
cp -a "$ROOT_DIR/bin" "$ROOT_DIR/lib" "$FAKE_INSTALL_TREE/" 2>/dev/null || true
PIPE_RC=0
(
    cd "$FAKE_INSTALL_TREE" || exit 1
    # shellcheck disable=SC2002
    cat "$ROOT_DIR/install.sh" | HOME="$PIPE_HOME" \
        XDG_CONFIG_HOME="$PIPE_HOME/.config" XDG_DATA_HOME="$PIPE_HOME/.local/share" \
        XDG_CACHE_HOME="$PIPE_HOME/.cache" XDG_STATE_HOME="$PIPE_HOME/.local/state" \
        NO_COLOR=1 bash -s -- --user --yes --no-deps --without-ulrm --no-integrate >/dev/null 2>&1
) || PIPE_RC=$?
assert_false "pipe install does not use \$PWD as a local source" test -e "$PIPE_HOME/.local/bin/ulpm"
assert_eq "pipe install without a pinned checksum is refused" "1" "$PIPE_RC"
assert_true "installer documents the missing checksum refusal" \
    grep -Fq 'Network installation requires the pinned SHA-256' "$ROOT_DIR/install.sh"

PIPE_RC=0
(
    cd "$FAKE_INSTALL_TREE" || exit 1
    # shellcheck disable=SC2002
    cat "$ROOT_DIR/install.sh" | HOME="$PIPE_HOME" \
        XDG_CONFIG_HOME="$PIPE_HOME/.config" XDG_DATA_HOME="$PIPE_HOME/.local/share" \
        XDG_CACHE_HOME="$PIPE_HOME/.cache" XDG_STATE_HOME="$PIPE_HOME/.local/state" \
        NO_COLOR=1 bash -s -- --user --yes --no-deps --without-ulrm --no-integrate --sums-sha256 bad >/dev/null 2>&1
) || PIPE_RC=$?
assert_eq "pipe install rejects an invalid checksum pin" "1" "$PIPE_RC"

INJECT_HOME="$TEST_TMP/inject-home"
INJECT_MARKER="$TEST_TMP/injected-marker"
mkdir -p "$INJECT_HOME"
INJECT_RC=0
HOME="$INJECT_HOME" XDG_CONFIG_HOME="$INJECT_HOME/.config" XDG_DATA_HOME="$INJECT_HOME/.local/share" \
XDG_CACHE_HOME="$INJECT_HOME/.cache" XDG_STATE_HOME="$INJECT_HOME/.local/state" NO_COLOR=1 \
    bash "$ROOT_DIR/install.sh" --user --yes --no-deps --without-ulrm --no-integrate \
        --bin-dir "$TEST_TMP/bin\$(touch $INJECT_MARKER)" >/dev/null 2>&1 || INJECT_RC=$?
assert_eq "hostile BIN_DIR is refused" "1" "$INJECT_RC"
assert_false "hostile BIN_DIR never executes" test -e "$INJECT_MARKER"

assert_false "self-update refuses an unsupported install layout" \
    _self_update_safe_target /opt/unknown/ulpm 'library directory'

# WAL durability and pending-recovery guards (#39)
TXN39_WAL_DIR="$ULPM_STATE_HOME/wal"
mkdir -p "$TXN39_WAL_DIR"
TXN39_SNAP="$TEST_TMP/txn39-snap"
mkdir -p "$TXN39_SNAP"
printf 'data\n' > "$TXN39_SNAP/file"
assert_true "snapshot sync succeeds normally" _txn_sync_snapshot "$TXN39_SNAP"
TXN39_RC=0
( sync_file() { return 1; }; _txn_sync_snapshot "$TXN39_SNAP" ) || TXN39_RC=$?
assert_eq "snapshot sync failure is reported" "1" "$TXN39_RC"

printf '/nonexistent\n' > "$TXN39_WAL_DIR/pending.wal"
assert_true "pending transaction journal is detected" _txn_pending_recovery
PENDING_OUT=""; PENDING_RC=0
PENDING_OUT="$(cmd_install /does/not/exist 2>&1)" || PENDING_RC=$?
assert_eq "direct install is refused during pending recovery" "1" "$PENDING_RC"
case "$PENDING_OUT" in
    *"recovery is pending"*) pass "direct install explains the pending recovery" ;;
    *) fail "direct install explains the pending recovery (got: ${PENDING_OUT//$'\n'/ })" ;;
esac
PENDING_OUT=""; PENDING_RC=0
PENDING_OUT="$(cmd_remove no-such-app 2>&1)" || PENDING_RC=$?
assert_eq "direct remove is refused during pending recovery" "1" "$PENDING_RC"
case "$PENDING_OUT" in
    *"recovery is pending"*) pass "direct remove explains the pending recovery" ;;
    *) fail "direct remove explains the pending recovery (got: ${PENDING_OUT//$'\n'/ })" ;;
esac
rm -f -- "$TXN39_WAL_DIR/pending.wal"
assert_false "pending journal cleared after cleanup" _txn_pending_recovery

ABANDON_LOCK_LOG="$TEST_TMP/abandon-lock.log"
: > "$ABANDON_LOCK_LOG"
: > "$TXN39_WAL_DIR/abandon.wal"
(
    acquire_lock() { printf 'acquire\n' >> "$ABANDON_LOCK_LOG"; ULPM_LOCK_HELD=1; return 0; }
    release_lock() { printf 'release\n' >> "$ABANDON_LOCK_LOG"; ULPM_LOCK_HELD=0; }
    cmd_transaction_abandon abandon >/dev/null 2>&1
) || true
assert_eq "abandon acquires the transaction lock" "acquire" "$(head -n 1 "$ABANDON_LOCK_LOG" 2>/dev/null || true)"
assert_eq "abandon releases the transaction lock" "release" "$(tail -n 1 "$ABANDON_LOCK_LOG" 2>/dev/null || true)"
# Bounded extraction policy
if command -v tar >/dev/null 2>&1; then
    EXTRACT_STAGE="$TEST_TMP/extract-stage"
    mkdir -p "$EXTRACT_STAGE"
    printf 'payload\n' > "$EXTRACT_STAGE/file"
    ln -s file "$EXTRACT_STAGE/link"
    tar -czf "$TEST_TMP/extract-symlink.tar.gz" -C "$EXTRACT_STAGE" .
    rm -f "$EXTRACT_STAGE/link"
    ln "$EXTRACT_STAGE/file" "$EXTRACT_STAGE/hard"
    tar -czf "$TEST_TMP/extract-hardlink.tar.gz" -C "$EXTRACT_STAGE" .
    rm -f "$EXTRACT_STAGE/hard"
    printf 'two\n' > "$EXTRACT_STAGE/two"
    printf 'three\n' > "$EXTRACT_STAGE/three"
    tar -czf "$TEST_TMP/extract-many.tar.gz" -C "$EXTRACT_STAGE" .

    assert_false "TAR symlink entry is refused" \
        extract_any_payload "$TEST_TMP/extract-symlink.tar.gz" "$TEST_TMP/extract-out-symlink"
    assert_false "TAR hardlink entry is refused" \
        extract_any_payload "$TEST_TMP/extract-hardlink.tar.gz" "$TEST_TMP/extract-out-hardlink"
    assert_false "TAR member count limit is enforced" \
        env ULPM_ARCHIVE_MAX_FILES=2 extract_any_payload "$TEST_TMP/extract-many.tar.gz" "$TEST_TMP/extract-out-many"
    assert_false "TAR byte limit is enforced" \
        env ULPM_ARCHIVE_MAX_BYTES=5 extract_any_payload "$TEST_TMP/extract-many.tar.gz" "$TEST_TMP/extract-out-bytes"
    # shellcheck disable=SC2031
    assert_false "no unbounded tar fallback remains" grep -q 'tar -xf' "$ULPM_LIB_DIR/pack.sh"
    # shellcheck disable=SC2031
    assert_false "no unbounded unzip fallback remains" grep -q 'unzip -q -o' "$ULPM_LIB_DIR/pack.sh"
else
    for _extract_skip in 1 2 3 4 5 6; do
        skip "bounded extraction (tar not installed)"
    done
fi

if command -v mksquashfs >/dev/null 2>&1 && command -v unsquashfs >/dev/null 2>&1; then
    MANIFEST_CAP_STAGE="$TEST_TMP/manifest-cap-stage"
    MANIFEST_CAP_PKG="$TEST_TMP/manifest-cap.lpk"
    mkdir -p "$MANIFEST_CAP_STAGE/meta" "$MANIFEST_CAP_STAGE/bin"
    printf '#!/bin/sh\nexit 0\n' > "$MANIFEST_CAP_STAGE/bin/demo"
    chmod 755 "$MANIFEST_CAP_STAGE/bin/demo"
    jq -n --arg pad "$(head -c 4096 /dev/zero | tr '\0' 'x')" \
        '{id:"io.lpk.bigmanifest",name:"bigmanifest",version:"1.0.0",arch:"all",exec:"bin/demo",description:$pad}' \
        > "$MANIFEST_CAP_STAGE/meta/manifest.json"
    mksquashfs "$MANIFEST_CAP_STAGE" "$MANIFEST_CAP_PKG" -noappend -quiet >/dev/null 2>&1
    assert_true "normal manifest fits the default cap" read_package_manifest "$MANIFEST_CAP_PKG"
    # shellcheck disable=SC2031
    assert_false "oversized manifest is refused" \
        env ULPM_MANIFEST_MAX_BYTES=128 bash -c "source '$ULPM_LIB_DIR/utils.sh'; source '$ULPM_LIB_DIR/permissions.sh'; source '$ULPM_LIB_DIR/manifest.sh'; source '$ULPM_LIB_DIR/pack.sh'; read_package_manifest '$MANIFEST_CAP_PKG' >/dev/null"
else
    skip "manifest size cap (squashfs-tools not installed)"
fi

# Faithful Debian conversion (#15)
EPOCH_CMP=0
semver_compare '1:2.0-1' '2.0-1' || EPOCH_CMP=$?
assert_eq "Debian epoch sorts above a version without epoch" "1" "$EPOCH_CMP"
EPOCH_CMP=0
semver_compare '2.0-1' '1:2.0-1' || EPOCH_CMP=$?
assert_eq "Debian epoch ordering is symmetric" "2" "$EPOCH_CMP"

_version_cmp() {
    local rc=0
    semver_compare "$1" "$2" || rc=$?
    printf '%s\n' "$rc"
}
assert_eq "version order: equality" "0" "$(_version_cmp '1.0' '1.0')"
assert_eq "version order: longer numeric suffix is greater" "1" "$(_version_cmp '1.0.0' '1.0')"
assert_eq "version order: tilde pre-release is lower" "2" "$(_version_cmp '1.0~rc1' '1.0')"
assert_eq "version order: pre-release sequence" "2" "$(_version_cmp '1.0~rc1' '1.0~rc2')"
assert_eq "version order: Debian revision" "1" "$(_version_cmp '1.0-2' '1.0-1')"
assert_eq "version order: numeric segments compare numerically" "1" "$(_version_cmp '1.10' '1.9')"
assert_eq "version order: letter suffix sorts after end" "1" "$(_version_cmp '1.0a' '1.0')"
assert_eq "version order: separators are equivalent" "0" "$(_version_cmp '1.0+1' '1.0_1')"
assert_eq "version order: epoch dominates" "1" "$(_version_cmp '1:0' '0:99')"
assert_eq "version order: missing epoch means zero" "0" "$(_version_cmp '0:2' '2')"

PLAN_MANIFEST='{"id":"io.lpk.plan","name":"plan","version":"1.0","arch":"x86_64","type":"app","runtime":"rt","runtime_abi":"abi1","dependencies":["io.lpk.dep>=1"]}'
PLAN_ENTRY_OK='{"id":"io.lpk.plan","name":"plan","version":"1.0","arch":"amd64","type":"app","runtime":"rt","runtime_abi":"abi1","dependencies":["io.lpk.dep>=1"]}'
assert_true "plan entry matches the manifest" manifest_matches_plan_entry "$PLAN_MANIFEST" "$PLAN_ENTRY_OK"
assert_false "plan entry mismatch: runtime" \
    manifest_matches_plan_entry "$PLAN_MANIFEST" "$(jq -c '.runtime="other"' <<< "$PLAN_ENTRY_OK")"
assert_false "plan entry mismatch: type" \
    manifest_matches_plan_entry "$PLAN_MANIFEST" "$(jq -c '.type="rootfs"' <<< "$PLAN_ENTRY_OK")"
assert_false "plan entry mismatch: dependencies" \
    manifest_matches_plan_entry "$PLAN_MANIFEST" "$(jq -c '.dependencies=[]' <<< "$PLAN_ENTRY_OK")"

if command -v ar >/dev/null 2>&1 && command -v tar >/dev/null 2>&1; then
    DEB_FIXTURE_ROOT="$TEST_TMP/deb-fixture"
    DEB_FIXTURE="$TEST_TMP/ulpm-fixture_1:2.0-1_all.deb"
    DEB_FIXTURE_OUT="$TEST_TMP/ulpm-fixture.lpk"
    mkdir -p "$DEB_FIXTURE_ROOT/DEBIAN" "$DEB_FIXTURE_ROOT/usr/bin"
    chmod 755 "$DEB_FIXTURE_ROOT" "$DEB_FIXTURE_ROOT/DEBIAN"
    DEB_TEST_RELATIONSHIPS=""
    if command -v apt-get >/dev/null 2>&1 && command -v apt-cache >/dev/null 2>&1; then
        DEB_TEST_RELATIONSHIPS=$'Depends: libc6 (>= 2)\nPre-Depends: libc6'
    fi
    {
        printf 'Package: ulpm-fixture\nVersion: 1:2.0-1\nArchitecture: all\n'
        printf 'Maintainer: ULPM Test <test@example.invalid>\n'
        [[ -z "$DEB_TEST_RELATIONSHIPS" ]] || printf '%s\n' "$DEB_TEST_RELATIONSHIPS"
        printf 'Description: ULPM conversion fixture\n'
    } > "$DEB_FIXTURE_ROOT/DEBIAN/control"
    printf '#!/bin/sh\nexit 0\n' > "$DEB_FIXTURE_ROOT/DEBIAN/preinst"
    chmod 755 "$DEB_FIXTURE_ROOT/DEBIAN/preinst"
    printf '#!/bin/sh\nexit 0\n' > "$DEB_FIXTURE_ROOT/usr/bin/ulpm-fixture"
    chmod 755 "$DEB_FIXTURE_ROOT/usr/bin/ulpm-fixture"
    DEB_PAYLOAD_TMP="$TEST_TMP/deb-payload"
    mkdir -p "$DEB_PAYLOAD_TMP"
    tar -czf "$TEST_TMP/control.tar.gz" -C "$DEB_FIXTURE_ROOT/DEBIAN" .
    tar -czf "$TEST_TMP/data.tar.gz" -C "$DEB_FIXTURE_ROOT" --exclude=DEBIAN .
    printf '2.0\n' > "$TEST_TMP/debian-binary"
    ( cd "$TEST_TMP" && ar r "$DEB_FIXTURE" debian-binary control.tar.gz data.tar.gz >/dev/null 2>&1 )
    DEB_FIXTURE_HASH="$(sha256sum "$DEB_FIXTURE" | awk '{print $1}')"

    DEB_PACK_OUT=""; DEB_PACK_RC=0
    DEB_PACK_OUT="$(
        # shellcheck disable=SC2317,SC2329
        apt-cache() { return 0; }
        # shellcheck disable=SC2317,SC2329
        apt-get() { return 0; }
        timeout() { shift; "$@"; }
        cmd_deb_pack "$DEB_FIXTURE" ulpm-fixture "$DEB_FIXTURE_OUT" 2>&1
    )" || DEB_PACK_RC=$?
    if (( DEB_PACK_RC == 0 )); then
        pass "convert a Debian fixture"
    else
        fail "convert a Debian fixture (got: ${DEB_PACK_OUT//$'\n'/ })"
    fi
    DEB_MANIFEST="$(unsquashfs -cat "$DEB_FIXTURE_OUT" meta/manifest.json 2>/dev/null || true)"
    assert_eq "Debian epoch is preserved in the manifest" "1:2.0-1" \
        "$(jq -r '.version' <<< "$DEB_MANIFEST")"
    assert_eq "conversion records its provenance" "deb-pack" \
        "$(jq -r '.provenance.converter' <<< "$DEB_MANIFEST")"
    assert_eq "conversion records the upstream hash" "$DEB_FIXTURE_HASH" \
        "$(jq -r '.provenance.upstream_sha256' <<< "$DEB_MANIFEST")"
    assert_eq "conversion records the origin" "$DEB_FIXTURE" \
        "$(jq -r '.provenance.source' <<< "$DEB_MANIFEST")"
    if command -v apt-get >/dev/null 2>&1 && command -v apt-cache >/dev/null 2>&1; then
        assert_true "conversion records Debian dependencies" \
            jq -e '.provenance.debian_dependencies | index("libc6 (>= 2)") != null' <<< "$DEB_MANIFEST"
    else
        assert_eq "conversion without APT records no Debian dependencies" "0" \
            "$(jq -r '.provenance.debian_dependencies | length' <<< "$DEB_MANIFEST")"
    fi
    assert_true "conversion records maintainer scripts" \
        jq -e '.provenance.maintainer_scripts | index("preinst") != null' <<< "$DEB_MANIFEST"
    assert_true "inspect reports the maintainer script presence" \
        grep -Fq 'maintainer scripts present (NOT executed)' <(cmd_inspect "$DEB_FIXTURE_OUT" 2>&1 || true)
else
    for _deb_skip in 1 2 3 4 5 6 7 8; do
        skip "Debian conversion fidelity (ar/tar not installed)"
    done
fi

# Packaging rootfs detection and ELF bundling bounds (#14)
if command -v gcc >/dev/null 2>&1; then
    C12_ROOT="$TEST_TMP/c12-root"
    mkdir -p "$C12_ROOT/bin"
    cat > "$TEST_TMP/c12-prog.c" <<'EOF'
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
static void mark(void) {
    const char *p = getenv("C12_MARKER");
    if (!p) return;
    int fd = open(p, O_CREAT | O_WRONLY, 0644);
    if (fd >= 0) { (void)write(fd, "x", 1); close(fd); }
}
__attribute__((constructor)) static void ctor(void) { mark(); }
static void *resolver(void) { mark(); return (void *)strlen; }
char *foo(const char *) __attribute__((ifunc("resolver")));
extern int demo(void);
int main(void) { return demo() + (int)(long)foo("abc"); }
EOF
    cat > "$TEST_TMP/c12-lib.c" <<'EOF'
int demo(void) { return 1; }
EOF
    gcc -shared -fPIC -o "$C12_ROOT/bin/libdemo.so" "$TEST_TMP/c12-lib.c"
    gcc -O0 -Wl,-z,now -L"$C12_ROOT/bin" "-Wl,-rpath,\$ORIGIN" \
        -o "$C12_ROOT/bin/prog" "$TEST_TMP/c12-prog.c" -ldemo
    C12_MARKER="$TEST_TMP/c12-marker" bundle_elf_libraries "$C12_ROOT" "" >/dev/null 2>&1 || true
    assert_false "host loader does not execute payload constructors or IFUNC resolvers" \
        test -e "$TEST_TMP/c12-marker"

    C12_LOADER_MARKER="$TEST_TMP/c12-loader-marker"
    C12_RC=0
    # shellcheck disable=SC2317,SC2329
    ( find_host_loader() { : > "$C12_LOADER_MARKER"; return 0; }; bundle_elf_libraries "$C12_ROOT" "" ) >/dev/null 2>&1 || C12_RC=$?
    assert_eq "bundling succeeds without consulting the host loader" "0" "$C12_RC"
    assert_false "bundling never invokes the host loader" test -e "$C12_LOADER_MARKER"
    C12_RC=0
    ( rm -rf -- "${C12_ROOT:?}/lib"; cp() { return 1; }; bundle_elf_libraries "$C12_ROOT" "" ) >/dev/null 2>&1 || C12_RC=$?
    assert_eq "library copy failure fails packaging" "1" "$C12_RC"
else
    for _c12_skip in 1 2 3; do
        skip "ELF bundling execution bound (gcc not installed)"
    done
fi

PACK_FAIL_OUT="$TEST_TMP/pack-fail.lpk"
PACK_FAIL_STAGE="$TEST_TMP/pack-fail-stage"
mkdir -p "$PACK_FAIL_STAGE"
printf 'old artifact\n' > "$PACK_FAIL_OUT"
PACK_FAIL_RC=0
( mksquashfs() { return 1; }; _pack_and_seal "$PACK_FAIL_STAGE" "$PACK_FAIL_OUT" 15 ) >/dev/null 2>&1 || PACK_FAIL_RC=$?
assert_eq "packaging failure is reported" "1" "$PACK_FAIL_RC"
assert_false "packaging failure leaves no artifact" test -e "$PACK_FAIL_OUT"

# Application argv is preserved exactly
ARGS_PKG="$TEST_TMP/args-fixture.lpk"
: > "$ARGS_PKG"
_capture_run_argv() (
    local -a captured=()
    lpk_run_isolated() { captured=("$@"); }
    cmd_run "$@" >/dev/null 2>&1
    printf '%q\n' "${captured[@]}"
)
assert_eq "run argv with an explicit separator" \
    "$(printf '%q\n' --no-gui "$ARGS_PKG" --foo -x)" \
    "$(_capture_run_argv --no-gui "$ARGS_PKG" -- --foo -x)"
assert_eq "run argv without a separator" \
    "$(printf '%q\n' --no-gui "$ARGS_PKG" --foo -x)" \
    "$(_capture_run_argv --no-gui "$ARGS_PKG" --foo -x)"
assert_eq "run argv preserves empty, spaces, globs and newlines" \
    "$(printf '%q\n' --no-gui "$ARGS_PKG" "" "two words" '*' $'line1\nline2')" \
    "$(_capture_run_argv --no-gui "$ARGS_PKG" -- "" "two words" '*' $'line1\nline2')"
assert_eq "run argv preserves multiple separators" \
    "$(printf '%q\n' --no-gui "$ARGS_PKG" -- a -- b)" \
    "$(_capture_run_argv --no-gui "$ARGS_PKG" -- -- a -- b)"
assert_eq "run argv preserves a user-requested literal --" \
    "$(printf '%q\n' --no-gui "$ARGS_PKG" --)" \
    "$(_capture_run_argv --no-gui "$ARGS_PKG" -- --)"
# Rootfs mount-point preparation and declared-type policy (#61)
ROOT61="$TEST_TMP/root61"
mkdir -p "$ROOT61/etc" "$ROOT61/usr/bin"
ln -s usr/bin "$ROOT61/bin"
assert_true "prepare rootfs mount points" _pack_prepare_rootfs_mountpoints "$ROOT61"
for _mp in proc sys dev tmp run var var/tmp home media mnt; do
    assert_true "mount point exists: /$_mp" test -d "$ROOT61/$_mp"
done
assert_true "usrmerge /bin symlink is preserved" test -L "$ROOT61/bin"
mkdir -p "$ROOT61/proc"
printf 'keep\n' > "$ROOT61/proc/marker"
assert_true "pre-existing mount point is accepted" _pack_prepare_rootfs_mountpoints "$ROOT61"
assert_true "pre-existing mount point content is preserved" test -f "$ROOT61/proc/marker"

ROOT61_LINK="$TEST_TMP/root61-link"
mkdir -p "$ROOT61_LINK/etc" "$ROOT61_LINK/usr/bin" "$TEST_TMP/outside61"
ln -s "$TEST_TMP/outside61" "$ROOT61_LINK/proc"
assert_false "symlinked mount point is refused" _pack_prepare_rootfs_mountpoints "$ROOT61_LINK"

ROOT61_FILE="$TEST_TMP/root61-file"
mkdir -p "$ROOT61_FILE/etc" "$ROOT61_FILE/usr/bin"
printf 'not a dir\n' > "$ROOT61_FILE/dev"
assert_false "file mount-point conflict is refused" _pack_prepare_rootfs_mountpoints "$ROOT61_FILE"

assert_eq "declared rootfs type is kept" "rootfs" "$(_pack_resolve_type rootfs true)"
assert_eq "declared app type is kept" "app" "$(_pack_resolve_type app false)"
assert_eq "undeclared rootfs structure is inferred" "rootfs" "$(_pack_resolve_type '' true)"
assert_false "declared app with rootfs structure is refused" _pack_resolve_type app true
assert_false "declared rootfs without structure is refused" _pack_resolve_type rootfs false
# Bounded APT dependency plan (#60)
_deb60_plan_case() (
    local sim="$1" root="$TEST_TMP/deb60" edges="${2:-}"
    rm -rf -- "$root"
    mkdir -p "$root/build" "$root/dpkg"
    cat > "$root/dpkg/status" <<'STATUS'
Package: libc6
Status: install ok installed
Architecture: amd64
Version: 2
Multi-Arch: same
Provides: libc-abi (= 1)
Depends: libc-private

STATUS
    printf '%s\n' "$edges" > "$root/edges"
    export DPKG_ADMINDIR="$root/dpkg"
    _deb_read_control_field() {
        case "$2" in
            Package) printf 'primary\n' ;;
            Version) printf '1.0\n' ;;
            Architecture) printf 'amd64\n' ;;
        esac
    }
    # shellcheck disable=SC2317,SC2329
    apt-get() {
        [[ " $* " == *" --simulate "* ]] && printf '%s\n' "$sim"
        return 0
    }
    apt-cache() {
        local action="" a
        for a in "$@"; do
            [[ "$a" == "show" || "$a" == "depends" ]] && action="$a"
        done
        if [[ "$action" == "show" ]]; then
            local spec="${!#}" name ver
            name="${spec%%=*}"; ver="${spec#*=}"
            printf 'Package: %s\nVersion: %s\nArchitecture: all\nSHA256: %s\nSize: 10\n\n' \
                "$name" "$ver" "$(printf 'a%.0s' {1..64})"
        elif [[ "$action" == "depends" ]]; then
            local pkg="${!#}" p d
            while IFS=$'\t' read -r p d; do
                [[ "$p" == "$pkg" ]] && printf '  Depends: %s\n' "$d"
            done < "$root/edges"
        fi
    }
    timeout() { shift; "$@"; }
    _deb_plan_required_deps "$root/primary.deb" "$root/build"
)
DEB60_SIM=$'Inst primary (1.0 local [amd64])\nInst dep-a (1.0 local [all])\nInst dep-a (1.0 local [all])\nInst dep-b (2.0 local [all])'
assert_true "APT plan resolves transitive dependencies" _deb60_plan_case "$DEB60_SIM"
assert_eq "APT plan deduplicates packages" "2" \
    "$(wc -l < "$TEST_TMP/deb60/build/deb-plan.tsv" | tr -d ' ')"
assert_true "APT plan names host-provided packages" \
    grep -q '^libc6' "$TEST_TMP/deb60/build/host-packages.tsv"

assert_false "APT plan detects dependency cycles" \
    _deb60_plan_case $'Inst primary (1.0 local [amd64])\nInst dep-a (1.0 local [all])\nInst dep-b (1.0 local [all])' \
    $'dep-a\tdep-b\ndep-b\tdep-a'
assert_false "APT plan enforces the package-count limit" \
    ULPM_DEB_MAX_PACKAGES=1 _deb60_plan_case "$DEB60_SIM"
assert_eq "invalid plan limit falls back to the default" "256" "$(_deb_limit nope 256)"

_deb60_download_case() (
    local root="$TEST_TMP/deb60-dl" hash
    rm -rf -- "$root"
    mkdir -p "$root/build" "$root/archive"
    printf 'payload\n' > "$root/archive/demo.deb"
    hash="${1:-$(sha256sum "$root/archive/demo.deb" | awk '{print $1}')}"
    printf 'demo\t1.0\tall\t%s\t%s\n' "$hash" "$(stat -c '%s' "$root/archive/demo.deb")" \
        > "$root/build/deb-plan.tsv"
    _deb_read_control_field() {
        case "$2" in
            Package) printf 'demo\n' ;;
            Version) printf '1.0\n' ;;
            Architecture) printf 'all\n' ;;
        esac
    }
    # shellcheck disable=SC2317,SC2329
    apt-get() { return 0; }
    timeout() { shift; "$@"; }
    _deb_download_required_deps "$root/build/deb-plan.tsv" "$root/archive" "$root/build"
)
assert_true "APT download verifies authenticated hashes" _deb60_download_case
assert_false "APT download rejects a hash mismatch" \
    _deb60_download_case '0000000000000000000000000000000000000000000000000000000000000000'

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
    # shellcheck disable=SC2031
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

# Structured signature verdict (valid AND trusted)
if command -v mksquashfs >/dev/null 2>&1 && command -v unsquashfs >/dev/null 2>&1; then
    _make_sig_test_lpk() {
        local out="$1" desc="$2" signer="${3:-}" stage="$TEST_TMP/sig-stage-$RANDOM"
        mkdir -p "$stage/meta" "$stage/bin"
        printf '#!/bin/sh\nexit 0\n' > "$stage/bin/demo"
        chmod 755 "$stage/bin/demo"
        jq -n --arg d "$desc" \
            '{id:"io.lpk.sigtest",name:"sigtest",version:"1.0.0",arch:"all",exec:"bin/demo",description:$d}' \
            > "$stage/meta/manifest.json"
        rm -f "$out"
        mksquashfs "$stage" "$out" -noappend -quiet >/dev/null
        if [[ -n "$signer" ]]; then
            cmd_sign "$out" "$signer" >/dev/null 2>&1
        fi
    }
    _cmd_verify_quiet() { cmd_verify "$1" >/dev/null 2>&1; }

    SIG_TRAP="$TEST_TMP/sig-trapped.lpk"
    _make_sig_test_lpk "$SIG_TRAP" 'Signature status: valid and trusted.'
    assert_false "inspect-style description does not make a package signed" _cmd_verify_quiet "$SIG_TRAP"

    ULPM_KEYS_DIR="$TEST_TMP/untrusted-keys" cmd_keygen untrusted >/dev/null 2>&1
    UNTRUSTED_FP="$(crypto_fingerprint "$TEST_TMP/untrusted-keys/untrusted.pub")"
    shopt -s nullglob
    for _kf in "$ULPM_CONFIG_HOME/trusted_keys"/*.pub; do
        [[ "$(crypto_fingerprint "$_kf" 2>/dev/null)" == "$UNTRUSTED_FP" ]] && rm -f -- "$_kf"
    done
    shopt -u nullglob
    SIG_UNTRUSTED="$TEST_TMP/sig-untrusted.lpk"
    _make_sig_test_lpk "$SIG_UNTRUSTED" 'untrusted signer' "$TEST_TMP/untrusted-keys/untrusted.priv"
    assert_false "signature from an untrusted key is refused" _cmd_verify_quiet "$SIG_UNTRUSTED"

    SIG_TRUSTED="$TEST_TMP/sig-trusted.lpk"
    _make_sig_test_lpk "$SIG_TRUSTED" 'trusted signer' "$ULPM_KEYS_DIR/testkey.priv"
    assert_true "signature from a trusted key is accepted" _cmd_verify_quiet "$SIG_TRUSTED"

    ULRM_SIG_REPO="$TEST_TMP/ulrm-sig-repo"
    ULRM_SIG_FAKE="$TEST_TMP/ulrm-sig-fake"
    ULRM_SIG_LOG="$TEST_TMP/ulrm-sig.log"
    mkdir -p "$ULRM_SIG_REPO/packages" "$ULRM_SIG_REPO/config/keys" "$ULRM_SIG_FAKE"
    : > "$ULRM_SIG_REPO/config/keys/release_key.priv"
    cat > "$ULRM_SIG_FAKE/ulpm" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "${ULRM_SIG_LOG:?}"
case "${1:-}" in
    verify) exit 1 ;;
    inspect) printf 'Signature status: valid and trusted.\n'; exit 0 ;;
    sign) exit 0 ;;
esac
exit 0
EOF
    chmod 755 "$ULRM_SIG_FAKE/ulpm"
    (
        # shellcheck disable=SC2030,SC2031
        export REPO_DIR="$ULRM_SIG_REPO" PACKAGES_DIR="$ULRM_SIG_REPO/packages" \
            KEY_NAME=release_key ULPM_CONFIG_HOME="$ULRM_SIG_REPO/config" \
            ULRM_SIG_LOG PATH="$ULRM_SIG_FAKE:$PATH"
        bash "$ROOT_DIR/bin/ulrm" add "$SIG_TRAP" >/dev/null 2>&1
    ) || true
    assert_true "ulrm asks for a structured verify verdict" grep -Fq 'verify' "$ULRM_SIG_LOG"
    assert_true "ulrm signs when the structured verdict fails" grep -Fq 'sign' "$ULRM_SIG_LOG"
    assert_false "ulrm no longer greps inspect output" grep -Fq 'inspect' "$ULRM_SIG_LOG"
else
    for _sig_skip in 1 2 3 4 5 6; do
        skip "structured signature verdict (squashfs-tools not installed)"
    done
fi

# Publisher pinning policy and database persistence
assert_true "accept first install without pin" _manage_check_publisher_pin '' 'newfp' demo
assert_true "accept unchanged pin" _manage_check_publisher_pin 'samefp' 'samefp' demo
assert_false "reject publisher key change" _manage_check_publisher_pin 'oldfp' 'newfp' demo
assert_false "reject unsigned upgrade over a pinned app" _manage_check_publisher_pin 'oldfp' '' demo
# shellcheck disable=SC2031
assert_true "allow explicit key rotation" \
    env ULPM_ALLOW_KEY_ROTATION=1 bash -c "source '$ULPM_LIB_DIR/utils.sh'; source '$ULPM_LIB_DIR/manage.sh'; _manage_check_publisher_pin oldfp newfp demo >/dev/null 2>&1"

DB_FILE="$TEST_TMP/installed.db"
FP="0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
assert_true "store database entry with fingerprint" \
    _db_upsert_entry "$DB_FILE" 'io.lpk.demo' 'demo' '1.0.0' 'local' "$FP"
assert_eq "read stored publisher fingerprint" "$FP" \
    "$(_db_get_publisher_fingerprint "$DB_FILE" 'io.lpk.demo' 'demo')"

DB_SYNC_FAIL="$TEST_TMP/db-sync-fail.db"
DB_SYNC_RC=0
( sync_file() { return 1; }; _db_upsert_entry "$DB_SYNC_FAIL" 'io.lpk.sync' 'sync' '1.0' local "$FP" ) >/dev/null 2>&1 || DB_SYNC_RC=$?
assert_eq "database write reports a sync failure" "1" "$DB_SYNC_RC"
assert_false "failed database sync does not commit the entry" \
    grep -Fq 'io.lpk.sync' "$DB_SYNC_FAIL" 2>/dev/null

printf '%s\n' 'io.lpk.legacy|legacy|0.9.0|1700000000|local' > "$TEST_TMP/legacy.db"
assert_false "legacy 5-field entry has no fingerprint" \
    _db_get_publisher_fingerprint "$TEST_TMP/legacy.db" 'io.lpk.legacy' 'legacy'

# app_id / publisher identity binding
IDENTITY_DB="$TEST_TMP/identity.db"
printf '%s\n' 'io.lpk.identity|identity|1.0.0|1700000000|local|fp-owner' > "$IDENTITY_DB"
_identity_test_rc() {
    local rc=0
    _ulpm_run_identity_check "$@" >/dev/null 2>&1 || rc=$?
    printf '%s\n' "$rc"
}
assert_eq "matching app_id and publisher is accepted" "0" \
    "$(_identity_test_rc "$IDENTITY_DB" io.lpk.identity fp-owner)"
assert_eq "different publisher for an installed app_id is refused" "2" \
    "$(_identity_test_rc "$IDENTITY_DB" io.lpk.identity fp-other)"
assert_eq "unsigned package for an installed app_id is refused" "2" \
    "$(_identity_test_rc "$IDENTITY_DB" io.lpk.identity '')"
assert_eq "unknown app_id is treated as not installed" "1" \
    "$(_identity_test_rc "$IDENTITY_DB" io.lpk.unknown fp-owner)"
printf '%s\n' 'io.lpk.legacy-id|legacy|1.0.0|1700000000|local' > "$TEST_TMP/identity-legacy.db"
assert_eq "legacy app without a pinned publisher is refused" "2" \
    "$(_identity_test_rc "$TEST_TMP/identity-legacy.db" io.lpk.legacy-id fp-owner)"

NAME_OWNER_DB="$TEST_TMP/name-owner.db"
printf '%s\n' 'io.lpk.owner-a|shared-name|1.0.0|1700000000|local|fp-a' > "$NAME_OWNER_DB"
assert_true "same app_id and publisher may reuse a name" \
    _manage_assert_name_owner "$NAME_OWNER_DB" shared-name io.lpk.owner-a fp-a
assert_false "another app_id cannot claim a name" \
    _manage_assert_name_owner "$NAME_OWNER_DB" shared-name io.lpk.owner-b fp-a
assert_false "another publisher cannot claim a name" \
    _manage_assert_name_owner "$NAME_OWNER_DB" shared-name io.lpk.owner-a fp-b
NAME_CONFLICT="$(_manage_assert_name_owner "$NAME_OWNER_DB" shared-name io.lpk.owner-b fp-b 2>&1 || true)"
case "$NAME_CONFLICT" in
    *"fp-a"*"fp-b"*|*"fp-b"*"fp-a"*) pass "name conflict names both publishers" ;;
    *) fail "name conflict names both publishers (got: ${NAME_CONFLICT//$'\n'/ })" ;;
esac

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
        printf '{"format":"ulpm-repository-v1","generated":"2026-01-01T00:00:00Z","sequence":1,"base_url":"file://%s","packages":[]}\n' \
            "$TXN_PKGS" > "$TXN_CACHE/repos/r/index.json"
        TXN_HASH="$(sha256sum "$TXN_PKGS/lib9.lpk" | awk '{print $1}')"
        TXN_OK=0
        # shellcheck disable=SC2030
        (
            export ULPM_DB="$TXN_DIR/installed.db"
            export ULPM_APPS_DIR="$TXN_DIR/apps"
            export ULPM_LOCK="$TXN_DIR/installed.db.lock"
            export ULPM_LOCK_FILE="$ULPM_LOCK"
            export ULPM_CACHE_HOME="$TXN_DIR/cache"
            export ULPM_DATA_HOME="$TXN_DIR/data"
            export ULPM_STATE_HOME="$TXN_DIR/state"
            # shellcheck disable=SC2031
            export XDG_DATA_HOME="$TXN_DIR/data"
            export TXN_CACHE TXN_PKGS TXN_LOG TXN_HASH
            # shellcheck disable=SC2317,SC2329
            _repo_cache() { printf '%s/%s\n' "$TXN_CACHE/repos" "$1"; }
            # shellcheck disable=SC2317,SC2329
            _repo_base_url_for() { printf 'file://%s\n' "$TXN_PKGS"; }
            _deps_resolve_plan() {
                jq -cn --arg h "$TXN_HASH" \
                    '{id:"lib9",name:"lib9",version:"1.0.0",arch:"all",repo:"r",file:"lib9.lpk",sha256:$h,constraint:"*"}'
            }
            _repo_fetch() { cp -- "${1#file://}" "$2"; }
            check_package_signature() { return 0; }
            read_package_manifest() { printf '{"id":"lib9","name":"lib9","version":"1.0.0","arch":"all"}\n'; }
            cmd_install() { cat -- "$1" >> "$TXN_LOG"; }
            cmd_repo() { return 0; }
            ULPM_SKIP_REPO_REFRESH=1 cmd_transaction install app9 >/dev/null 2>&1
        ) && TXN_OK=1
        assert_eq "e2e transaction completes with the planned package" "1" "$TXN_OK"
        assert_eq "e2e transaction commits the planned version" "lib9-1.0.0" "$(cat "$TXN_LOG" 2>/dev/null || true)"
        # Consent gating: requested network is not granted without a record,
        # and the sandbox uses the granted set.
        CONSENT_STAGE="$E2E_DIR/stage-consent"
        CONSENT_PKG="$E2E_DIR/consent-1.0.0.lpk"
        CONSENT_MANIFEST='{"id":"io.lpk.consent-e2e","name":"consent-e2e","version":"1.0.0","arch":"all","exec":"bin/demo","permissions":{"network":true}}'
        mkdir -p "$CONSENT_STAGE/meta" "$CONSENT_STAGE/bin"
        printf '#!/bin/sh\nexit 0\n' > "$CONSENT_STAGE/bin/demo"
        chmod 755 "$CONSENT_STAGE/bin/demo"
        printf '%s\n' "$CONSENT_MANIFEST" > "$CONSENT_STAGE/meta/manifest.json"
        mksquashfs "$CONSENT_STAGE" "$CONSENT_PKG" -noappend -quiet >/dev/null
        cmd_sign "$CONSENT_PKG" "$ULPM_KEYS_DIR/e2e-k1.priv" >/dev/null 2>&1

        FAKE_BIN="$E2E_DIR/fakebin"
        mkdir -p "$FAKE_BIN"
        cat > "$FAKE_BIN/bwrap" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" > "${ULPM_FAKE_BWRAP_LOG:?}"
exit 0
EOF
        chmod 755 "$FAKE_BIN/bwrap"

        _run_fake_sandbox() (
            local log="$1" pkg="$2"
            shift 2
            is_proot() { return 1; }
            can_use_fuse() { return 1; }
            # shellcheck disable=SC2030,SC2031
            export PATH="$FAKE_BIN:$PATH"
            # shellcheck disable=SC2030
            export ULPM_FAKE_BWRAP_LOG="$log"
            lpk_run_isolated "$@" "$pkg" >/dev/null 2>&1
        )

        _run_cmd_args() (
            local log="$1" pkg="$2"
            shift 2
            is_proot() { return 1; }
            can_use_fuse() { return 1; }
            # shellcheck disable=SC2030,SC2031
            export PATH="$FAKE_BIN:$PATH" ULPM_FAKE_BWRAP_LOG="$log"
            cmd_run --no-gui "$pkg" "$@" >/dev/null 2>&1
        )

        CONSENT_LOG1="$E2E_DIR/bwrap-no-consent.args"
        _run_fake_sandbox "$CONSENT_LOG1" "$CONSENT_PKG" --no-gui || true
        if grep -Fxq -- '--unshare-net' "$CONSENT_LOG1"; then
            pass "e2e unconsented network request is not granted"
        else
            fail "e2e unconsented network request is not granted"
        fi

        CONSENT_REQ="$(_ulpm_permissions_normalize "$CONSENT_MANIFEST")"
        CONSENT_PUB="$(package_publisher_fingerprint "$CONSENT_PKG" 2>/dev/null || true)"
        _ulpm_consent_write io.lpk.consent-e2e "$CONSENT_REQ" "${CONSENT_PUB:-unknown}" "" >/dev/null 2>&1

        CONSENT_LOG2="$E2E_DIR/bwrap-consented.args"
        _run_fake_sandbox "$CONSENT_LOG2" "$CONSENT_PKG" --no-gui || true
        if grep -Fxq -- '--share-net' "$CONSENT_LOG2"; then
            pass "e2e consented network request is granted"
        else
            fail "e2e consented network request is granted"
        fi
        assert_false "e2e no unconsented media bind" grep -Fq -- '--bind-try /media' "$CONSENT_LOG2"
        assert_false "e2e no unconsented system dbus bind" grep -Fq -- '--bind-try /run/dbus/system_bus_socket' "$CONSENT_LOG2"
        assert_false "e2e no unconsented shared shm" grep -Fq -- '--dev-bind /dev/shm' "$CONSENT_LOG2"

        APP_ARG_LOG="$E2E_DIR/bwrap-app-args.args"
        _run_cmd_args "$APP_ARG_LOG" "$E2E_P2" -- --dash-arg "two words" || true
        assert_true "e2e app receives dash arguments" grep -Fxq -- '--dash-arg' "$APP_ARG_LOG"
        assert_true "e2e app receives arguments with spaces" grep -Fxq -- 'two words' "$APP_ARG_LOG"
        assert_false "e2e app does not receive an injected --" grep -Fxq -- '--' "$APP_ARG_LOG"
        APP_ARG_LOG2="$E2E_DIR/bwrap-app-args-literal.args"
        _run_cmd_args "$APP_ARG_LOG2" "$E2E_P2" -- --dash-arg -- || true
        assert_eq "e2e app receives exactly the user-requested --" "1" \
            "$(grep -Fxc -- '--' "$APP_ARG_LOG2" 2>/dev/null || true)"

        # app_id is bound to its first publisher, including direct-run.
        _identity_lpk() {
            local id="$1" ver="$2" out="$3" signer="$4" name="${5:-${1##*.}}"
            local stage="$E2E_DIR/stage-identity-${id}-${ver}-${name}"
            mkdir -p "$stage/meta" "$stage/bin"
            printf '#!/bin/sh\nexit 0\n' > "$stage/bin/demo"
            chmod 755 "$stage/bin/demo"
            jq -n --arg id "$id" --arg name "$name" --arg ver "$ver" \
                '{id:$id,name:$name,version:$ver,arch:"all",exec:"bin/demo"}' \
                > "$stage/meta/manifest.json"
            rm -f "$out"
            mksquashfs "$stage" "$out" -noappend -quiet >/dev/null
            cmd_sign "$out" "$ULPM_KEYS_DIR/${signer}.priv" >/dev/null 2>&1
        }
        ID_A="$E2E_DIR/identity-a.lpk"
        ID_B="$E2E_DIR/identity-b.lpk"
        ID_C="$E2E_DIR/identity-c.lpk"
        _identity_lpk io.lpk.identity-e2e 1.0.0 "$ID_A" e2e-k1
        _identity_lpk io.lpk.identity-e2e 2.0.0 "$ID_B" e2e-k2
        _identity_lpk io.lpk.ephemeral-e2e 1.0.0 "$ID_C" e2e-k2

        assert_true "e2e install first publisher for an app_id" cmd_install "$ID_A"
        ID_INSTALL_OUT=""; ID_INSTALL_RC=0
        ID_INSTALL_OUT="$(cmd_install "$ID_B" 2>&1)" || ID_INSTALL_RC=$?
        assert_eq "e2e install refuses a second publisher for the same app_id" "1" "$ID_INSTALL_RC"
        case "$ID_INSTALL_OUT" in
            *"Publisher key mismatch"*) pass "e2e install explains the publisher conflict" ;;
            *) fail "e2e install explains the publisher conflict (got: ${ID_INSTALL_OUT//$'\n'/ })" ;;
        esac

        ID_RUN_OUT=""; ID_RUN_RC=0
        ID_RUN_OUT="$(lpk_run_isolated --no-gui "$ID_B" 2>&1)" || ID_RUN_RC=$?
        assert_eq "e2e direct-run refuses a second publisher for the same app_id" "1" "$ID_RUN_RC"
        case "$ID_RUN_OUT" in
            *"installed publisher"*) pass "e2e direct-run explains the publisher conflict" ;;
            *) fail "e2e direct-run explains the publisher conflict (got: ${ID_RUN_OUT//$'\n'/ })" ;;
        esac

        ID_A_LOG="$E2E_DIR/bwrap-identity-owner.args"
        _run_fake_sandbox "$ID_A_LOG" "$ID_A" --no-gui || true
        # shellcheck disable=SC2031
        assert_true "e2e direct-run with matching publisher uses app data" \
            grep -Fq -- "$HOME/.var/app/io.lpk.identity-e2e/home" "$ID_A_LOG"

        EPH_RUNTIME="$E2E_DIR/runtime"
        mkdir -p "$EPH_RUNTIME"
        ID_C_LOG="$E2E_DIR/bwrap-identity-ephemeral.args"
        XDG_RUNTIME_DIR="$EPH_RUNTIME" _run_fake_sandbox "$ID_C_LOG" "$ID_C" --no-gui || true
        assert_true "e2e uninstalled app_id uses ephemeral data" \
            grep -Fq -- "ulpm-ephemeral-io.lpk.ephemeral-e2e" "$ID_C_LOG"
        # shellcheck disable=SC2031
        assert_false "e2e ephemeral data is not the installed app directory" \
            grep -Fq -- "$HOME/.var/app/io.lpk.ephemeral-e2e" "$ID_C_LOG"
        assert_eq "e2e ephemeral data is cleaned up after run" "" \
            "$(find "$EPH_RUNTIME" -maxdepth 1 -name 'ulpm-ephemeral-*' -print 2>/dev/null)"
        _identity_lpk io.lpk.downgrade-e2e 2.0.0 "$E2E_DIR/down-a.lpk" e2e-k1
        _identity_lpk io.lpk.downgrade-e2e 1.0.0 "$E2E_DIR/down-b.lpk" e2e-k1
        assert_true "e2e install the newer version before downgrade" cmd_install "$E2E_DIR/down-a.lpk"
        DOWN_OUT=""; DOWN_RC=0
        DOWN_OUT="$(cmd_install "$E2E_DIR/down-b.lpk" 2>&1)" || DOWN_RC=$?
        assert_eq "e2e downgrade is refused by default" "1" "$DOWN_RC"
        case "$DOWN_OUT" in
            *"Refusing to downgrade"*) pass "e2e downgrade refusal is explicit" ;;
            *) fail "e2e downgrade refusal is explicit (got: ${DOWN_OUT//$'\n'/ })" ;;
        esac
        assert_true "e2e downgrade is allowed per operation" \
            cmd_install --allow-downgrade "$E2E_DIR/down-b.lpk"
        # shellcheck disable=SC2031
        assert_eq "e2e explicit downgrade updated the database" "1.0.0" \
            "$(awk -F'|' -v id='io.lpk.downgrade-e2e' '$1==id {print $3; exit}' "$ULPM_DB")"

        ROOTFS_SRC="$E2E_DIR/rootfs-src"
        ROOTFS_PKG="$E2E_DIR/rootfs-fixture.lpk"
        mkdir -p "$ROOTFS_SRC/etc" "$ROOTFS_SRC/usr/bin"
        printf 'NAME=rootfs-fixture\n' > "$ROOTFS_SRC/etc/os-release"
        printf '#!/bin/sh\nexit 0\n' > "$ROOTFS_SRC/usr/bin/launch.sh"
        chmod 755 "$ROOTFS_SRC/usr/bin/launch.sh"
        if cmd_pack --no-scan "$ROOTFS_SRC" rootfs-fixture "$ROOTFS_PKG" 1.0.0 >/dev/null 2>&1; then
            pass "e2e pack a rootfs fixture"
        else
            fail "e2e pack a rootfs fixture"
        fi
        assert_eq "e2e packed rootfs manifest type" "rootfs" \
            "$(unsquashfs -cat "$ROOTFS_PKG" meta/manifest.json 2>/dev/null | jq -r '.type')"
        assert_eq "e2e packed rootfs entrypoint is absolute" "/usr/bin/launch.sh" \
            "$(unsquashfs -cat "$ROOTFS_PKG" meta/manifest.json 2>/dev/null | jq -r '.exec')"
        assert_true "e2e install the packed rootfs" cmd_install "$ROOTFS_PKG"
        ROOTFS_LOG="$E2E_DIR/bwrap-packed-rootfs.args"
        assert_true "e2e run the packed rootfs" \
            _run_fake_sandbox "$ROOTFS_LOG" "$ROOTFS_PKG" --no-gui
        ROOT_ARG_LOG="$E2E_DIR/bwrap-rootfs-args.args"
        _run_cmd_args "$ROOT_ARG_LOG" "$ROOTFS_PKG" -- --root-arg || true
        assert_true "e2e rootfs receives dash arguments" grep -Fxq -- '--root-arg' "$ROOT_ARG_LOG"
        assert_false "e2e rootfs does not receive an injected --" grep -Fxq -- '--' "$ROOT_ARG_LOG"

        # shellcheck disable=SC2016
        assert_true "packed rootfs contains the mount points" \
            bash -c 'listing="$(unsquashfs -ll "$1" 2>/dev/null)"; for p in proc sys dev tmp run var var/tmp home media mnt; do grep -Eq "squashfs-root/(root/)?$p$" <<< "$listing" || exit 1; done' \
            _ "$ROOTFS_PKG"

        _rootfs_bind_before_proc() {
            local -a args=()
            local i root_line="" proc_line=""
            mapfile -t args < "$1"
            for ((i = 1; i < ${#args[@]} - 1; i++)); do
                if [[ "${args[i-1]}" == "--ro-bind" && "${args[i+1]}" == "/" ]]; then
                    root_line="$i"
                fi
                [[ "${args[i]}" == "--proc" ]] && proc_line="$i"
            done
            [[ -n "$root_line" && -n "$proc_line" ]] && (( root_line < proc_line ))
        }
        assert_true "rootfs bind precedes /proc in bwrap arguments" \
            _rootfs_bind_before_proc "$ROOTFS_LOG"

        _payload_tamper_run() (
            is_proot() { return 1; }
            can_use_fuse() { return 1; }
            # shellcheck disable=SC2317,SC2329
            unsquashfs() {
                local -a args=("$@")
                local pkg="${args[${#args[@]}-1]}"
                command unsquashfs "$@" || return $?
                printf 'X' >> "$pkg"
            }
            # shellcheck disable=SC2030,SC2031
            export PATH="$FAKE_BIN:$PATH" ULPM_FAKE_BWRAP_LOG="$E2E_DIR/bwrap-tamper.args"
            lpk_run_isolated --no-gui "$E2E_P2" >/dev/null 2>&1
        )
        assert_false "payload change during run is detected" _payload_tamper_run

        _identity_lpk io.lpk.owner-a 1.0.0 "$E2E_DIR/name-owner-a.lpk" e2e-k1 shared-name
        _identity_lpk io.lpk.owner-b 1.0.0 "$E2E_DIR/name-owner-b.lpk" e2e-k2 shared-name
        _identity_lpk io.lpk.owner-a 1.0.1 "$E2E_DIR/name-owner-a2.lpk" e2e-k1 shared-name
        assert_true "e2e install the first owner of a name" cmd_install "$E2E_DIR/name-owner-a.lpk"
        NAME_OUT=""; NAME_RC=0
        NAME_OUT="$(cmd_install "$E2E_DIR/name-owner-b.lpk" 2>&1)" || NAME_RC=$?
        assert_eq "e2e direct install refuses a name owned by another publisher" "1" "$NAME_RC"
        case "$NAME_OUT" in
            *"is owned by"*) pass "e2e name conflict explains the ownership" ;;
            *) fail "e2e name conflict explains the ownership (got: ${NAME_OUT//$'\n'/ })" ;;
        esac
        assert_true "e2e same publisher may replace its own name" \
            cmd_install "$E2E_DIR/name-owner-a2.lpk"

        # --strict is a ceiling that consent cannot widen, including rootfs.
        STRICT_STAGE="$E2E_DIR/stage-strict-rootfs"
        STRICT_PKG="$E2E_DIR/strict-rootfs-1.0.0.lpk"
        STRICT_CUSTOM="$E2E_DIR/strict-custom-bind"
        mkdir -p "$STRICT_STAGE/etc" "$STRICT_STAGE/usr/bin" "$STRICT_CUSTOM"
        printf '#!/bin/sh\nexit 0\n' > "$STRICT_STAGE/usr/bin/demo"
        chmod 755 "$STRICT_STAGE/usr/bin/demo"
        printf 'NAME=strict-test\n' > "$STRICT_STAGE/etc/os-release"
        STRICT_MANIFEST="$(jq -cn --arg bind "$STRICT_CUSTOM" '{
            id:"io.lpk.strict-rootfs",name:"strict-rootfs",version:"1.0.0",arch:"all",
            type:"rootfs",exec:"/usr/bin/demo",
            permissions:{network:true,audio:true,gui:true,gpu:true,
                filesystem:{removable:"read-write",custom:[{path:$bind,mode:"read-write"}]},
                devices:{dri:true,input:true,framebuffer:true},
                dbus:{system:true},ipc:{shared_memory:true}}}')"
        printf '%s\n' "$STRICT_MANIFEST" > "$STRICT_STAGE/meta-manifest.json"
        mkdir -p "$STRICT_STAGE/meta"
        mv "$STRICT_STAGE/meta-manifest.json" "$STRICT_STAGE/meta/manifest.json"
        mksquashfs "$STRICT_STAGE" "$STRICT_PKG" -noappend -quiet >/dev/null
        cmd_sign "$STRICT_PKG" "$ULPM_KEYS_DIR/e2e-k1.priv" >/dev/null 2>&1
        STRICT_REQ="$(_ulpm_permissions_normalize "$STRICT_MANIFEST")"
        STRICT_PUB="$(package_publisher_fingerprint "$STRICT_PKG" 2>/dev/null || true)"
        _ulpm_consent_write io.lpk.strict-rootfs "$STRICT_REQ" "${STRICT_PUB:-unknown}" "" >/dev/null 2>&1

        STRICT_LOG="$E2E_DIR/bwrap-strict-rootfs.args"
        DISPLAY=:0 WAYLAND_DISPLAY=wayland-test \
            _run_fake_sandbox "$STRICT_LOG" "$STRICT_PKG" --strict || true
        assert_true "e2e strict rootfs cuts network" grep -Fxq -- '--unshare-net' "$STRICT_LOG"
        assert_false "e2e strict rootfs never shares network" grep -Fxq -- '--share-net' "$STRICT_LOG"
        assert_false "e2e strict rootfs cuts media" grep -Fq -- '--bind-try /media' "$STRICT_LOG"
        assert_false "e2e strict rootfs cuts system dbus" grep -Fq -- '--bind-try /run/dbus/system_bus_socket' "$STRICT_LOG"
        assert_false "e2e strict rootfs cuts shared shm" grep -Fq -- '--dev-bind /dev/shm' "$STRICT_LOG"
        assert_false "e2e strict rootfs cuts audio" grep -Fq -- '--dev-bind-try /dev/snd' "$STRICT_LOG"
        assert_false "e2e strict rootfs cuts input" grep -Fq -- '--dev-bind-try /dev/input' "$STRICT_LOG"
        assert_false "e2e strict rootfs cuts GPU" grep -Fq -- '--dev-bind-try /dev/dri' "$STRICT_LOG"
        assert_false "e2e strict rootfs cuts framebuffer" grep -Fq -- '--dev-bind-try /dev/fb0' "$STRICT_LOG"
        assert_false "e2e strict rootfs cuts custom binds" grep -Fq -- "$STRICT_CUSTOM" "$STRICT_LOG"
        assert_false "e2e strict rootfs cuts X11" grep -Fq -- 'ULPM_HOST_DISPLAY' "$STRICT_LOG"
        assert_true "e2e strict rootfs keeps Wayland" grep -Fq -- 'ULPM_HOST_WAYLAND_DISPLAY' "$STRICT_LOG"
        assert_true "e2e strict rootfs unshares IPC" grep -Fxq -- '--unshare-ipc' "$STRICT_LOG"

        # D-Bus fail-closed: no proxy means no bus unless explicitly unfiltered.
        DBUS_STAGE="$E2E_DIR/stage-dbus"
        DBUS_PKG="$E2E_DIR/dbus-1.0.0.lpk"
        DBUS_RUN="$E2E_DIR/dbus-run"
        mkdir -p "$DBUS_STAGE/meta" "$DBUS_STAGE/bin" "$DBUS_RUN"
        printf '#!/bin/sh\nexit 0\n' > "$DBUS_STAGE/bin/demo"
        chmod 755 "$DBUS_STAGE/bin/demo"
        DBUS_MANIFEST='{"id":"io.lpk.dbus-e2e","name":"dbus-e2e","version":"1.0.0","arch":"all","exec":"bin/demo","permissions":{"gui":true,"dbus":{"session":{"talk":["org.example.App"]}}}}'
        printf '%s\n' "$DBUS_MANIFEST" > "$DBUS_STAGE/meta/manifest.json"
        mksquashfs "$DBUS_STAGE" "$DBUS_PKG" -noappend -quiet >/dev/null
        cmd_sign "$DBUS_PKG" "$ULPM_KEYS_DIR/e2e-k1.priv" >/dev/null 2>&1
        DBUS_REQ="$(_ulpm_permissions_normalize "$DBUS_MANIFEST")"
        DBUS_PUB="$(package_publisher_fingerprint "$DBUS_PKG" 2>/dev/null || true)"
        _ulpm_consent_write io.lpk.dbus-e2e "$DBUS_REQ" "${DBUS_PUB:-unknown}" "" >/dev/null 2>&1

        if command -v python3 >/dev/null 2>&1; then
            python3 - "$DBUS_RUN/bus" <<'PY'
import os, socket, sys
path = sys.argv[1]
try:
    os.unlink(path)
except FileNotFoundError:
    pass
sock = socket.socket(socket.AF_UNIX)
sock.bind(path)
sock.close()
PY
            # shellcheck disable=SC2317,SC2329
            _run_dbus_sandbox() (
                local log="$1"
                shift
                is_proot() { return 1; }
                can_use_fuse() { return 1; }
                # shellcheck disable=SC2317
                command() {
                    if [[ "$1" == "-v" && "$2" == "xdg-dbus-proxy" ]]; then
                        return 1
                    fi
                    builtin command "$@"
                }
                # shellcheck disable=SC2031
                export PATH="$FAKE_BIN:$PATH"
                # shellcheck disable=SC2031
                export ULPM_FAKE_BWRAP_LOG="$log"
                export XDG_RUNTIME_DIR="$DBUS_RUN"
                export DBUS_SESSION_BUS_ADDRESS="unix:path=$DBUS_RUN/bus"
                lpk_run_isolated "$@" "$DBUS_PKG" >/dev/null 2>&1
            )

            DBUS_LOG1="$E2E_DIR/bwrap-dbus-no-proxy.args"
            _run_dbus_sandbox "$DBUS_LOG1" || true
            assert_false "e2e no proxy means no session bus" \
                grep -Fq -- 'DBUS_SESSION_BUS_ADDRESS' "$DBUS_LOG1"

            DBUS_LOG2="$E2E_DIR/bwrap-dbus-unfiltered.args"
            ULPM_DBUS_UNFILTERED=1 _run_dbus_sandbox "$DBUS_LOG2" || true
            assert_true "e2e explicit unfiltered consent allows the bus" \
                grep -Fq -- 'DBUS_SESSION_BUS_ADDRESS' "$DBUS_LOG2"

            DBUS_LOG3="$E2E_DIR/bwrap-dbus-session-mode.args"
            ULPM_SESSION_MODE=xephyr _run_dbus_sandbox "$DBUS_LOG3" || true
            assert_false "e2e session mode alone does not expose the host bus" \
                grep -Fq -- 'ULPM_HOST_DBUS_ADDRESS' "$DBUS_LOG3"

            DBUS_LOG4="$E2E_DIR/bwrap-dbus-session-unfiltered.args"
            ULPM_SESSION_MODE=xephyr ULPM_DBUS_UNFILTERED=1 _run_dbus_sandbox "$DBUS_LOG4" || true
            assert_true "e2e session mode with explicit unfiltered consent exposes host bus" \
                grep -Fq -- 'ULPM_HOST_DBUS_ADDRESS' "$DBUS_LOG4"
        else
            skip "D-Bus integration (python3 unavailable to create a test socket)"
        fi

        if PROOT_TMP_DIR="$E2E_DIR" bash "$ROOT_DIR/bin/ulpm" run --no-gui "$E2E_P2" \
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

        if PROOT_TMP_DIR="$E2E_DIR" ULPM_UNSAFE_NO_SANDBOX=1 bash "$ROOT_DIR/bin/ulpm" run --no-gui "$E2E_P2" \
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

printf '\n%d tests (%d passed), %d failure(s), %d skipped\n' "$TESTS" "$PASSED" "$FAILURES" "$SKIPPED"
(( FAILURES == 0 ))
