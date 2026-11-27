#!/usr/bin/env bash
# No privilege, package installation, real credentials or live installation.
# Subshells intentionally isolate fixture state; Nginx strings are literal.
# shellcheck disable=SC2030,SC2031,SC2016
set -Eeuo pipefail
umask 077
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
INSTALLER=$ROOT/install.sh
WORK=$(mktemp -d "${TMPDIR:-/tmp}/osduo-tests.XXXXXXXX")
trap 'rm -rf -- "$WORK"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
pass() { printf 'PASS: %s\n' "$*"; }
expect() { if ! "$@"; then fail "Expectation failed: ${FUNCNAME[1]} line ${BASH_LINENO[0]}"; fi; }
reject() { if "$@"; then fail "Unexpected success: ${FUNCNAME[1]} line ${BASH_LINENO[0]}"; fi; }
has() { grep -Fq -- "$2" "$1"; }

bash -n "$INSTALLER"
bash -n "$ROOT/tests/validate.sh"
"${SHELLCHECK:-shellcheck}" "$INSTALLER" "$ROOT/tests/validate.sh"
pass 'Bash syntax and ShellCheck'

python3 - "$INSTALLER" <<'PY'
import pathlib, sys
script = pathlib.Path(sys.argv[1]).read_text().splitlines()
start = None
count = 0
for i, line in enumerate(script):
    if "<<'PY'" in line:
        assert start is None
        start = i + 1
    elif start is not None and line == "PY":
        compile("\n".join(script[start:i]), f"install.sh:{start+1}", "exec")
        start = None
        count += 1
assert start is None and count >= 5
PY
pass 'Embedded Python syntax'

(
    # shellcheck source=install.sh
    source "$INSTALLER"
    expect valid_site frappe.example.org
    for s in '../example.org' 'a..b' '-site.org' 'site-.org' 'site.org/path' \
        '127.0.0.1' '.example.org' 'example.org.' 'example.org/;' 'UPPER.example.org'; do
        reject valid_site "$s"
    done
    expect valid_user frappe_ops
    reject valid_user root
    reject valid_user user:0
    expect valid_zone Etc/UTC
    reject valid_zone '../zoneinfo/Etc/UTC'
    reject valid_zone zone.tab
    expect valid_app business_connect
    reject valid_app 'osduo-app'
    reject valid_app '../../frappe'
    expect valid_repo 'https://github.com/example-org/app'
    reject valid_repo 'https://github.com.evil.example/example-org/app'
    reject valid_repo 'https://token@github.com/example-org/app'
    reject valid_repo 'http://github.com/example-org/app'
    reject valid_repo 'https://github.com/example-org/app?token=x'
    expect valid_ref release/1.2.3
    for ref in --upload-pack .. tag//name HEAD refs/heads/main branch/.secret branch.lock/foo 'main;id'; do
        reject valid_ref "$ref"
    done
    expect supported_host ubuntu 24.04 amd64
    expect supported_host ubuntu 26.04 amd64
    reject supported_host ubuntu 26.04 arm64
    reject supported_host debian 26.04 amd64
    reject supported_host ubuntu 25.10 amd64
    expect set_versions 15 24.04
    expect test "$PYTHON_SERIES/$NODE_MAJOR/$DB_SERIES/$REDIS_MAJOR" = 3.12/22/10.11/7
    expect set_versions 16 24.04
    expect test "$DB_SERIES/$DB_ORIGIN/$PDF" = 11.8/MariaDB/chromium
    expect set_versions 15 26.04
    expect test "$DB_SERIES/$DB_ORIGIN/$REDIS_MAJOR" = 11.8/Ubuntu/8
    expect set_versions 16 26.04
    expect test "$PYTHON_SERIES/$NODE_MAJOR/$DB_SERIES/$REDIS_MAJOR" = 3.14/24/11.8/8
    reject set_versions 17 26.04
)
pass 'Inputs, OS and runtime selection'

(
    # shellcheck source=install.sh
    source "$INSTALLER"
    VERSION=16
    standard_matrix
    add_standard india_compliance
    add_standard hrms
    add_standard helpdesk
    add_standard erpnext
    resolve_apps
    expect test "${ORDER[*]}" = 'erpnext india_compliance hrms telephony helpdesk'
    APPS+=(custom_sample)
    DEP[custom_sample]='hrms helpdesk' ON_SITE[custom_sample]=yes
    resolve_apps
    expect test "${ORDER[*]}" = 'erpnext india_compliance hrms telephony helpdesk custom_sample'
    if (DEP[erpnext]=custom_sample; resolve_apps) > "$WORK/cycle" 2>&1; then fail 'Dependency cycle accepted'; fi
    has "$WORK/cycle" 'cycle at'
    if (DEP[custom_sample]=missing_app; resolve_apps) > "$WORK/missing" 2>&1; then fail 'Missing dependency accepted'; fi
    has "$WORK/missing" 'requires missing application'
    if (ON_SITE[hrms]=n; resolve_apps) > "$WORK/bench-only" 2>&1; then fail 'Bench-only dependency accepted'; fi
    has "$WORK/bench-only" 'requires hrms on the site'

    if (VERSION=15 PROFILE=4; profile_apps) > "$WORK/bc15" 2>&1; then fail 'v15 Business Connect accepted'; fi
    has "$WORK/bc15" 'requires Frappe v16'
)
pass 'Standard and custom dependencies, cycles and unsupported profiles'

mkdir "$WORK/alone"
cp -- "$INSTALLER" "$WORK/alone/install.sh"
plan() {
    (cd "$WORK/alone"; bash ./install.sh --plan --target "$1") > "$WORK/plan" 2> "$WORK/prompts"
}
plan 24.04 <<'IN'
15
1
n
frappe.example.org
frappe
Etc/UTC
1
y
n
n
1
4
2
1
IN
has "$WORK/plan" 'frappe @ version-15 [site]'
has "$WORK/plan" 'developer mode: 1'
reject has "$WORK/plan" 'erpnext @'
reject has "$WORK/prompts" 'password'

plan 26.04 <<'IN'
16
4
https://github.com/example-org/example-business
v1.2.3
auto
2
business.example.org
frappe
Etc/UTC
2


2
admin@example.org
93.184.216.34
4
2
1
IN
has "$WORK/plan" 'crm @ main [site]'
has "$WORK/plan" 'custom auto @ v1.2.3 [private; site: yes]'
has "$WORK/plan" 'UFW: y; Fail2ban: y; HTTPS: yes'
reject has "$WORK/plan" 'erpnext @'
reject has "$WORK/plan" 'example-business'
reject has "$WORK/prompts" 'GitHub PAT (Contents'

plan 24.04 <<'IN'
16
3
y
https://github.com/example-org/example-app.git
release/v1
example_app
1
n
y
https://github.com/example-org/another-app
main
another_app
1
y
n
frappe.example.org
frappe
Etc/UTC
1
n
n
n
1
0
2
1
IN
has "$WORK/plan" 'erpnext @ version-16 [site]'
has "$WORK/plan" 'hrms @ version-16 [site]'
has "$WORK/plan" 'custom example_app @ release/v1 [public; site: n]'
has "$WORK/plan" 'custom another_app @ main [public; site: yes]'
if plan 24.04 <<'IN'
16
1
y
https://github.com/example-org/example-app
main
example_app
1
y
y
https://github.com/EXAMPLE-ORG/example-app.git
IN
then fail 'Duplicate repository accepted'; fi
has "$WORK/plan" 'Duplicate repository'
reject bash "$INSTALLER" --plan --target 22.04 >/dev/null
reject bash "$INSTALLER" --target 24.04 >/dev/null
expect test "$(bash "$INSTALLER" --version)" = 1.0.0
expect test "$(find "$WORK/alone" -mindepth 1 | wc -l)" -eq 1
pass 'Standalone, ERPNext/HRMS, Business Connect and multiple custom plan paths; no installer side effects'

(
    # shellcheck source=install.sh
    source "$INSTALLER"
    # Replace only the account-switching boundary; everything stays in WORK.
    app_at() { (cd -- "$1"; shift; "$@"); }
    APP_HOME=$WORK
    mkdir -p "$WORK/app/demo_app"
    cat > "$WORK/app/demo_app/hooks.py" <<'PY'
raise RuntimeError("Importing app code during inspection is a test failure")
app_name = "demo_app"
required_apps = ["frappe/erpnext", "resilient-tech/india-compliance"]
PY
    cat > "$WORK/app/pyproject.toml" <<'TOML'
[project]
name = "demo_app"
[tool.bench.frappe-dependencies]
frappe = ">=15,<17"
crm = ">=1"
TOML
    expect test "$(inspect_app "$WORK/app" auto)" = 'demo_app crm erpnext india_compliance'
    mkdir "$WORK/app/ambiguous"
    : > "$WORK/app/ambiguous/hooks.py"
    reject inspect_app "$WORK/app" auto 2>/dev/null
    expect test "$(inspect_app "$WORK/app" demo_app)" = 'demo_app crm erpnext india_compliance'
    printf '\nrequired_apps += ["unexpected"]\n' >> "$WORK/app/demo_app/hooks.py"
    reject inspect_app "$WORK/app" demo_app 2>/dev/null

    # Check ref parsing with mock ls-remote output (no network).
    git_fetch() { cat "$WORK/remote"; }
    revision=0123456789abcdef0123456789abcdef01234567
    printf '%s\trefs/heads/main\n' "$revision" > "$WORK/remote"
    expect test "$(remote_revision '' https://github.com/example-org/app.git main)" = "$revision"
    printf '%s\trefs/tags/main\n' "$revision" >> "$WORK/remote"
    reject remote_revision '' https://github.com/example-org/app.git main
    printf '%040d\trefs/tags/v1\n%s\trefs/tags/v1^{}\n' 1 "$revision" > "$WORK/remote"
    expect test "$(remote_revision '' https://github.com/example-org/app.git v1)" = "$revision"
)
pass 'Non-executable app metadata inspection and branch/tag disambiguation'

(
    # shellcheck source=install.sh
    source "$INSTALLER"
    TMP=$WORK/auth
    mkdir -m 0700 "$TMP"
    LOG=$WORK/auth.log
    : > "$LOG"
    dummy=github_test_only_a0b1c2d3e4f5g6h7
    GITHUB_PAT=$dummy
    write_git_helper
    write_git_credential 'example-org/private-app.git' example-user
    expect test "$(stat -c %a "$TMP/github.credential")" = 600
    expect test "$(stat -c %a "$TMP/git-credential-osduo")" = 755
    unset GITHUB_PAT
    scoped_git() {
        GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0 \
            git -c credential.helper= -c "credential.helper=$TMP/git-credential-osduo" \
            -c credential.useHttpPath=true credential "$@"
    }
    output=$(scoped_git fill <<< $'protocol=https\nhost=github.com\npath=example-org/private-app.git\n')
    [[ $output == *"username=example-user"* && $output == *"password=$dummy"* ]] || fail 'Git credential protocol did not match'
    for input in \
        $'protocol=https\nhost=example.org\npath=example-org/private-app.git\n' \
        $'protocol=http\nhost=github.com\npath=example-org/private-app.git\n' \
        $'protocol=https\nhost=github.com\npath=example-org/other.git\n'; do
        reject scoped_git fill <<< "$input" >/dev/null 2>&1
    done
    # Git's store/erase verbs must not create or alter material.
    before=$(sha256sum "$TMP/github.credential")
    "$TMP/git-credential-osduo" store <<< 'password=not-stored'
    "$TMP/git-credential-osduo" erase <<< 'password=not-erased'
    expect test "$(sha256sum "$TMP/github.credential")" = "$before"
    mkdir "$TMP/bootstrap"
    reject temporary_clean
    rm -f "$TMP/github.credential" "$TMP/git-credential-osduo"
    rmdir "$TMP/bootstrap"
    temporary_clean
    expect test ! -e "$WORK/auth"
    reject has "$LOG" "$dummy"
)

for result in success failure interrupt; do
    rc=0
    (
        # shellcheck source=install.sh
        source "$INSTALLER"
        TMP=$WORK/cleanup-$result
        LOG=$WORK/cleanup.log
        mkdir "$TMP"
        DB_ADMIN=osduoprov0000
        # Invoked by the installer's EXIT trap.
        # shellcheck disable=SC2329
        db_root() {
            if [[ ${1-} == -e ]]; then
                printf '0\n'
            else
                cat > "$WORK/drop-$result"
            fi
        }
        GITHUB_PAT=github_dummy_not_a_real_token
        write_git_credential 'example-org/private-app.git' example-user
        trap cleanup EXIT
        trap 'exit 143' TERM
        case $result in success) exit 0;; failure) exit 9;; interrupt) kill -TERM "$BASHPID";; esac
    ) > "$WORK/output-$result" 2>&1 || rc=$?
    case $result in success) expect test "$rc" = 0;; failure) expect test "$rc" = 9;; interrupt) expect test "$rc" = 143;; esac
    expect test ! -e "$WORK/cleanup-$result"
    has "$WORK/drop-$result" "DROP USER IF EXISTS 'osduoprov0000'@'localhost'"
    reject has "$WORK/output-$result" 'github_dummy_not_a_real_token'
done
reject has "$WORK/cleanup.log" 'github_dummy_not_a_real_token'
pass 'Scoped Git credential helper, modes, no log leakage and cleanup on success/failure/signal'

(
    # shellcheck source=install.sh
    source "$INSTALLER"
    unset SSH_CONNECTION
    ss() {
        case $* in
            '-H -lntp') printf '%s\n' 'LISTEN 0 128 0.0.0.0:2222 0.0.0.0:* users:(("sshd",pid=100,fd=3))' ;;
            '-H -lnt') printf '%s\n' 'LISTEN 0 128 0.0.0.0:2222 0.0.0.0:*' 'LISTEN 0 128 127.0.0.1:3306 0.0.0.0:*'
                if [[ ${EXTRA_TCP:-n} == y ]]; then printf '%s\n' 'LISTEN 0 128 0.0.0.0:9090 0.0.0.0:*'; fi ;;
            '-H -lnu') printf '%s\n' 'UNCONN 0 0 0.0.0.0:68 0.0.0.0:*'
                if [[ ${EXTRA_UDP:-n} == y ]]; then printf '%s\n' 'UNCONN 0 0 0.0.0.0:51820 0.0.0.0:*'; fi ;;
            *) return 1 ;;
        esac
    }
    systemctl() {
        case $1 in
            is-active) return 0 ;;
            show) printf '[::]:2223 (Stream)\n' ;;
            *) return 1 ;;
        esac
    }
    find_ssh
    expect test "$SSH_PORTS" = $'2222\n2223'
    expect check_new_firewall_listeners
    if (EXTRA_TCP=y; check_new_firewall_listeners) > "$WORK/extra-tcp"; then fail 'Non-SSH listener accepted'; fi
    if (EXTRA_UDP=y; check_new_firewall_listeners) > "$WORK/extra-udp"; then fail 'VPN-style listener accepted'; fi
    has "$WORK/extra-tcp" '9090'
    has "$WORK/extra-udp" '51820'
)
pass 'Firewall guard preserves nonstandard and socket-activated SSH and refuses unreviewed listeners'

(
    # shellcheck source=install.sh
    source "$INSTALLER"
    SITE=frappe.example.org TLS=2
    BENCH_DIR=/home/frappe/frappe-bench SITE_DIR=/home/frappe/frappe-bench/sites/frappe.example.org
    render_nginx http > "$WORK/site-http.conf"
    render_nginx https > "$WORK/site-https.conf"
    has "$WORK/site-http.conf" 'deny all;'
    has "$WORK/site-https.conf" 'return 301 https://frappe.example.org$request_uri;'
    has "$WORK/site-https.conf" 'location ^~ /protected/private/files/'
    has "$WORK/site-https.conf" 'internal;'
    has "$WORK/site-https.conf" 'proxy_set_header X-Forwarded-For $remote_addr;'
    has "$WORK/site-https.conf" 'proxy_set_header X-Frappe-Socket-Secret "";'
    reject has "$WORK/site-https.conf" '$proxy_add_x_forwarded_for'
)
if [[ -n ${NGINX_TEST_BIN:-} ]]; then
    openssl req -newkey rsa:2048 -nodes -x509 -days 1 -subj /CN=frappe.example.org \
        -keyout "$WORK/privkey.pem" -out "$WORK/fullchain.pem" >/dev/null 2>&1
    for mode in http https; do
        sed -i -e "s@/etc/letsencrypt/live/frappe.example.org/@$WORK/@g" \
            -e "s@/var/log/nginx/osduo-frappe-access.log@$WORK/access.log@" \
            -e 's/\(listen [^ ]*\)443/\14443/' -e 's/\(listen [^ ]*\)80/\18080/' \
            "$WORK/site-$mode.conf"
        cat > "$WORK/nginx.conf" <<CONF
pid $WORK/nginx.pid;
lock_file $WORK/nginx.lock;
error_log $WORK/nginx-error.log;
events {}
http {
    log_format main '\$remote_addr';
    access_log off;
    client_body_temp_path $WORK/body;
    proxy_temp_path $WORK/proxy;
    fastcgi_temp_path $WORK/fastcgi;
    scgi_temp_path $WORK/scgi;
    uwsgi_temp_path $WORK/uwsgi;
    include $WORK/site-$mode.conf;
}
CONF
        "$NGINX_TEST_BIN" -t -p "$WORK/" -c "$WORK/nginx.conf" -e stderr
    done
    pass 'Generated HTTP and HTTPS Nginx configuration syntax'
else
    pass 'Generated Nginx security directives (optional nginx -t not requested)'
fi

reject grep -niE 'ansible|references/|semaphore' "$INSTALLER"
reject grep -nE 'https://[^ /]+@github\.com|sslVerify=false|GIT_SSL_NO_VERIFY|credential\.helper=store' "$INSTALLER"
pass 'No private URL or runtime dependency on local references or automation platform'
printf '%s\n' 'Development checks passed. VM acceptance is still pending.'
