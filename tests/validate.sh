#!/usr/bin/env bash
# No privilege, package installation, real credentials or live installation.
# Subshells isolate fixture state; Nginx strings are literal; mocks and fixture
# variables are consumed by the dynamically sourced installer, linted separately.
# shellcheck disable=SC2030,SC2031,SC2016,SC2034,SC1091,SC2329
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
row() {
    awk -v key="$2" -v expected="$3" '
        { line=$0; sub(/^ +/, "", line); sub(/ +: /, "\t", line);
          if (line==key "\t" expected) match_found=1 }
        END { exit !match_found }
    ' "$1"
}
# Check the ownership requested by real writers. Non-root test runs cannot chown
# to root, so leave the fixture owned by the caller after checking the arguments.
mock_root_owner() {
    local requested=${*: -2:1}
    [[ $requested == 0:0 || $requested == root:root ]] || return 1
    printf '%s\n' "$requested" >> "$WORK/ownership"
    if (( EUID == 0 )); then command chown "$@"; fi
}

bash -n "$INSTALLER"
bash -n "$ROOT/tests/validate.sh"
bash -n "$ROOT/tests/integration-bootstrap.sh"
bash -n "$ROOT/tests/dependency-resolution.sh"
bash -n "$ROOT/tests/integration-fail2ban.sh"
"${SHELLCHECK:-shellcheck}" "$INSTALLER"
"${SHELLCHECK:-shellcheck}" "$ROOT/tests/validate.sh"
"${SHELLCHECK:-shellcheck}" "$ROOT/tests/integration-bootstrap.sh"
"${SHELLCHECK:-shellcheck}" "$ROOT/tests/dependency-resolution.sh"
"${SHELLCHECK:-shellcheck}" "$ROOT/tests/integration-fail2ban.sh"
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
    declare -A DEP ON_SITE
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
row "$WORK/plan" 'Frappe Framework' 'version-15 (Site)'
row "$WORK/plan" 'Developer mode' Enabled
has "$WORK/prompts" 'Background workers per group [1]:'
has "$WORK/plan" 'scheduled jobs, emails, reports and imports'
row "$WORK/plan" 'Total background worker processes' 2
row "$WORK/plan" 'Scheduler processes' 1
has "$WORK/plan" 'within 5% of the target'
reject row "$WORK/plan" ERPNext 'version-15 (Site)'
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
row "$WORK/plan" 'Frappe CRM' 'main (Site)'
row "$WORK/plan" 'Custom app: auto' v1.2.3
row "$WORK/plan" 'Access / destination' 'private / Site'
row "$WORK/plan" UFW Selected
row "$WORK/plan" Fail2ban Selected
row "$WORK/plan" 'Web access' "HTTPS (Let's Encrypt)"
reject row "$WORK/plan" ERPNext 'version-16 (Site)'
reject has "$WORK/plan" 'example-business'
reject has "$WORK/prompts" 'GitHub PAT (hidden)'
reject has "$WORK/prompts" 'Install on site?'
reject has "$WORK/prompts" 'Enable Frappe developer mode'
has "$WORK/prompts" 'Certificate registration email'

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
row "$WORK/plan" ERPNext 'version-16 (Site)'
row "$WORK/plan" 'Frappe HRMS' 'version-16 (Site)'
row "$WORK/plan" 'Custom app: example_app' release/v1
row "$WORK/plan" 'Access / destination' 'public / Bench only'
row "$WORK/plan" 'Custom app: another_app' main
plan 24.04 <<'IN'
16
1
y
https://github.com/example-org/example-app
main
example_app
1
y
y
http://github.com/example-org/example-app
https://fixture-user:fixture-password@github.com/example-org/example-app
https://github.com/example-org/example-app?ref=main
https://github.com/EXAMPLE-ORG/example-app.git
https://github.com/example-org/replacement.git
main
replacement_app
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
has "$WORK/prompts" 'Duplicate repositories are not allowed'
expect test "$(grep -c 'Duplicate repositories are not allowed' "$WORK/prompts")" = 4
reject has "$WORK/prompts" 'fixture-password'
reject has "$WORK/plan" 'fixture-password'
row "$WORK/plan" 'Custom app: replacement_app' main
reject bash "$INSTALLER" --plan --target 22.04 >/dev/null
reject bash "$INSTALLER" --target 24.04 >/dev/null
expect test "$(bash "$INSTALLER" --version)" = 1.0.0-rc.9
expect test "$(find "$WORK/alone" -mindepth 1 | wc -l)" -eq 1
pass 'Standalone, ERPNext/HRMS, Business Connect and multiple custom plan paths; no installer side effects'

TERM=xterm plan 24.04 <<'IN'
17
15
4
5
n
y
y
n
n
n
n
not-a-domain
frappe.example.org
root
frappe
Etc/UTC
1
n
n
n
1
4
2
1
IN
expect test "$(grep -E '^[0-9][0-9] / ' "$WORK/plan" | cut -c1-2 | paste -sd,)" = '01,02,03,04,05,06,07,08,09'
for group in Platform 'Site configuration' Applications 'Runtime components' 'Resource allocation' 'Security and web access'; do
    grep -Fxq -- "$group" "$WORK/plan"
done
has "$WORK/plan" ' OSDuo Frappe Installer'
has "$WORK/plan" 'Version 1.0.0-rc.9 | '
has "$WORK/plan" '  4. OSDuo Business Connect (v16 only)'
has "$WORK/plan" '  5. Custom application selection'
has "$WORK/prompts" 'Invalid selection. Business Connect requires Frappe v16.'
has "$WORK/prompts" 'Invalid input. Use a DNS name'
has "$WORK/prompts" 'Invalid input. Use a valid non-root Linux username.'
row "$WORK/plan" 'India Compliance' 'version-15 (Site)'
row "$WORK/plan" ERPNext 'version-15 (Site)'
reject has "$WORK/prompts" 'Certificate registration email'
reject has "$WORK/plan" $'\033'
reject has "$WORK/prompts" $'\033'
python3 - "$WORK/plan" "$WORK/prompts" <<'PY'
import pathlib, sys
menu, prompts = (pathlib.Path(p).read_text() for p in sys.argv[1:])
assert "  15. Frappe v15\n  16. Frappe v16\n" in menu
assert "  1. HTTP only\n  2. Public HTTPS" in menu
apps = ["ERPNext", "Frappe HRMS", "India Compliance", "Frappe CRM", "Frappe Helpdesk", "Frappe Insights"]
assert "\n" + "\n\n".join(f"Install {app}? (y/n) [n]: " for app in apps) + "\n" in prompts
assert prompts.count("Select Frappe version [16]:") == 2
assert prompts.count("Select installation profile [1]:") == 2
PY
pass 'Numbered sections, spaced and vertical choices, human app names, retries and plain structured plans'

mkdir "$WORK/service-bin"
install -m 0755 "$ROOT/tests/service-command-fixture.py" "$WORK/service-bin/probe"
for cmd in systemctl fail2ban-client journalctl supervisorctl; do ln -s probe "$WORK/service-bin/$cmd"; done
(
    # shellcheck source=install.sh
    source "$INSTALLER"
    export PATH="$WORK/service-bin:$PATH" SERVICE_CALLS="$WORK/service-calls" SERVICE_CASE
    LOG=$WORK/service.log
    FAIL2BAN_POLL_SECONDS=0.04
    for SERVICE_CASE in ready activating socket_delay jail_delay failed inactive socket jail hang wrong_ping wrong_jail; do
        : > "$SERVICE_CALLS"
        : > "$LOG"
        case $SERVICE_CASE in
            ready|activating|socket_delay|jail_delay)
                expect fail2ban_readiness 2
                has "$LOG" 'Fail2ban readiness: ready;'
                if [[ $SERVICE_CASE == ready ]]; then
                    expect test "$(grep -c '^systemctl is-active' "$SERVICE_CALLS")" = 1
                else
                    (( $(grep -c '^systemctl is-active' "$SERVICE_CALLS") >= 3 ))
                fi ;;
            *)
                # Use a short deadline, including when a client would hang for 30 seconds.
                started=$EPOCHREALTIME
                reject fail2ban_readiness 0.45
                ended=$EPOCHREALTIME
                awk -v start="$started" -v end="$ended" 'BEGIN {exit !(end-start >= .44 && end-start < 2.5)}'
                has "$LOG" 'Fail2ban service status: ActiveState='
                has "$LOG" 'Fail2ban recent journal (classified; raw text omitted):'
                has "$LOG" 'configuration failure reported'
                case $SERVICE_CASE in
                    failed) has "$LOG" 'service failed'; has "$LOG" 'Result=exit-code'; has "$LOG" 'ExecMainStatus=255' ;;
                    inactive) has "$LOG" 'service not active'; has "$LOG" 'SubState=dead' ;;
                    socket) has "$LOG" 'control endpoint unavailable (exit 1)' ;;
                    jail) has "$LOG" 'Fail2ban ping outcomes: pong'; has "$LOG" 'SSH jail not available (exit 1)' ;;
                    hang) has "$LOG" 'last ping=command timed out' ;;
                    wrong_ping) has "$LOG" 'unexpected ping response' ;;
                    wrong_jail) has "$LOG" 'unexpected jail status response' ;;
                esac ;;
        esac
        reject has "$SERVICE_CALLS" 'restart'
        for sensitive in '192.0.2.41' 'fixture_pat_DO_NOT_LOG' 'temporary-auth'; do reject has "$LOG" "$sensitive"; done
    done
    : > "$SERVICE_CALLS"
    BAN=y SSH_PORTS=2222 TLS=1 SERVICE_CASE=socket_delay FAIL2BAN_READY_SECONDS=2 validate_services
    has "$SERVICE_CALLS" 'systemctl is-enabled --quiet fail2ban'
    has "$SERVICE_CALLS" 'fail2ban-client status sshd'
    reject has "$SERVICE_CALLS" 'restart'

    write_redis_supervisor_config() { :; }
    redis_ready() { printf 'redis %s\n' "$1" >> "$SERVICE_CALLS"; }
    sleep() { :; }
    : > "$SERVICE_CALLS"
    SERVICE_CASE=supervisor_delay start_redis
    expect test "$(cat "$SERVICE_CALLS")" = \
        $'supervisorctl pid\nsupervisorctl pid\nsupervisorctl pid\nsupervisorctl update\nredis 13000\nredis 11000'
    : > "$SERVICE_CALLS"
    if (SERVICE_CASE=supervisor_failed; start_redis) > "$WORK/supervisor-failed"; then
        fail 'Redis setup ran without a Supervisor control endpoint'
    fi
    expect test "$(grep -c '^supervisorctl pid$' "$SERVICE_CALLS")" = 15
    reject has "$SERVICE_CALLS" 'supervisorctl update'
    reject has "$SERVICE_CALLS" 'redis '
)
pass 'Fail2ban and Supervisor readiness, deadline with a hanging client, no restarts, and sanitized failures'

(
    # shellcheck source=install.sh
    source "$INSTALLER"
    SITE=frappe.example.org TLS=1
    confirm_and_lock() { info "FIXTURE preflight $STEP"; }
    package_setup() { info "FIXTURE packages $STEP"; }
    prepare_swap() { info "FIXTURE swap $STEP"; }
    configure_timezone() { info "FIXTURE timezone $STEP"; }
    make_user() { info "FIXTURE account $STEP"; }
    install_runtimes() { info "FIXTURE runtimes $STEP"; }
    validate_pdf_runtime() { info "FIXTURE PDF runtime $STEP"; }
    prepare_app_repos() { info "FIXTURE repos $STEP"; }
    configure_database() {
        if [[ ${BLOCK_DB:-no} == yes ]]; then die 'Fixture rejected database authentication.'; fi
        info "FIXTURE database $STEP"
    }
    init_bench() {
        if [[ ${BLOCK_DEPS:-no} == yes ]]; then die 'Fixture rejected Python dependencies.'; fi
        info "FIXTURE bench $STEP"
    }
    start_redis() { info "FIXTURE redis $STEP"; }
    create_database() { info "FIXTURE site database $STEP"; }
    bootstrap_site() { info "FIXTURE site $STEP"; }
    configure_site() { return 0; }
    install_apps() { info "FIXTURE apps $STEP"; }
    configure_permissions() { info "FIXTURE permissions $STEP"; }
    start_application_services() { info "FIXTURE supervisor $STEP"; }
    enable_supervisor_mode() { info "FIXTURE Supervisor mode $STEP"; }
    direct_ping() { return 0; }
    BAN=n FIREWALL=n
    find_ssh() { SSH_PORTS=${FIXTURE_PORTS-}; SSH_CLIENT_ADDR=192.0.2.41; }
    install() { [[ $* == '-d -m 0755 /etc/fail2ban/jail.d' ]]; }
    root_config() {
        [[ $* == '0640 /etc/fail2ban/jail.d/osduo-sshd.local' ]] || return 1
        cat > "$WORK/sshd.local"
    }
    start_nginx() { info "FIXTURE nginx $STEP"; }
    sleep() { :; }
    local_get() {
        [[ $* == 'http /api/method/ping --fail' ]] || return 99
        printf 'probe\n' >> "$WORK/api-probes"
        if [[ ${DELAY_NGINX:-n} == y ]]; then
            case $(wc -l < "$WORK/api-probes") in
                1) printf 'HTTP 404: old default host\n' >&2; return 22 ;;
                2) printf '%s\n' '{"message":"not the site"}'; return 0 ;;
            esac
        fi
        printf '%s\n' '{"message":"pong"}'
    }
    validate_dns() { info "FIXTURE DNS $STEP"; }
    provision_https() { info "FIXTURE certificate $STEP"; }
    finish_validation() { info "FIXTURE report $STEP"; }
    execute_installation > "$WORK/stages"
    expect test "$(grep -E '^\[[0-9]{2}/14\]' "$WORK/stages" | cut -c2-3 | paste -sd,)" = \
        '01,02,03,04,05,06,07,08,09,10,11,12,13,14'
    has "$WORK/stages" 'FIXTURE redis [10/14]'
    has "$WORK/stages" 'FIXTURE PDF runtime [06/14]'
    has "$WORK/stages" 'FIXTURE Supervisor mode [12/14]'
    has "$WORK/stages" 'FIXTURE nginx [13/14]'
    has "$WORK/stages" 'SKIP  Public HTTPS was not selected.'
    has "$WORK/stages" 'SKIP  Fail2ban was not selected.'
    reject has "$WORK/stages" 'FIXTURE DNS'
    TLS=2 execute_installation > "$WORK/stages"
    has "$WORK/stages" 'FIXTURE DNS [02/14]'
    has "$WORK/stages" 'FIXTURE certificate [13/14]'
    if (BLOCK_DB=yes; execute_installation) > "$WORK/stages"; then fail 'Execution proceeded after database rejection'; fi
    has "$WORK/stages" 'FAIL  Fixture rejected database authentication.'
    reject has "$WORK/stages" '[09/14]'
    if (BLOCK_DEPS=yes; execute_installation) > "$WORK/stages"; then fail 'Execution proceeded after dependency rejection'; fi
    has "$WORK/stages" '[09/14] Bench initialization and dependency preparation'
    has "$WORK/stages" 'FAIL  Fixture rejected Python dependencies.'
    reject has "$WORK/stages" 'FIXTURE site database'
    reject has "$WORK/stages" 'FIXTURE redis'

    LOG=$WORK/stage-readiness.log
    export PATH="$WORK/service-bin:$PATH" SERVICE_CALLS="$WORK/stage-service-calls" SERVICE_CASE
    FAIL2BAN_READY_SECONDS=2 FAIL2BAN_POLL_SECONDS=0.04
    : > "$WORK/api-probes"
    BAN=y SERVICE_CASE=socket_delay DELAY_NGINX=y FIXTURE_PORTS=$'2222\n2223' execute_installation > "$WORK/stages"
    has "$WORK/sshd.local" 'port = 2222,2223'
    for setting in 'enabled = true' 'backend = systemd' 'banaction = nftables-multiport' 'maxretry = 6' \
                   'ignoreip = 127.0.0.1/8 ::1 192.0.2.41'; do has "$WORK/sshd.local" "$setting"; done
    has "$WORK/stages" 'Current administrative SSH client IP excluded'
    has "$WORK/stages" 'Fail2ban SSH jail is active.'
    has "$WORK/stages" 'FIXTURE nginx [13/14]'
    awk '/Fail2ban SSH jail is active/ {ready=NR} /FIXTURE nginx/ {exit !(ready && ready < NR)}' "$WORK/stages"
    has "$WORK/stages" 'FIXTURE report [14/14]'
    expect test "$(head -n 3 "$SERVICE_CALLS")" = \
        $'fail2ban-client -t\nsystemctl enable fail2ban\nsystemctl restart fail2ban'
    expect test "$(grep -c '^systemctl restart fail2ban$' "$SERVICE_CALLS")" = 1
    expect test "$(grep -c '^probe$' "$WORK/api-probes")" = 3
    reject has "$WORK/stages" 'HTTP 404'
    reject has "$LOG" '192.0.2.41'

    : > "$SERVICE_CALLS"
    BAN=y SERVICE_CASE=ready FIXTURE_PORTS=2222 execute_installation > "$WORK/stages"
    has "$WORK/sshd.local" 'port = 2222'
    : > "$SERVICE_CALLS"
    BAN=y SERVICE_CASE=ready execute_installation > "$WORK/stages"
    has "$WORK/stages" 'Fail2ban SSH jail: no SSH listener was found.'
    expect test ! -s "$SERVICE_CALLS"
    if (BAN=y SERVICE_CASE=invalid FIXTURE_PORTS=2222 execute_installation) > "$WORK/stages"; then
        fail 'Installation proceeded after an invalid jail configuration'
    fi
    expect test "$(cat "$SERVICE_CALLS")" = 'fail2ban-client -t'
    reject has "$WORK/stages" 'FIXTURE nginx'
    reject has "$LOG" 'fixture_pat_DO_NOT_LOG'
    : > "$SERVICE_CALLS"
    if (BAN=y SERVICE_CASE=jail FAIL2BAN_READY_SECONDS=0.45 FIXTURE_PORTS=2222 execute_installation) > "$WORK/stages"; then
        fail 'Installation proceeded without a ready SSH jail'
    fi
    has "$WORK/stages" 'Nginx was not configured.'
    reject has "$WORK/stages" 'FIXTURE nginx'
    reject has "$WORK/stages" '[14/14]'
    expect test "$(grep -c '^systemctl restart fail2ban$' "$SERVICE_CALLS")" = 1
)
pass 'Stage order, Fail2ban activation and skip guards, and HTTP readiness after an old-vhost 404'

(
    # shellcheck source=install.sh
    source "$INSTALLER"
    APP_USER=benchadmin BENCH_DIR=/home/benchadmin/frappe-bench bench_login_hint > "$WORK/bench-login"
    has "$WORK/bench-login" 'sudo -iu benchadmin'
    has "$WORK/bench-login" 'cd /home/benchadmin/frappe-bench && bench version'
    reject has "$WORK/bench-login" 'sudo bench'
)
pass 'Post-install Bench login hint uses the selected application account'

(
    # shellcheck source=install.sh
    source "$INSTALLER"
    CPU_COUNT=2 MEMORY_KIB=$((3915*1024)) ACTIVE_SWAP=$((3914*1024))
    ROOT_FREE=$((50780*1024)) HOME_FREE=$ROOT_FREE VAR_FREE=$ROOT_FREE
    CRASH_SIZE_FILE=$WORK/crash-size
    getconf() { printf '%s\n' "$CPU_COUNT"; }
    awk() {
        case "${*: -1}" in
            /proc/meminfo)
                case $1 in
                    *MemTotal*) printf '%s\n' "$MEMORY_KIB" ;;
                    *SwapTotal*) printf '%s\n' "$ACTIVE_SWAP" ;;
                esac ;;
            *) command awk "$@" ;;
        esac
    }
    df() {
        local free
        case ${*: -1} in
            /) free=$ROOT_FREE ;;
            /home) free=$HOME_FREE ;;
            /var) free=$VAR_FREE ;;
            *) return 1 ;;
        esac
        [[ -n $free ]] || return 1
        printf 'Filesystem 1024-blocks Used Available Capacity Mounted-on\nfixture 100 1 %s 1%% /\n' "$free"
    }
    check_resources() { resources; validate_host_resources; }
    verdicts() {
        printf '%s\n' "$1" | grep -E '^(PASS|FAIL)  ' | cut -d ' ' -f1 | paste -sd,
    }
    result=$(check_resources)
    expect test "$(verdicts "$result")" = PASS,PASS,PASS,PASS,PASS
    [[ $result != *'Crash kernel reservation'* ]]
    printf '536870912\n' > "$CRASH_SIZE_FILE"
    CPU_COUNT=4 MEMORY_KIB=3479528 ACTIVE_SWAP=4003836 ROOT_FREE=$((50478*1024))
    HOME_FREE=$ROOT_FREE VAR_FREE=$ROOT_FREE
    resources
    result=$(validate_host_resources)
    expect test "$(verdicts "$result")" = PASS,PASS,PASS,PASS,PASS
    [[ $result == *'3397 MiB (3479528 KiB); minimum 3072 MiB (3 GiB)'* ]]
    [[ $result == *'Crash kernel reservation: 512 MiB'* ]]
    expect test "$WEB_DEFAULT" = 2
    result=$(SWAP_GIB=4 resource_advice)
    [[ $result == *'Existing swap is near or above 4 GiB'* ]]
    ACTIVE_SWAP=0
    resources
    result=$(SWAP_GIB=4 resource_advice)
    [[ $result == *'Selected swap target: 4 GiB'* ]]
    result=$(SWAP_GIB=0 resource_advice)
    [[ $result == *'Consider a 4 GiB swap target'* ]]

    for bytes in 0 invalid 000512 9999999999999999999999; do
        printf '%s\n' "$bytes" > "$CRASH_SIZE_FILE"
        result=$(check_resources)
        [[ $result != *'Crash kernel reservation'* ]]
    done
    CRASH_SIZE_FILE=$WORK
    expect test "$(crash_kernel_bytes 2>"$WORK/crash-error")" = 0
    expect test ! -s "$WORK/crash-error"
    CRASH_SIZE_FILE=$WORK/crash-size
    printf '536870912\n' > "$CRASH_SIZE_FILE"

    CPU_COUNT=$MIN_CPU MEMORY_KIB=$MIN_RAM_KIB ROOT_FREE=$MIN_ROOT_KIB HOME_FREE=$MIN_DATA_KIB VAR_FREE=$MIN_DATA_KIB
    result=$(check_resources)
    expect test "$(verdicts "$result")" = PASS,PASS,PASS,PASS,PASS
    for entry in 'CPU_COUNT 1 FAIL,PASS,PASS,PASS,PASS' \
                 "MEMORY_KIB $((MIN_RAM_KIB-1)) PASS,FAIL,PASS,PASS,PASS" \
                 "ROOT_FREE $((MIN_ROOT_KIB-1)) PASS,PASS,FAIL,PASS,PASS" \
                 "HOME_FREE $((MIN_DATA_KIB-1)) PASS,PASS,PASS,FAIL,PASS" \
                 "VAR_FREE $((MIN_DATA_KIB-1)) PASS,PASS,PASS,PASS,FAIL"; do
        read -r key value expected <<< "$entry"
        if result=$(export "$key=$value"; check_resources); then fail "Accepted insufficient $key"; fi
        expect test "$(verdicts "$result")" = "$expected"
    done
    ACTIVE_SWAP=$((16*1024*1024))
    if result=$(MEMORY_KIB=$((MIN_RAM_KIB-1)) check_resources); then
        fail 'Counted swap or crash-kernel reservation toward the RAM minimum'
    fi
    expect test "$(verdicts "$result")" = PASS,FAIL,PASS,PASS,PASS
    if result=$(CPU_COUNT=1 MEMORY_KIB=100 ROOT_FREE=100 HOME_FREE=100 VAR_FREE='' check_resources); then
        fail 'Accepted inadequate resources with abundant swap'
    fi
    expect test "$(verdicts "$result")" = FAIL,FAIL,FAIL,FAIL,FAIL
    [[ $result == *'filesystem containing /var: detected unavailable; minimum 8 GiB'* ]]
)
pass 'Resource preflight: T01/T04, exact boundaries, all failures, swap guidance and crash reservation handling'

(
    # shellcheck source=install.sh
    source "$INSTALLER"
    TMP=$WORK
    LOG=$WORK/nano-apt.log
    calls=$WORK/nano-apt.calls
    apt_candidate() {
        [[ $1 != nano ]] || printf 'nano candidate\n' >> "$calls"
        printf '1.0\n'
    }
    apt_do() {
        case " $* " in
            *' install '*' nano '*) printf '%s\n' "$1 nano" >> "$calls" ;;
        esac
        if [[ $1 == -y ]]; then wkhtmltox_status=installed; fi
    }
    package_status() {
        case $1 in
            nano) printf 'nano status\n' >> "$calls"; printf '%s\n' "$nano_status" ;;
            wkhtmltox) printf '%s\n' "$wkhtmltox_status" ;;
            *) printf 'installed\n' ;;
        esac
    }
    install() { :; }
    repo_key() { :; }
    root_config() { :; }
    fetch_https() { :; }
    candidate_series() { :; }
    verify_pdf_package() { :; }
    systemd-detect-virt() { printf 'none\n'; }
    block_package_services() { :; }
    remove_package_policy() { :; }
    install_qemu_agent() { :; }
    host_cmd() { :; }

    nano_status=installed
    for target in 24.04 26.04; do
        for VERSION in 15 16; do
            set_versions "$VERSION" "$target"
            for wkhtmltox_status in not-installed installed; do
                # Cover both wkhtmltox paths on v15; optional flags on/off.
                TLS=1 FIREWALL=n BAN=n
                if [[ $wkhtmltox_status == installed ]]; then TLS=2 FIREWALL=y BAN=y; fi
                : > "$calls"
                package_setup > /dev/null
                expect test "$(cat "$calls")" = $'nano candidate\n-s nano\n-y nano\nnano status'
            done
        done
    done
    if (nano_status=not-installed; package_setup) > "$WORK/nano-missing"; then
        fail 'Package setup accepted a nano package left uninstalled'
    fi
    has "$WORK/nano-missing" 'APT did not leave nano in the installed state.'
)
pass 'Common APT path checks, simulates, installs and verifies nano on both Ubuntu and Frappe versions'

python3 - "$INSTALLER" "$WORK" <<'PY'
import errno, os, pathlib, pty, select, shutil, subprocess, sys, termios, time

installer, work = sys.argv[1:]
code = '''source "$1"
LOG=$2
terminal_style
section 01 "Example heading"
info "Neutral info"
pass "Verified"
warn "Review"
skip "Not selected"
say "FAIL  Example failure"
host_cmd printf '\\033[36mchild command output\\033[0m\\n'
'''

def run_pty(term, no_colour, name, script=code, replies=()):
    env = dict(os.environ, TERM=term)
    env.pop("NO_COLOR", None)
    if no_colour:
        env["NO_COLOR"] = "1"
    logfile = os.path.join(work, name)
    pid, fd = pty.fork()
    if pid == 0:
        os.execvpe("bash", ["bash", "-c", script, "fixture", installer, logfile], env)
    result = b""
    pending = list(replies)
    deadline = time.monotonic() + 8
    try:
        while True:
            ready, _, _ = select.select([fd], [], [], max(0, deadline - time.monotonic()))
            if not ready:
                os.kill(pid, 9)
                raise AssertionError("PTY fixture timed out")
            try:
                data = os.read(fd, 4096)
            except OSError as exc:
                if exc.errno == errno.EIO:
                    break
                raise
            if not data:
                break
            result += data
            if pending and pending[0][0] in result:
                _, value, visible = pending.pop(0)
                while visible is not None and bool(termios.tcgetattr(fd)[3] & termios.ECHO) != visible:
                    if time.monotonic() >= deadline:
                        raise AssertionError("Unexpected echo mode at prompt")
                    time.sleep(0.005)
                os.write(fd, value + b"\n")
    finally:
        os.close(fd)
        _, status = os.waitpid(pid, 0)
    assert status == 0 and not pending
    log = pathlib.Path(logfile).read_bytes()
    assert b"\x1b" not in log
    if script == code:
        assert b"child command output" in log
        assert b"INFO  Neutral info" in result and b"SKIP  Not selected" in result
    for _, value, visible in replies:
        if visible is not None:
            assert (value in result) == visible
            assert value not in log
    return result

colour = run_pty("xterm", False, "styled.log")
tput = shutil.which("tput", path="/usr/sbin:/usr/bin:/sbin:/bin")
if tput:
    cap = subprocess.run([tput, "colors"], env=dict(os.environ, TERM="xterm"), capture_output=True)
    if cap.returncode == 0 and int(cap.stdout) >= 8:
        assert b"\x1b[36m" in colour and b"\x1b[32mPASS" in colour
        assert b"\x1b[33mWARN" in colour and b"\x1b[31mFAIL" in colour
assert b"\x1b" not in run_pty("xterm", True, "no-color.log")
assert b"\x1b" not in run_pty("dumb", False, "term-dumb.log")
secrets_code = '''source "$1"
LOG=$2
TMP=${2%/*}
VERSION=16 PROFILE=4 APP_USER=fixture
chown() { :; }
readable_by() { :; }
get_password ADMIN_PASSWORD "Frappe Administrator password"
standard_matrix
custom_app
[[ ${PRIVATE[custom-0]} == 2 ]]
collect_git_credential "${URL[custom-0]#https://github.com/}"
[[ -s $TMP/github.credential && ! ${GITHUB_PAT+x} ]]
rm -- "$TMP/github.credential"
pass "Repository and credential prompts accepted."
'''
prompt, dummy = b"Frappe Administrator password", b"test-fixture-TTY-password"
assert b"Repository and credential prompts accepted." in run_pty("dumb", False, "hidden.log", secrets_code, (
    (prompt + b" (at least 12 characters)", dummy, False), (b"Confirm " + prompt, dummy, False),
    (b"GitHub HTTPS repository URL", b"https://github.com/example-org/fixture-secret-repo", True),
    (b"Git branch or release tag", b"main", None),
    (b"Frappe app package name", b"auto", None),
    (b"Select repository access", b"2", None),
    (b"GitHub username for this private repository", b"fixture-user", True),
    (b"GitHub PAT (hidden)", b"dummy_tty_token_0000000000", False),
))
detached = '''source "$1"
LOG=$2
app_at() { (cd "$1"; shift; "$@"); }
provision_at / 5s bash -c '
    [[ $FRAPPE_DOCKER_BUILD == 1 && $CI == 1 && $GIT_TERMINAL_PROMPT == 0 ]] || exit 2
    grep -Eq "^NoNewPrivs:[[:space:]]+1$" /proc/self/status || exit 3
    if ( : </dev/tty ) 2>/dev/null; then exit 4; fi
    if IFS= read -r ignored; then exit 5; fi
' </dev/null
pass "Detached command has no input, tty or privilege escalation."
'''
assert b"Detached command has no input, tty or privilege escalation." in run_pty(
    "dumb", False, "detached.log", detached
)
PY
pass 'TTY presentation, visible repository URL, hidden credentials and detached provisioning'

python3 "$ROOT/tests/bootstrap_contract.py" "$INSTALLER" "$WORK"
if [[ -n ${OSDUO_UPSTREAM_DIR:-} ]]; then
    python3 "$ROOT/tests/bootstrap_contract.py" "$INSTALLER" "$WORK" "$OSDUO_UPSTREAM_DIR"
fi

(
    # shellcheck source=install.sh
    source "$INSTALLER"
    LOG=$WORK/safe.log STEP='[10/14] Redis and site creation'
    shell_failure() {
        printf 'ERROR 1045 (28000): private SQL credential abc123\n'
        printf 'RuntimeError: https://github.com/example-org/private-fixture and abc123\n'
        return 42
    }
    rc=0
    diagnostic_cmd 'Fixture command' shell_failure > "$WORK/safe.out" || rc=$?
    expect test "$rc" = 42
    has "$LOG" 'ERROR 1045 (28000):'
    has "$LOG" 'Exception: RuntimeError'
    has "$WORK/safe.out" 'Fixture command (exit 42)'
    reject has "$LOG" abc123
    reject has "$LOG" private-fixture
    reject has "$WORK/safe.out" abc123
    failed_filter() { cat >/dev/null; return 73; }
    rc=0
    filtered_cmd failed_filter 'Two failures' shell_failure > "$WORK/safe.out" || rc=$?
    expect test "$rc" = 42
    has "$WORK/safe.out" 'diagnostic filter (exit 73)'
    has "$WORK/safe.out" 'Two failures (exit 42)'
    reject has "$WORK/safe.out" abc123

    APP_USER=$(id -un) BENCH_DIR=$WORK SITE=fixture.example.org DB_NAME=fixture DB_SOCKET=/fake.sock VERSION=15
    install() { command install -d -m 0700 "${*: -1}"; }
    provision_at() {
        IFS= read -r _ && IFS= read -r _ || return 92
        printf 'fixture temporary credential\n' > "$TMP/bootstrap/client"
        printf 'OSDUO exception TypeError\nOSDUO frame installer.py:108 _new_site\n' >&2
        printf 'abc123 https://github.com/example-org/private-fixture\n'
        return "${BOOT_RETURN:-0}"
    }
    for mode in 0 23; do
        TMP=$WORK/bootstrap-$mode
        mkdir "$TMP"
        if (SITE_DB_PASSWORD='abc123'; ADMIN_PASSWORD='dummy-admin'; BOOT_RETURN=$mode; bootstrap_site) > "$WORK/safe.out"; then
            expect test "$mode" = 0
        else
            expect test "$mode" = 23
            has "$WORK/safe.out" 'Frappe bootstrap failed (TypeError, exit 23)'
            has "$LOG" 'input=0 bootstrap=23 diagnostic=0'
        fi
        expect test ! -e "$TMP/bootstrap"
        expect test ! -e "$TMP/bootstrap.diagnostic"
    done
    TMP=$WORK/bootstrap-filter
    mkdir "$TMP"
    if (
        SITE_DB_PASSWORD=abc123 ADMIN_PASSWORD=dummy-admin
        safe_diagnostics() { cat >/dev/null; return 73; }
        bootstrap_site
    ) > "$WORK/safe.out"; then fail 'Diagnostic pipeline failure was ignored'; fi
    has "$WORK/safe.out" 'subprocess or diagnostic failure, exit 73'
    has "$LOG" 'input=0 bootstrap=0 diagnostic=73'
    expect test ! -e "$TMP/bootstrap"
    expect test ! -e "$TMP/bootstrap.diagnostic"
    reject has "$LOG" abc123
    reject has "$LOG" private-fixture
)
(
    # shellcheck source=install.sh
    source "$INSTALLER"
    app_at() { (cd "$1"; shift; "$@"); }
    rc=0
    provision_at "$WORK" 0.2s bash -c 'sleep 10' </dev/null || rc=$?
    expect test "$rc" = 124
)
pass 'Sanitized diagnostics, pipeline and timeout exit propagation, bootstrap scratch cleanup'

(
    # shellcheck source=install.sh
    source "$INSTALLER"
    LOG=$WORK/sql-fixture.log TMP=$WORK APP_USER=fixture DB_SOCKET=/fixture.sock
    db_root() {
        if [[ ${1-} == -e ]]; then printf '0\n'; return 0; fi
        local sql
        sql=$(cat)
        [[ $sql == CREATE\ USER* && $sql != *'die '* ]] || return 91
        printf 'ERROR 1064 (42000): secret SQL detail\n' >&2
        return 1
    }
    if (create_database) > "$WORK/sql-fixture.out"; then fail 'Database provisioning advanced after root SQL failure'; fi
    has "$WORK/sql-fixture.out" 'Could not create temporary MariaDB administrator'
    reject has "$WORK/sql-fixture.out" 'Provision scoped site database'
    reject has "$LOG" 'secret SQL detail'
    expect test ! -e "$TMP/maria.cnf"
)
pass 'Root provisioning SQL failure stops before temporary client creation'

(
    # shellcheck source=install.sh
    source "$INSTALLER"
    ORDER=(erpnext hrms india_compliance)
    declare -A ON_SITE=([erpnext]=yes [hrms]=yes [india_compliance]=no)
    BENCH_DIR=$WORK SITE=fixture.example.org LOG=$WORK/app-install.log
    dependency_check() { printf '%s\n' 'Check Python dependencies' >> "$WORK/app-order"; }
    validate_editable_sources() { return 0; }
    app_at() {
        if [[ $2 == find ]]; then printf 'sites/assets/frappe/dist/fixture.css\n'; fi
    }
    site_check() { printf 'verified %s\n' "$*" >> "$WORK/app-order"; }
    install_bench_command() {
        printf '%s\n' "$1" >> "$WORK/app-order"
    }
    install_apps >/dev/null
    expect test "$(head -n 3 "$WORK/app-order")" = \
        $'Check Python dependencies\nInvalidate module cache after Bench registration\nInstall erpnext on site'
    has "$WORK/app-order" 'verified frappe erpnext hrms'
    reject has "$WORK/app-order" 'Install india_compliance on site'
)
pass 'Dependencies and module cache refresh precede site app installation'

bash "$ROOT/tests/dependency-resolution.sh" "$WORK/dependencies"

(
    # shellcheck source=install.sh
    source "$INSTALLER"
    install_state=not-installed fixture_candidate=1:8.2.2+ds-0ubuntu1.18
    apt-cache() {
        [[ $1 == policy && $2 == qemu-guest-agent ]] || return 1
        printf '  Installed: (none)\n  Candidate: %s\n' "$fixture_candidate"
        awk 'BEGIN {for (i=0; i<10000; i++) print "    repository metadata"}'
    }
    dpkg-query() { printf '%s' "$install_state"; }
    apt_do() { printf 'apt %s\n' "$*" >> "$WORK/qemu.calls"; }
    expect test "$(apt_candidate qemu-guest-agent)" = "$fixture_candidate"
    reject package_installed qemu-guest-agent
    install_qemu_agent kvm
    has "$WORK/qemu.calls" 'apt -s'
    has "$WORK/qemu.calls" 'apt -y'
    fixture_candidate='(none)'
    reject apt_candidate qemu-guest-agent >/dev/null
    if (SUITE=noble LOG=$WORK/missing-apt.log; apt_check qemu-guest-agent) > "$WORK/apt-unavailable"; then
        fail 'Mandatory missing APT candidate accepted'
    fi
    has "$WORK/apt-unavailable" 'No APT candidate for qemu-guest-agent'
    : > "$WORK/qemu.calls"
    install_qemu_agent qemu > "$WORK/qemu.out"
    has "$WORK/qemu.out" 'package is unavailable'
    expect test ! -s "$WORK/qemu.calls"
    install_qemu_agent none
    expect test ! -s "$WORK/qemu.calls"
    # Simulate a complete policy/service sequence. /dev/null is a character
    # device fixture; no interaction with real VirtIO hardware or systemd.
    QEMU_CHANNEL=$WORK/no-channel LOG=$WORK/agent.log
    unit_state=loaded
    systemctl() {
        case $1 in
            show) printf '%s\n' "$unit_state";;
            is-active) [[ -e $WORK/qemu.active ]];;
            start) printf 'start %s\n' "$2" >> "$WORK/qemu.calls"
                [[ ${START_FAIL:-n} == n ]] || return 1
                touch "$WORK/qemu.active";;
            *) fail "Unexpected guest agent operation: $1";;
        esac
    }
    start_qemu_agent kvm > "$WORK/qemu.out"
    has "$WORK/qemu.out" 'package is not installed'
    install_state=unpacked
    reject package_installed qemu-guest-agent
    install_state=installed
    start_qemu_agent kvm > "$WORK/qemu.out"
    has "$WORK/qemu.out" 'channel absent'
    QEMU_CHANNEL=/dev/null unit_state=not-found
    start_qemu_agent kvm > "$WORK/qemu.out"
    has "$WORK/qemu.out" 'unit is missing; no startup attempted'
    expect test ! -s "$WORK/qemu.calls"
    unit_state=loaded START_FAIL=y
    start_qemu_agent kvm > "$WORK/qemu.out"
    has "$WORK/qemu.out" 'not active after startup'
    START_FAIL=n
    start_qemu_agent qemu > "$WORK/qemu.out"
    has "$WORK/qemu.out" 'service is active'
    : > "$WORK/qemu.calls"
    start_qemu_agent qemu
    expect test ! -s "$WORK/qemu.calls"
)
pass 'Exact APT Candidate and installed status; guarded and non-fatal QEMU package/service activation'

(
    # shellcheck source=install.sh
    source "$INSTALLER"
    DB_CONFIG=$WORK/mariadb.cnf DB_SERIES=10.11
    chown() { mock_root_owner "$@"; }
    python3 - "$WORK/db.sock" <<'PY'
import socket, sys
with socket.socket(socket.AF_UNIX) as sock:
    sock.bind(sys.argv[1])
PY
    is_os_root() { return 0; }
    mariadb_socket() {
        [[ $1 == nobody ]] || return 125
        printf "%s\n" "ERROR 1698 (28000): Access denied for user 'root'@'localhost'" >&2
        return 1
    }
    db_root() {
        local label good bad
        case ${*: -1} in
            'SELECT VERSION()') label=version good=10.11.14-MariaDB-0ubuntu0.24.04.1 bad=11.8.6-MariaDB;;
            'SELECT @@bind_address') label=bind good=127.0.0.1 bad=0.0.0.0;;
            'SELECT @@port') label=port good=3306 bad=3307;;
            'SELECT @@character_set_server') label=charset good=utf8mb4 bad=latin1;;
            'SELECT @@collation_server') label=collation good=utf8mb4_unicode_ci bad=utf8mb4_general_ci;;
            'SELECT IF(@@local_infile,'*) label=infile good=OFF bad=ON;;
            'SELECT @@socket') label=socket good=$WORK/db.sock bad=$WORK/missing.sock;;
            'SELECT CURRENT_USER()') label=auth good='root@localhost' bad='anonymous@localhost';;
            'SELECT PLUGIN_STATUS'*) label=plugin good=ACTIVE bad=DISABLED;;
            'SELECT Priv'*) label=meta good='{"plugin":"unix_socket","authentication_string":""}' bad='{}';;
            'SELECT COUNT(*) FROM information_schema.schemata'*) label=count good=0 bad=1;;
            *) return 1;;
        esac
        if [[ ${DB_FAULT:-} == no-connection ]]; then return 1; fi
        if [[ ${DB_FAULT:-} == "$label" ]]; then printf '%s\n' "$bad"; else printf '%s\n' "$good"; fi
    }
    runuser() {
        [[ $* == "-u mysql -- bash -c "* && ${*: -1} == "$DB_CONFIG" && $(stat -c %a "$DB_CONFIG") == 644 &&
            ${READ_DENIED:-n} == n ]] || return 1
        printf 'mysql reads\n' >> "$WORK/db.calls"
    }
    host_cmd() { printf '%s\n' "$*" >> "$WORK/db.calls"; }
    configure_database > "$WORK/db.out"
    expect test "$(stat -c %a "$DB_CONFIG")" = 644
    if (( EUID == 0 )); then expect test "$(stat -c %u:%g "$DB_CONFIG")" = 0:0; fi
    has "$WORK/ownership" '0:0'
    expect test "$(cat "$WORK/db.calls")" = $'mysql reads\nsystemctl enable mariadb supervisor\nsystemctl restart mariadb supervisor'
    has "$DB_CONFIG" 'collation-server = utf8mb4_unicode_ci'
    has "$DB_CONFIG" 'local_infile = 0'
    has "$WORK/db.out" 'MariaDB effective identity: root@localhost'
    expect test "$DB_SOCKET" = "$WORK/db.sock"
    while IFS='|' read -r fault label expected actual; do
        DB_FAULT=$fault
        reject validate_database before-site > "$WORK/db.out"
        has "$WORK/db.out" "MariaDB $label: expected $expected; actual $actual"
    done <<EOF
version|version series|10.11|11.8.6-MariaDB
bind|bind address|127.0.0.1|0.0.0.0
port|port|3306|3307
charset|character set|utf8mb4|latin1
collation|collation|utf8mb4_unicode_ci|utf8mb4_general_ci
infile|local_infile|OFF|ON
socket|Unix socket|an absolute path to an available Unix socket|$WORK/missing.sock
count|non-system database count|0|1
no-connection|version series|10.11|unavailable
EOF
    DB_FAULT=count
    expect validate_database >/dev/null # The live site legitimately owns a database.
    : > "$WORK/db.calls"
    if (READ_DENIED=y; configure_database) > "$WORK/db.out"; then fail 'Unreadable MariaDB config accepted'; fi
    has "$WORK/db.out" 'Service account mysql cannot read'
    expect test ! -s "$WORK/db.calls"
    if (DB_FAULT=collation; configure_database) > "$WORK/db.out"; then fail 'Wrong MariaDB collation accepted'; fi
    has "$WORK/db.out" 'No site was created'
)
pass 'MariaDB config ownership, mysql readability before restart and mandatory parameter diagnostics'

(
    # shellcheck source=install.sh
    source "$INSTALLER"
    LOG=$WORK/auth-check.log
    is_os_root() { [[ ${OS_ROOT_FIXTURE:-yes} == yes ]]; }
    root_identity='root@localhost' plugin_status=ACTIVE
    negative_status=1
    negative_output="ERROR 1698 (28000): Access denied for user 'root'@'localhost'"
    db_root() {
        case ${*: -1} in
            *@@external_user*) printf '%s\n' NULL; return 42 ;; # NULL is permitted and not consulted.
            'SELECT CURRENT_USER()') [[ ${NO_CONNECTION:-no} == no ]] || return 1; printf '%s\n' "$root_identity" ;;
            'SELECT PLUGIN_STATUS'*) printf '%s\n' "$plugin_status" ;;
            'SELECT Priv'*) [[ $1 == --raw ]] || return 1; printf '%s\n' "$auth_fixture" ;;
            *) return 125 ;;
        esac
    }
    mariadb_socket() {
        [[ $* == 'nobody -e SELECT CURRENT_USER()' ]] || return 125
        printf '%s\n' "$negative_output" >&2
        return "$negative_status"
    }
    for auth_fixture in \
        '{"access":18446744073709551615,"plugin":"mysql_native_password","authentication_string":"invalid","auth_or":[{},{"plugin":"unix_socket"}]}' \
        '{"access":18446744073709551615,"version_id":110806,"plugin":"unix_socket","authentication_string":""}' \
        '{"version_id":110810,"plugin":"unix_socket","authentication_string":"","auth_or":[{"plugin":"mysql_native_password","authentication_string":"invalid"},{}]}'; do
        expect validate_root_authentication > "$WORK/auth-check.out"
        expect test "$(grep -c '^PASS  ' "$WORK/auth-check.out")" = 6
        has "$WORK/auth-check.out" 'PASS  Unprivileged root authentication rejected by MariaDB.'
        reject has "$WORK/auth-check.out" 'authentication_string'
    done
    plugin_status=INACTIVE
    reject validate_root_authentication > "$WORK/auth-check.out"
    has "$WORK/auth-check.out" 'expected ACTIVE; actual INACTIVE'
    plugin_status=ACTIVE
    # Do not count a top-level method that is absent from the effective array.
    auth_fixture='{"plugin":"unix_socket","authentication_string":"","auth_or":[{"plugin":"mysql_native_password","authentication_string":"invalid"}]}'
    reject validate_root_authentication > "$WORK/auth-check.out"
    has "$WORK/auth-check.out" 'does not support Unix socket'
    for alternate in '' '*A1234BEEF5678901234567890123456789ABCDEF'; do
        auth_fixture=$(printf '{"plugin":"mysql_native_password","authentication_string":"%s","auth_or":[{},{"plugin":"unix_socket"}]}' "$alternate")
        reject validate_root_authentication > "$WORK/auth-check.out"
        has "$WORK/auth-check.out" 'has a usable or unsupported authentication alternative'
    done
    reject has "$LOG" 'A1234BEEF'
    reject has "$LOG" 'authentication_string'
    auth_fixture='{"plugin":"unix_socket","plugin":"mysql_native_password","authentication_string":"invalid"}'
    reject validate_root_authentication > "$WORK/auth-check.out"
    has "$WORK/auth-check.out" 'Could not validate structured'
    auth_fixture='{"plugin":"unix_socket","authentication_string":""}'
    root_identity='other@localhost'
    reject validate_root_authentication > "$WORK/auth-check.out"
    has "$WORK/auth-check.out" 'effective identity is not root@localhost'
    root_identity='root@localhost'
    NO_CONNECTION=yes reject validate_root_authentication > "$WORK/auth-check.out"
    has "$WORK/auth-check.out" 'root socket connection without credentials failed'
    OS_ROOT_FIXTURE=no reject validate_root_authentication > "$WORK/auth-check.out"
    has "$WORK/auth-check.out" 'requires effective OS root'
    negative_output="ERROR 1045 (28000): Access denied for user 'root'@'localhost' (using password: NO)"
    expect validate_root_authentication >/dev/null
    negative_status=0
    reject validate_root_authentication > "$WORK/auth-check.out"
    has "$WORK/auth-check.out" 'unexpectedly connected'
    for negative_status in 1 124 127; do
        for negative_output in "ERROR 2002 (HY000): Can't connect to local server through socket (13)" \
            'runuser: Permission denied' \
            "ERROR 1045 (28000): Access denied for user 'root'@'localhost' (using password: YES)" ; do
            reject validate_root_authentication > "$WORK/auth-check.out"
            has "$WORK/auth-check.out" 'did not reach a MariaDB authentication rejection'
            reject has "$WORK/auth-check.out" 'PASS  Unprivileged root authentication'
        done
    done
)
pass 'MariaDB 10.11/11.8 effective authentication metadata, sanitized verdicts and login proof'

(
    # shellcheck source=install.sh
    source "$INSTALLER"
    export MYSQL_PWD=dummy-inherited-password MARIADB_PWD=dummy-alternative-password HOME="$WORK/fake-home"
    DB_SOCKET=$WORK/db.sock
    timeout() {
        [[ $1 == --kill-after=2s && $2 == 8s ]] || return 127
        shift 2
        if [[ ${1-} == runuser ]]; then
            [[ $2 == -u && $3 == nobody && $4 == -- ]] || return 127
            shift 4
        fi
        [[ $1 == /usr/bin/env && $2 == -i && $3 == LC_ALL=C && $4 == /usr/bin/mariadb &&
           $5 == --no-defaults && $6 == --protocol=socket && $7 == "--socket=$DB_SOCKET" &&
           $8 == --user=root && $9 == --skip-password && ${10} == --connect-timeout=4 &&
           ${11} == --skip-reconnect ]] || return 127
        # Execute the real environment-isolation prefix with a harmless probe.
        "$1" "$2" "$3" /usr/bin/env
    }
    expect test "$(db_root -e 'SELECT CURRENT_USER()')" = LC_ALL=C
    expect test "$(mariadb_socket nobody -e 'SELECT CURRENT_USER()')" = LC_ALL=C
)
pass 'Both MariaDB client invocations are timeout-bounded, socket-only and credential-free'

(
    # shellcheck source=install.sh
    source "$INSTALLER"
    SWAP_FILE=$WORK/supplement SWAP_FSTAB=$WORK/fstab SWAP_SYSCTL=$WORK/sysctl.conf
    chown() { mock_root_owner "$@"; }
    SWAP_GIB=4 swap_kib=$((3914*1024)) file_system=ext4 disk_free=20000000
    active_swap_kib() { if [[ -f $WORK/mock-active ]]; then cat "$WORK/mock-active"; else printf '%s\n' "$swap_kib"; fi; }
    findmnt() { printf '%s\n' "$file_system"; }
    df() { printf 'fixture 1 1 %s 1 /fixture\n' "$disk_free"; }
    swapon() { [[ -f $WORK/mock-active ]] && printf '%s\n' "$SWAP_FILE"; }
    host_cmd() {
        printf '%s\n' "$*" >> "$WORK/swap.calls"
        case $1 in
            dd)
                [[ $(stat -c %a "$SWAP_FILE") == 600 ]] || return 1
                [[ $* == *"count=$((1096*1024*1024+$(getconf PAGESIZE))) "* ]] || return 1;;
            mkswap|sysctl) ;;
            swapon) printf '%s\n' "${POST_SWAPON_KIB:-4194304}" > "$WORK/mock-active";;
            *) return 1;;
        esac
    }
    printf '/existing-swap none swap sw 0 0\n' > "$SWAP_FSTAB"
    cp "$SWAP_FSTAB" "$WORK/original-fstab"
    prepare_swap </dev/null > "$WORK/swap.out"
    has "$WORK/swap.out" 'PASS  Existing swap accepted: requested 4096 MiB, existing 3914 MiB'
    reject has "$WORK/swap.out" WARN
    expect test ! -e "$SWAP_FILE"
    expect cmp -s "$SWAP_FSTAB" "$WORK/original-fstab"
    expect swap_acceptable 95 100
    reject swap_acceptable 94 100
    SWAP_GIB=0
    prepare_swap </dev/null > "$WORK/swap.out"
    has "$WORK/swap.out" 'Swap allocation unchanged (target 0'
    expect cmp -s "$SWAP_FSTAB" "$WORK/original-fstab"
    SWAP_GIB=4 swap_kib=$((3000*1024))
    prepare_swap <<< n > "$WORK/swap.out"
    has "$WORK/swap.out" 'deficit: 1096 MiB'
    has "$WORK/swap.out" 'Supplement declined'
    expect test ! -e "$SWAP_FILE"
    file_system=xfs
    prepare_swap </dev/null > "$WORK/swap.out"
    has "$WORK/swap.out" 'ext4 and at least 12 GiB'
    file_system=ext4 disk_free=$((12*1024*1024))
    prepare_swap </dev/null > "$WORK/swap.out"
    has "$WORK/swap.out" 'ext4 and at least 12 GiB'
    disk_free=20000000
    # Existing path, dangling symlink, and an fstab entry are separate guard paths.
    printf 'keep\n' > "$SWAP_FILE"
    prepare_swap </dev/null > "$WORK/swap.out"
    has "$SWAP_FILE" keep
    rm "$SWAP_FILE"
    ln -s "$WORK/not-present" "$SWAP_FILE"
    prepare_swap </dev/null > "$WORK/swap.out"
    expect test -L "$SWAP_FILE"
    expect test ! -e "$WORK/not-present"
    rm "$SWAP_FILE"
    printf '%s none swap sw 0 0\n' "$SWAP_FILE" >> "$SWAP_FSTAB"
    prepare_swap </dev/null > "$WORK/swap.out"
    expect test "$(swap_fstab_entries)" = 1
    expect test ! -e "$SWAP_FILE"
    cp "$WORK/original-fstab" "$SWAP_FSTAB"
    if (POST_SWAPON_KIB=4100000; prepare_swap <<< y) > "$WORK/swap.out"; then fail 'Insufficient activation accepted'; fi
    has "$WORK/swap.out" 'Supplemental swap verification failed'
    expect cmp -s "$SWAP_FSTAB" "$WORK/original-fstab"
    rm "$SWAP_FILE" "$WORK/mock-active"
    prepare_swap <<< y > "$WORK/swap.out"
    has "$WORK/swap.out" 'active and persistent: requested 4096 MiB, active 4096 MiB'
    has "$SWAP_FSTAB" '/existing-swap none swap sw 0 0'
    expect test "$(stat -c %a "$SWAP_FILE")/$(stat -c %a "$SWAP_SYSCTL")" = 600/644
    expect test "$(swap_fstab_entries)" = 1
    prepare_swap </dev/null >/dev/null
    expect test "$(swap_fstab_entries)" = 1
)
pass 'Swap tolerance, zero, approval, filesystem/disk/collision safeguards, activation and persistence'

(
    # shellcheck source=install.sh
    source "$INSTALLER"
    APP_USER=site_operator APP_HOME=$WORK/linux-account
    mkdir -m 0755 "$APP_HOME"
    chown() { [[ $1:$2 == "$APP_USER:$APP_USER:$APP_HOME" ]]; }
    host_cmd() { printf '%s\n' "$*" >> "$WORK/account.calls"; }
    runuser() { cat >/dev/null; }
    set_login_password() { printf 'password-target=%s\n' "$1"; }
    make_user > "$WORK/account.out"
    has "$WORK/account.out" 'Creating Linux application account: site_operator'
    has "$WORK/account.out" "Set the Linux login password for user 'site_operator'."
    has "$WORK/account.out" 'not the Frappe Administrator password or MariaDB password'
    has "$WORK/account.out" 'password-target=site_operator'
    has "$WORK/account.calls" '-G sudo -- site_operator'
    expect test "$(stat -c %a "$APP_HOME")" = 700
    WEB_WORKERS=4
    for count in 1 2 3 4; do
        BACK_WORKERS=$count
        expect test "$(background_processes)" = "$((2*count))"
        worker_summary > "$WORK/workers.out"
        row "$WORK/workers.out" 'Gunicorn workers' 4
        row "$WORK/workers.out" 'Background workers per group' "$count"
        row "$WORK/workers.out" 'Total background worker processes' "$((2*count))"
        row "$WORK/workers.out" 'Scheduler processes' 1
    done
)
pass 'Selected Linux user password messaging, sudo group and background worker totals'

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
    chown() { mock_root_owner "$@"; }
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
    chown() { mock_root_owner "$@"; }
    write_nginx_site_config http "$WORK/site-http.conf"
    write_nginx_site_config https "$WORK/site-https.conf"
    write_nginx_log_config "$WORK/log-format.conf"
    has "$WORK/site-http.conf" 'deny all;'
    has "$WORK/site-https.conf" 'return 301 https://frappe.example.org$request_uri;'
    has "$WORK/site-https.conf" 'location ^~ /protected/private/files/'
    has "$WORK/site-https.conf" 'location ^~ /backups/ { return 404; }'
    has "$WORK/site-https.conf" 'internal;'
    has "$WORK/site-https.conf" 'proxy_set_header X-Forwarded-For $remote_addr;'
    has "$WORK/site-https.conf" 'proxy_set_header X-Frappe-Socket-Secret "";'
    reject has "$WORK/site-https.conf" '$proxy_add_x_forwarded_for'

    APP_USER=frappe APP_HOME=$WORK/config-home BENCH_DIR=$WORK/config-home/frappe-bench APP_PATH=/usr/bin:/bin
    WEB_WORKERS=2 BACK_WORKERS=3
    mkdir -p "$BENCH_DIR/config"
    app_at() { (cd -- "$1"; shift; "$@"); }
    write_app_supervisor_config "$WORK/app-supervisor.conf"
    write_redis_supervisor_config "$WORK/redis-supervisor.conf"
    write_realtime_launcher "$WORK/socketio.py"
    for file in site-http.conf site-https.conf log-format.conf socketio.py; do
        expect test "$(stat -c %a "$WORK/$file")" = 644
    done
    for file in redis-supervisor.conf app-supervisor.conf; do
        expect test "$(stat -c %a "$WORK/$file")" = 640
    done
    for redis in cache queue; do
        expect test "$(stat -c %a "$BENCH_DIR/config/redis-$redis.conf")" = 600
        expect test "$(stat -c %a "$BENCH_DIR/config/redis-$redis")" = 700
    done
    expect test "$(grep -c '^numprocs=3$' "$WORK/app-supervisor.conf")" = 2
    has "$WORK/app-supervisor.conf" '[group:frappe-bench-web]'
    has "$WORK/app-supervisor.conf" '[group:frappe-bench-workers]'
    has "$WORK/redis-supervisor.conf" '[group:frappe-bench-redis]'
    has "$BENCH_DIR/config/redis-cache.conf" 'bind 127.0.0.1'
    ln -s "$WORK/app-supervisor.conf" "$WORK/config-link"
    if (root_config 0644 "$WORK/config-link" <<< 'should not replace target') >/dev/null; then
        fail 'Config writer followed or replaced a symlink'
    fi
    expect test "$(stat -c %a "$WORK/app-supervisor.conf")" = 640
    reject has "$WORK/app-supervisor.conf" 'should not replace target'
)
pass 'Generated Nginx, Supervisor, realtime and Redis modes under umask 077; unsafe config symlink rejected'
(
    # shellcheck source=install.sh
    source "$INSTALLER"
    APP_HOME=$WORK
    PDF=wkhtmltopdf
    app_at() {
        [[ $1 == "$APP_HOME" && $PATH == /usr/sbin:/usr/bin:/sbin:/bin ]] || return 1
        shift
        case "$*" in
            'timeout --kill-after=2s 10s bash -c command -v -- "$1" bash wkhtmltopdf') printf '%s\n' "${FOUND:-/usr/local/bin/wkhtmltopdf}" ;;
            'timeout --kill-after=2s 15s /usr/local/bin/wkhtmltopdf --version') printf '%s\n' "${VERSION_OUT:-wkhtmltopdf 0.12.6.1 (with patched qt)}" ;;
            *) return 1 ;;
        esac
    }
    validate_pdf_runtime >/dev/null
    expect test "$PDF_BINARY" = /usr/local/bin/wkhtmltopdf
    if FOUND=/usr/bin/wkhtmltopdf validate_pdf_runtime; then fail 'Unapproved PDF path accepted'; fi
    if VERSION_OUT='wkhtmltopdf 0.12.6' validate_pdf_runtime; then fail 'Unpatched PDF engine accepted'; fi
)
pass 'PDF executable validated in application environment without broadening host PATH'
(
    # shellcheck source=install.sh
    source "$INSTALLER"
    retry() { shift 2; "$@"; }
    validate_supervisor() { printf '%s\n' ready; }
    install_bench_command() { printf '%s\n' "${*:2}"; }
    host_cmd() { printf '%s\n' "$*"; }
    expect test "$(enable_supervisor_mode)" = \
        $'ready\nset-config -g -p restart_supervisor_on_update True\nsupervisorctl restart frappe-bench-web:* frappe-bench-workers:*'
)
pass 'Typed Supervisor flag is set only after process groups are ready'
(
    # shellcheck source=install.sh
    source "$INSTALLER"
    PDF=chromium TLS=2 APP_USER=frappe SITE=frappe.example.org
    CHROME_HTTP_POLICY=$WORK/chrome/policies/managed/osduo-http-site.json
    chown() { mock_root_owner "$@"; }
    install() { command install -d -m 0755 "${@: -1}"; }
    readable_by() { [[ $1 == frappe && -r $2 ]]; }
    configure_pdf_browser
    expect test ! -e "$CHROME_HTTP_POLICY"
    TLS=1 configure_pdf_browser
    expect test "$(stat -c %a "$WORK/chrome")" = 755
    expect test "$(stat -c %a "$CHROME_HTTP_POLICY")" = 644
    expect jq -e '. == {"HttpAllowlist":["frappe.example.org"]}' "$CHROME_HTTP_POLICY" >/dev/null
    if (TLS=1 configure_pdf_browser) >/dev/null; then fail 'Existing Chrome policy overwritten'; fi
)
pass 'HTTP-only Chromium policy has one exact host, readable ancestors and collision protection'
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
    access_log off;
    client_body_temp_path $WORK/body;
    proxy_temp_path $WORK/proxy;
    fastcgi_temp_path $WORK/fastcgi;
    scgi_temp_path $WORK/scgi;
    uwsgi_temp_path $WORK/uwsgi;
    include $WORK/log-format.conf;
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
