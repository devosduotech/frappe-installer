#!/usr/bin/env bash
# OSDuo Frappe Installer — MIT
set +x
set -Eeuo pipefail
umask 077
export LC_ALL=C
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
unset CDPATH ENV BASH_ENV

RELEASE=1.0.0-rc.9
MIN_CPU=2
MIN_RAM_KIB=$((3072*1024))
RECOMMENDED_RAM_KIB=$((4*1024*1024))
MIN_ROOT_KIB=$((12*1024*1024))
MIN_DATA_KIB=$((8*1024*1024))
CRASH_SIZE_FILE=/sys/kernel/kexec_crash_size
UV_VERSION=0.13.10
UV_SHA=bf65ac1a0af10f92c522d91ac096c7c0a39657647b155577e7836c2cbbb4526c
BENCH_VERSION=5.31.1
YARN_VERSION=1.22.22
YARN_SHA=a6b2f7906b721bba3d67d4aff083df04dad64c399707841b7acf00f6b133b7ac24255f2652fa22ae3534329dc6180534e98d17432037ff6fd140556e2bb3137e
WK_SHA=4f723b2691ad8638a9df960e0421d346d7315083e3583a334f33362280ddba15
RUNTIME=/opt/osduo-frappe
SOCKET_FILE=/var/lib/osduo-frappe/realtime/socketio.sock
BENCH_NAME=frappe-bench
CHROME_HTTP_POLICY=/etc/opt/chrome/policies/managed/osduo-http-site.json
SWAP_FILE=/swapfile-osduo-frappe
SWAP_FSTAB=/etc/fstab
SWAP_SYSCTL=/etc/sysctl.d/99-osduo-frappe.conf
DB_CONFIG=/etc/mysql/mariadb.conf.d/99-osduo-frappe.cnf
QEMU_CHANNEL=/dev/virtio-ports/org.qemu.guest_agent.0
SCHEDULER_PROCESSES=1
FAIL2BAN_READY_SECONDS=60
FAIL2BAN_POLL_SECONDS=1
STEP=configuration LOG='' TMP='' DB_ADMIN='' PACKAGE_POLICY=0 SSH_PORTS='' SSH_CLIENT_ADDR=''
FAILURES=0 WARNINGS=0
VERSION='' SITE='' SWAP_GIB=''
DB_SOCKET='' INSTALLED_PYTHON='' INSTALLED_NODE='' INSTALLED_MARIADB='' INSTALLED_REDIS=''
COLOUR=no
RULE='------------------------------------------------------------'
declare -ar STAGES=(
    'Host preflight' 'System dependencies' 'Swap configuration' 'Server timezone'
    'Linux application account' 'Runtime environment' 'Application repository validation'
    'MariaDB configuration and validation' 'Bench initialization and dependency preparation'
    'Redis and site creation' 'Application installation and asset compilation'
    'Supervisor and Nginx preparation' 'Security and web access configuration'
    'Final installation validation'
)
declare -Ar APP_NAMES=(
    [frappe]='Frappe Framework' [erpnext]='ERPNext' [hrms]='Frappe HRMS'
    [india_compliance]='India Compliance' [crm]='Frappe CRM'
    [helpdesk]='Frappe Helpdesk' [insights]='Frappe Insights' [telephony]='Frappe Telephony'
)
declare -ar PROFILE_NAMES=(
    'Standalone Frappe' 'ERPNext' 'ERPNext + HRMS'
    'OSDuo Business Connect (v16 only)' 'Custom application selection'
)
unset ADMIN_PASSWORD GITHUB_PAT DB_ADMIN_PASSWORD SITE_DB_PASSWORD
unset MYSQL_PWD MYSQL_HOST MYSQL_HOME MYSQL_TCP_PORT MYSQL_UNIX_PORT
declare -a APPS=() ORDER=() CUSTOM=() REQUESTED=() PKGS=()
declare -A URL=() REF=() DEP=() PRIVATE=() ON_SITE=() REV=() MARK=()

terminal_style() {
    local colours
    COLOUR=no
    if [[ -t 0 && -t 1 && ! ${NO_COLOR+x} && -n ${TERM-} && $TERM != dumb ]] &&
       command -v tput >/dev/null && colours=$(tput colors 2>/dev/null) &&
       [[ $colours =~ ^[0-9]+$ ]] && (( colours >= 8 )); then
        COLOUR=yes
    fi
}
style_line() {
    local code=$1 text=$2 prefix=${3-}
    if [[ $COLOUR == yes && -t 1 && -n $code ]]; then
        if [[ -n $prefix ]]; then printf '\033[%sm%s\033[0m%s\n' "$code" "$prefix" "${text#"$prefix"}"
        else printf '\033[%sm%s\033[0m\n' "$code" "$text"; fi
    else printf '%s\n' "$text"; fi
    if [[ -n $LOG ]]; then printf '%s\n' "$text" >> "$LOG"; fi
}
say() {
    case $* in
        'PASS  '*) style_line 32 "$*" PASS ;;
        'WARN  '*) style_line 33 "$*" WARN ;;
        'FAIL  '*) style_line 31 "$*" FAIL ;;
        *) style_line '' "$*" ;;
    esac
}
info() { say "INFO  $*"; }
pass() { say "PASS  $*"; }
skip() { say "SKIP  $*"; }
warn() { WARNINGS=$((WARNINGS+1)); say "WARN  $*"; }
heading() { say ''; style_line 36 "$1"; say "$RULE"; }
section() { heading "$1 / $2"; }
stage() {
    local n=$1 title
    title=${STAGES[n-1]}
    printf -v STEP '[%02d/%02d] %s' "$n" "${#STAGES[@]}" "$title"
    heading "$STEP"
}
label() { local line; printf -v line '  %-33s : %s' "$1" "$2"; say "$line"; }
app_name() { printf '%s\n' "${APP_NAMES[$1]:-$1}"; }
die() { say "FAIL  $*"; exit 1; }
# Child programs sometimes force colour despite stdout being a pipe.
plain_log() {
    sed -E $'s/\033\\][^\a\033]*(\a|\033\\\\)//g; s/\033\\[[0-?]*[ -/]*[@-~]//g; s/[\001-\010\013-\037\177]//g'
}
host_cmd() { NO_COLOR=1 "$@" 2>&1 | plain_log >> "$LOG"; }
# Never forward raw output from credential-bearing commands or custom app code.
# Accept only structural diagnostics; never retain source lines or exception messages.
safe_diagnostics() {
    /usr/bin/awk -v app_constraints="${1:-no}" '
        count >= 120 { next }
        match($0, /^OSDUO (exception [A-Za-z_][A-Za-z0-9_]*|reason [a-z][a-z0-9_]*|frame [A-Za-z0-9_.-]+:[0-9]+ [A-Za-z0-9_<>]+|database-code [0-9]+)$/) {
            print; count++; next
        }
        app_constraints == "yes" {
            if ($0 ~ /^OSDUO app [a-z][a-z0-9_]* version (unknown|[0-9][a-zA-Z0-9.!+_-]*)( python [0-9a-zA-Z.*!+_,<>=~-]+)?$/ ||
                $0 ~ /^OSDUO app [a-z][a-z0-9_]* requires [a-z][a-z0-9_]* [0-9a-zA-Z.*!+_,<>=~-]+$/) {
                print; count++; next
            }
        }
        match($0, /^[[:space:]]*ERROR [0-9]+ \([A-Z0-9]+\):/) {
            print "MariaDB diagnostic: " substr($0, RSTART, RLENGTH); count++; next
        }
        $0 ~ /^Traceback \(most recent call last\):$/ { print; count++; next }
        match($0, /^[[:space:]]*File "[^"]+\/[A-Za-z0-9_.-]+", line [0-9]+, in [A-Za-z0-9_<>]+$/) {
            frame=$0; sub(/^[[:space:]]*File "[^"]*\//, "", frame)
            split(frame, parts, /", line |, in /)
            print "Frame: " parts[1] ":" parts[2] " " parts[3]; count++; next
        }
        match($0, /^ModuleNotFoundError: No module named \047[A-Za-z_][A-Za-z0-9_.]*\047$/) {
            print; count++; next
        }
        match($0, /^[A-Za-z_][A-Za-z0-9_.]*(Error|Exception):/) {
            print "Exception: " substr($0, 1, RLENGTH-1); count++; next
        }
        /authentication failed|Permission denied|password is required|terminal is required/ {
            print "Authentication, permission or unexpected prompt error."; count++; next
        }
    '
}
diagnostic_cmd() {
    filtered_cmd safe_diagnostics "$@"
}
app_constraint_diagnostics() { safe_diagnostics yes; }
filtered_cmd() {
    local filter=$1 operation=$2 rc
    local -a status
    shift 2
    printf 'Operation: %s (%s)\n' "$operation" "$STEP" >> "$LOG" || return 1
    if "$@" 2>&1 | "$filter" >> "$LOG"; then return 0; else status=("${PIPESTATUS[@]}"); fi
    rc=${status[0]}
    if (( status[1] != 0 )); then
        say "FAIL  $operation diagnostic filter (exit ${status[1]}); raw output was not recorded."
        (( rc != 0 )) || return "${status[1]}"
    fi
    say "FAIL  $operation (exit $rc). See the restricted log for sanitized diagnostics."
    return "$rc"
}
dependency_diagnostics() {
    # shellcheck disable=SC2016
    /usr/bin/python3 -I -c '
import re, sys

name = r"[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}"
version = r"[0-9](?:[a-zA-Z0-9.!+_-]{0,62}[a-zA-Z0-9])?"
clause = rf"[<>=!~]{{1,3}}[ ]*{version}(?:\.\*)?"
spec = rf"{clause}(?:,[ ]*{clause}){{0,11}}"
package = rf"{name}(?:\[[a-zA-Z0-9._,-]{{1,80}}\])?"
requirement = rf"{package}(?:[ ]*{spec})?"
patterns = (
    rf"The package `({name})` requires `({requirement})`, but `({version})` is installed",
    rf"The package `({name})` requires `({requirement})`, but it.s not installed",
)
relation = re.compile(
    rf"(?<![a-zA-Z0-9._-])`?({requirement})`? "
    rf"(depends on|requires|conflicts with|is incompatible with) `?({requirement})`?"
    r"(?=$|[ .,;)]| and )"
)
python_mismatch = re.compile(
    rf"(?:the current |your )?Python version \(({version})\) does not satisfy Python({spec})"
)
heading = {
    "No solution found": "Resolver found no compatible dependency set.",
    "Failed to build": "A package build failed; build output was omitted.",
    "Failed to download": "A package download failed; download details were omitted.",
    "Failed to fetch": "A source fetch failed; source details were omitted.",
    "Failed to read": "Package metadata could not be read; paths were omitted.",
}
printed = set()
for raw in sys.stdin:
    if len(printed) >= 120 or len(raw) > 4096:
        continue
    line = raw.strip()
    messages = [msg for prefix, msg in heading.items() if prefix in line]
    # Never relay a whole resolver line. Exclude URL/credential-bearing lines
    # even when they contain a valid-looking part of a dependency relation.
    if not re.search(r"://|@|[/\\]|gh[pousr]_|github_pat_|\b(?:password|token|credential|secret)\b", line, re.I):
        for pattern in patterns:
            if m := re.fullmatch(pattern + r"\.?", line):
                a, b, *installed = m.groups()
                value = f"; installed {installed[0]}" if installed else "; not installed"
                messages.append(f"{a} requires {b}{value}.")
        if re.match(r"(?:cause: |╰─▶ )?(?:Because |And because )", line):
            for m in relation.finditer(line):
                a, verb, b = m.groups()
                messages.append(f"{a} {verb} {b}.")
        if m := python_mismatch.search(line):
            messages.append(f"Python {m[1]} does not satisfy Python{m[2]}.")
        if m := re.fullmatch(rf"error: Failed to build `({requirement})`", line):
            messages.append(f"Could not build {m[1]}.")
        if m := re.fullmatch(rf"hint: `{name}` \(v{version}\) was included because `({name})` \(v({version})\) depends on `({name})`", line):
            messages.append(f"{m[1]} {m[2]} depends on {m[3]}.")
    for message in messages:
        if message not in printed:
            printed.add(message)
            print("Dependency diagnostic:", message)
'
}
fetch_https() { curl -q -fsSL --proto '=https' --proto-redir '=https' --retry 3 --connect-timeout 10 --max-time 600 "$@"; }

# Apply intentional modes rather than inheriting the credential-safe umask.
# Stage in the target directory; never follow a destination symlink.
write_config() {
    local mode=$1 path=$2 owner=$3 group=$4 staged
    [[ ! -L $path && ( ! -e $path || -f $path ) ]] || die "Unsafe configuration path: $path."
    staged=$(mktemp -- "${path%/*}/.osduo.XXXXXXXX") || return 1
    if ! cat > "$staged" || ! chown -- "$owner:$group" "$staged" ||
       ! chmod -- "$mode" "$staged" || ! mv -fT -- "$staged" "$path"; then
        rm -f -- "$staged"
        return 1
    fi
}
root_config() { write_config "$1" "$2" 0 0; }
open_file_as() {
    # Check the open syscall itself (test -r may disagree with ACLs on overlayfs).
    # shellcheck disable=SC2016
    runuser -u "$1" -- bash -c 'exec 3<"$1"' bash "$2" 2>/dev/null
}
readable_by() { open_file_as "$1" "$2" || die "Service account $1 cannot read $2."; }
protected_file() {
    local file=$1
    [[ -f $file && ! -L $file && $(stat -c %a "$file") == 600 ]] &&
        ! open_file_as www-data "$file"
}

is_os_root() { (( EUID == 0 )); }
mariadb_socket() {
    local os_account=$1
    shift
    local -a prefix=() socket=()
    [[ -z $os_account ]] || prefix=(runuser -u "$os_account" --)
    [[ -z ${DB_SOCKET:-} ]] || socket=("--socket=$DB_SOCKET")
    timeout --kill-after=2s 8s "${prefix[@]}" /usr/bin/env -i LC_ALL=C \
        /usr/bin/mariadb --no-defaults --protocol=socket "${socket[@]}" --user=root \
        --skip-password --connect-timeout=4 --skip-reconnect --batch --skip-column-names "$@"
}
db_root() { mariadb_socket '' "$@"; }
drop_db_admin() {
    [[ -n $DB_ADMIN ]] || return 0
    db_root <<< "DROP USER IF EXISTS '$DB_ADMIN'@'localhost';" >/dev/null 2>&1 || return 1
    [[ $(db_root -e "SELECT COUNT(*) FROM mysql.user WHERE User='$DB_ADMIN' AND Host='localhost'" 2>/dev/null) == 0 ]] || return 1
    DB_ADMIN=''
}
cleanup() {
    local rc=$?
    trap - EXIT ERR
    trap '' INT TERM HUP
    set +e
    unset ADMIN_PASSWORD GITHUB_PAT DB_ADMIN_PASSWORD SITE_DB_PASSWORD
    if ! remove_pdf_probe; then
        say 'FAIL  Could not remove the temporary public PDF stylesheet.'
        rc=1
    fi
    if ! drop_db_admin; then
        say "FAIL  Remove temporary MariaDB account '$DB_ADMIN'@'localhost' as socket root."
        rc=1
    fi
    if ! remove_package_policy; then
        say 'FAIL  Check /usr/sbin/policy-rc.d for the temporary OSDuo package service policy.'
        rc=1
    fi
    if [[ -n $TMP ]]; then
        # TMP is an installer-created, root-owned directory under /run.
        if ! rm -rf -- "$TMP" || [[ -e $TMP ]]; then
            say "FAIL  Remove installer temporary directory $TMP as root."
            rc=1
        fi
    fi
    if (( rc != 0 )) && [[ -n $LOG ]]; then
        say "Stopped during: $STEP. No database or Bench rollback was performed."
        say "Review $LOG and docs/TROUBLESHOOTING.md before continuing; do not rerun on this partial deployment."
    fi
    exit "$rc"
}

valid_site() {
    local label
    local -a labels
    [[ ${#1} -le 253 && $1 == *.* && $1 != .* && $1 != *. && $1 != *..* && $1 =~ [a-z] ]] || return 1
    IFS=. read -ra labels <<< "$1"
    for label in "${labels[@]}"; do
        [[ $label =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] || return 1
    done
}
valid_user() { [[ $1 =~ ^[a-z][a-z0-9_-]{0,30}$ && $1 != root ]]; }
valid_app() { [[ $1 =~ ^[a-z][a-z0-9_]{0,62}$ ]]; }
valid_repo() { [[ $1 =~ ^https://github\.com/[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9_][A-Za-z0-9_.-]{0,99}$ ]]; }
valid_ref() {
    [[ ${#1} -le 150 && $1 =~ ^[A-Za-z0-9_][A-Za-z0-9_./-]*$ && $1 != HEAD && $1 != @ &&
       $1 != refs/* && $1 != *..* && $1 != *//* && $1 != */ && $1 != *. &&
       $1 != */.* && $1 != *.lock && $1 != *.lock/* ]]
}
valid_zone() {
    [[ $1 =~ ^[A-Za-z][A-Za-z0-9_+/-]*$ && $1 != /* && $1 != posix/* && $1 != right/* &&
       $1 != localtime && $1 != posixrules && -f /usr/share/zoneinfo/$1 ]] || return 1
    # Exclude text tables and other non-TZif files.
    local magic
    IFS= read -r -N 4 magic < "/usr/share/zoneinfo/$1" && [[ $magic == TZif ]]
}
valid_email() { [[ $1 =~ ^[A-Za-z0-9_+.-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,63}$ && $1 != -* ]]; }
ask() {
    local dest=$1 label=$2 fallback=${3-} input
    printf '\n%s%s: ' "$label" "${fallback:+ [$fallback]}" >&2
    IFS= read -r input || die 'Input ended before configuration was complete.'
    if [[ ! -t 0 ]]; then printf '\n' >&2; fi
    printf -v "$dest" '%s' "${input:-$fallback}"
}
choose() {
    local dest=$1 label=$2 default=$3 pattern=$4 reply
    while :; do
        ask reply "$label" "$default"
        [[ $reply =~ $pattern ]] && break
        printf 'Invalid selection. Choose one of the listed values.\n' >&2
    done
    printf -v "$dest" '%s' "$reply"
}
ask_valid() {
    local dest=$1 label=$2 fallback=$3 validator=$4 guidance=$5 reply
    while :; do
        ask reply "$label" "$fallback"
        if "$validator" "$reply"; then break; fi
        printf 'Invalid input. %s\n' "$guidance" >&2
    done
    printf -v "$dest" '%s' "$reply"
}
read_hidden() {
    local dest=$1 label=$2 hidden
    printf '\n%s: ' "$label" >&2
    if ! IFS= read -rs hidden </dev/tty; then printf '\n' >&2; die 'Could not read secret from terminal.'; fi
    printf '\n' >&2
    printf -v "$dest" '%s' "$hidden"
}
get_password() {
    local dest=$1 label=$2 first second
    while :; do
        read_hidden first "$label (at least 12 characters)"
        read_hidden second "Confirm $label"
        if [[ $first == "$second" && ${#first} -ge 12 && ${#first} -le 256 && ! $first =~ [[:cntrl:]] ]]; then break; fi
        printf 'Passwords must match, be 12-256 bytes, and contain no control characters.\n' >&2
    done
    printf -v "$dest" '%s' "$first"
}

detect_host() {
    OS_ID=unknown OS_VERSION=unknown ARCH=unknown OS_NAME='Unknown Linux'
    if [[ -r /etc/os-release ]]; then
        # shellcheck disable=SC1091
        . /etc/os-release
        OS_ID=${ID:-unknown} OS_VERSION=${VERSION_ID:-unknown}
        OS_NAME=${NAME:-Unknown Linux}
    fi
    if command -v dpkg >/dev/null; then ARCH=$(dpkg --print-architecture); else ARCH=$(uname -m); fi
}
supported_host() { [[ $1 == ubuntu && $2 =~ ^(24|26)\.04$ && $3 == amd64 ]]; }
set_versions() {
    case $1 in
        15) PYTHON_SERIES=3.12 NODE_MAJOR=22 PDF=wkhtmltopdf ;;
        16) PYTHON_SERIES=3.14 NODE_MAJOR=24 PDF=chromium ;;
        *) return 1 ;;
    esac
    case $2:$1 in
        24.04:15) DB_SERIES=10.11 DB_ORIGIN=Ubuntu REDIS_MAJOR=7 SUITE=noble ;;
        24.04:16) DB_SERIES=11.8 DB_ORIGIN=MariaDB REDIS_MAJOR=7 SUITE=noble ;;
        26.04:*) DB_SERIES=11.8 DB_ORIGIN=Ubuntu REDIS_MAJOR=8 SUITE=resolute ;;
        *) return 1 ;;
    esac
}
resources() {
    CPU=$(getconf _NPROCESSORS_ONLN 2>/dev/null) || CPU=''
    RAM_KIB=$(awk '/^MemTotal:/ {print $2; exit}' /proc/meminfo 2>/dev/null) || RAM_KIB=''
    SWAP_KIB=$(active_swap_kib) || SWAP_KIB=0
    valid_resource_count "$SWAP_KIB" || SWAP_KIB=0
    DISK_KIB=$(free_space_kib /) || DISK_KIB=''
    HOME_DISK_KIB=$(free_space_kib /home) || HOME_DISK_KIB=''
    VAR_DISK_KIB=$(free_space_kib /var) || VAR_DISK_KIB=''
    CRASH_BYTES=$(crash_kernel_bytes)
    WEB_DEFAULT=2
    if valid_resource_count "$CPU" && valid_resource_count "$RAM_KIB" &&
       (( CPU >= 4 && RAM_KIB >= 7500000 )); then WEB_DEFAULT=4; fi
}
free_space_kib() { df -Pk -- "$1" 2>/dev/null | awk 'NR > 1 {free=$4} END {print free}'; }
valid_resource_count() { [[ $1 =~ ^(0|[1-9][0-9]{0,17})$ ]]; }
format_kib() {
    if ! valid_resource_count "$1"; then printf 'unavailable'
    elif (( $1 % 1024 == 0 )); then printf '%s MiB' "$(($1/1024))"
    else printf '%s MiB (%s KiB)' "$(($1/1024))" "$1"; fi
}
crash_kernel_bytes() {
    local bytes=''
    { IFS= read -r bytes < "$CRASH_SIZE_FILE" || :; } 2>/dev/null
    if valid_resource_count "$bytes"; then printf '%s\n' "$bytes"; else printf '0\n'; fi
}
report_crash_reservation() {
    (( CRASH_BYTES > 0 )) || return 0
    local size="$((CRASH_BYTES/1048576)) MiB"
    if (( CRASH_BYTES % 1048576 != 0 )); then size+=" ($CRASH_BYTES bytes)"; fi
    info "Crash kernel reservation: $size (not usable RAM; unchanged)."
}
resource_advice() {
    local target=$((SWAP_GIB*1024*1024)) current=$SWAP_KIB
    valid_resource_count "$RAM_KIB" && (( RAM_KIB < RECOMMENDED_RAM_KIB )) || return 0
    say 'WARN  OS-visible RAM is limited. Allocate at least 4 GiB to the VM and start with low worker counts.'
    if (( target > 0 )) && ! swap_acceptable "$current" "$target"; then
        info "Selected swap target: $SWAP_GIB GiB. Supplemental swap is only offered if safe; swap does not count toward the RAM minimum."
    elif swap_acceptable "$current" "$RECOMMENDED_RAM_KIB"; then
        info 'Existing swap is near or above 4 GiB. It may ease memory pressure but does not count toward the RAM minimum.'
    else
        info 'Consider a 4 GiB swap target to ease memory pressure. Swap does not count toward the RAM minimum.'
    fi
}
resource_check() {
    local name=$1 actual=$2 minimum=$3 requirement=$4 display
    if [[ $name == 'CPU cores' ]]; then
        display=unavailable
        if valid_resource_count "$actual"; then display=$actual; fi
    else display=$(format_kib "$actual"); fi
    if valid_resource_count "$actual" && (( actual >= minimum )); then
        pass "$name: detected $display; minimum $requirement."
    else
        say "FAIL  $name: detected $display; minimum $requirement."
        return 1
    fi
}
validate_host_resources() {
    local failed=0
    resource_check 'CPU cores' "$CPU" "$MIN_CPU" "$MIN_CPU" || failed=1
    resource_check 'OS-visible RAM' "$RAM_KIB" "$MIN_RAM_KIB" '3072 MiB (3 GiB)' || failed=1
    resource_check 'Free space on /' "$DISK_KIB" "$MIN_ROOT_KIB" '12 GiB' || failed=1
    resource_check 'Free space on filesystem containing /home' "$HOME_DISK_KIB" "$MIN_DATA_KIB" '8 GiB' || failed=1
    resource_check 'Free space on filesystem containing /var' "$VAR_DISK_KIB" "$MIN_DATA_KIB" '8 GiB' || failed=1
    report_crash_reservation
    (( failed == 0 ))
}
active_swap_kib() { awk '/^SwapTotal:/ {print $2; exit}' /proc/meminfo; }
swap_acceptable() { (( $1 * 100 >= $2 * 95 )); }
background_processes() { printf '%s\n' "$((2 * BACK_WORKERS))"; }
worker_summary() {
    label 'Gunicorn workers' "$WEB_WORKERS"
    label 'Background workers per group' "$BACK_WORKERS"
    label 'Total background worker processes' "$(background_processes)"
    label 'Scheduler processes' "$SCHEDULER_PROCESSES"
}

standard_matrix() {
    local app branch="version-$VERSION"
    for app in erpnext hrms; do URL[$app]=https://github.com/frappe/$app.git REF[$app]=$branch; done
    URL[india_compliance]=https://github.com/resilient-tech/india-compliance.git REF[india_compliance]=$branch
    URL[crm]=https://github.com/frappe/crm.git REF[crm]=main
    URL[helpdesk]=https://github.com/frappe/helpdesk.git REF[helpdesk]=main
    URL[telephony]=https://github.com/frappe/telephony.git REF[telephony]=develop
    URL[insights]=https://github.com/frappe/insights.git REF[insights]=version-3
    DEP[hrms]=erpnext DEP[india_compliance]=erpnext DEP[helpdesk]=telephony
}
add_standard() {
    local app=$1 dep
    [[ ${ON_SITE[$app]-} != yes ]] || return 0
    [[ -n ${URL[$app]-} ]] || die "Unknown standard application: $app."
    for dep in ${DEP[$app]-}; do add_standard "$dep"; done
    ON_SITE[$app]=yes PRIVATE[$app]=no APPS+=("$app")
}
profile_apps() {
    local app flag
    case $PROFILE in
        1) ;;
        2) add_standard erpnext ;;
        3) add_standard hrms ;;
        4) [[ $VERSION == 16 ]] || die 'Business Connect requires Frappe v16.'; add_standard crm ;;
        5)
            for app in erpnext hrms india_compliance crm helpdesk insights; do
                choose flag "Install $(app_name "$app")? (y/n)" n '^[yn]$'
                [[ $flag != y ]] || add_standard "$app"
            done ;;
        *) die 'Unknown installation profile.' ;;
    esac
}
new_repo() {
    local candidate=${1%/} app other
    candidate=${candidate%.git}
    valid_repo "$candidate" || return 1
    [[ ${candidate,,} != https://github.com/frappe/frappe ]] || return 1
    for app in "${!URL[@]}"; do
        other=${URL[$app]}
        [[ ${candidate,,}.git != "${other,,}" ]] || return 1
    done
}
new_app_name() {
    local candidate=$1 app
    [[ $candidate != auto ]] || return 0
    valid_app "$candidate" || return 1
    [[ $candidate != frappe && ! ${URL[$candidate]+set} ]] || return 1
    for app in "${CUSTOM[@]}"; do
        [[ $candidate != "${REQUESTED[${app#custom-}]}" ]] || return 1
    done
}
valid_public_ip_format() {
    local octet
    local -a octets
    [[ $1 =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1
    IFS=. read -ra octets <<< "$1"
    for octet in "${octets[@]}"; do
        [[ $octet == 0 || $octet != 0* ]] && (( octet <= 255 )) || return 1
    done
}
custom_app() {
    local url ref name access install=y id="custom-${#CUSTOM[@]}"
    info 'Repository URLs are visible while typing, but omitted from the summary and installer log. Never include credentials.'
    ask_valid url 'GitHub HTTPS repository URL (no credentials)' '' new_repo \
        'Use https://github.com/OWNER/REPOSITORY. Duplicate repositories are not allowed.'
    url=${url%/}; url=${url%.git}
    ask_valid ref 'Git branch or release tag (short name)' '' valid_ref 'Use a valid short branch or tag.'
    info 'Automatic detection requires a single identifiable hooks.py package.'
    ask_valid name 'Frappe app package name' auto new_app_name \
        'Use auto or a unique name with lowercase letters, digits and underscores.'
    printf '\n  1. Public GitHub repository\n  2. Private GitHub repository (PAT)\n'
    choose access 'Select repository access' 1 '^[12]$'
    if [[ $PROFILE != 4 ]]; then
        info 'Answer no to register the application in Bench without installing on the site.'
        choose install 'Install on site? (y/n)' y '^[yn]$'
    fi
    URL[$id]=$url.git REF[$id]=$ref PRIVATE[$id]=$access ON_SITE[$id]=$install
    [[ $install != y ]] || ON_SITE[$id]=yes
    CUSTOM+=("$id") REQUESTED+=("$name")
}
collect() {
    local tz flag default=n
    section 01 'Frappe version'
    printf '\n  15. Frappe v15\n  16. Frappe v16\n'
    choose VERSION 'Select Frappe version' 16 '^(15|16)$'
    set_versions "$VERSION" "$TARGET"
    standard_matrix
    section 02 'Installation profile'
    printf '\n'
    local i
    for i in "${!PROFILE_NAMES[@]}"; do printf '  %d. %s\n' "$((i+1))" "${PROFILE_NAMES[i]}"; done
    while :; do
        choose PROFILE 'Select installation profile' 1 '^[1-5]$'
        [[ $PROFILE != 4 || $VERSION == 16 ]] && break
        printf 'Invalid selection. Business Connect requires Frappe v16.\n' >&2
    done
    section 03 'Application selection'
    profile_apps
    if [[ $PROFILE == 4 ]]; then
        info 'Configure the required Business Connect application.'
        custom_app
    else
        while :; do
            choose flag 'Add a custom GitHub application? (y/n)' n '^[yn]$'
            [[ $flag == y ]] || break
            custom_app
        done
    fi
    section 04 'Site and Linux account'
    ask_valid SITE 'Site FQDN (lowercase)' '' valid_site 'Use a DNS name such as frappe.example.org.'
    ask_valid APP_USER 'New Linux application username' frappe valid_user 'Use a valid non-root Linux username.'
    tz=Etc/UTC
    if [[ -f /etc/timezone && -r /etc/timezone ]]; then IFS= read -r tz </etc/timezone || tz=Etc/UTC; fi
    if [[ $tz == Etc/UTC && -L /etc/localtime ]]; then
        tz=$(readlink -f /etc/localtime)
        tz=${tz#/usr/share/zoneinfo/}
    fi
    if ! valid_zone "$tz"; then tz=Etc/UTC; fi
    ask_valid TIMEZONE 'Server and site IANA timezone' "$tz" valid_zone 'Use an IANA timezone such as Etc/UTC.'
    section 05 'Deployment environment'
    printf '\n  1. Development / Testing\n  2. Production\n'
    choose DEPLOY 'Select deployment environment' 1 '^[12]$'
    DEVELOPER=0
    if [[ $DEPLOY == 1 ]]; then
        info 'Developer mode is intended for development only.'
        choose flag 'Enable Frappe developer mode? (y/n)' n '^[yn]$'
        [[ $flag != y ]] || DEVELOPER=1
    else default=y; fi
    section 06 'Security configuration'
    info 'UFW restricts incoming connections; existing SSH access is considered.'
    choose FIREWALL 'Configure UFW? (y/n)' "$default" '^[yn]$'
    info 'Fail2ban can block repeated failed SSH logins.'
    choose BAN 'Configure Fail2ban for SSH? (y/n)' "$default" '^[yn]$'
    section 07 'Web access configuration'
    printf '\n  1. HTTP only\n  2. Public HTTPS (Let'\''s Encrypt)\n'
    choose TLS 'Select web access' 1 '^[12]$'
    EMAIL='' PUBLIC_IP=''
    if [[ $TLS == 2 ]]; then
        info 'Public HTTPS needs working public DNS and inbound TCP ports 80 and 443.'
        ask_valid EMAIL 'Certificate registration email' '' valid_email 'Use a valid email address.'
        ask_valid PUBLIC_IP 'Expected public IPv4 for the site (including NAT)' '' valid_public_ip_format \
            'Use a dotted IPv4 address with octets from 0 to 255.'
    fi
    section 08 'Server resource configuration'
    label 'Detected CPU cores' "$CPU"
    label 'OS-visible RAM' "$(format_kib "$RAM_KIB")"
    label 'Disk free on /' "$(format_kib "$DISK_KIB")"
    label 'Active swap' "$(format_kib "$SWAP_KIB")"
    info 'Existing swap within 5% of the target is accepted without adding a file.'
    choose SWAP_GIB 'Swap target GiB (0 leaves allocation unchanged)' 4 '^([0-9]|1[0-6])$'
    resource_advice
    choose WEB_WORKERS 'Gunicorn workers' "$WEB_DEFAULT" '^[1-8]$'
    info 'Background workers run scheduled jobs, emails, reports and imports.'
    say '      Start with 1 per group (~4 GiB RAM), 2 (~8 GiB), or 3 (~16 GiB+).'
    say '      Two groups run twice the selected number of asynchronous workers.'
    choose BACK_WORKERS 'Background workers per group' 1 '^[1-4]$'
}
summary_group() { say ''; say "$1"; say "${RULE:0:${#1}}"; }
summary() {
    local view=${1:-plan} app mode='Development / Testing' swap_action access
    local -a apps=("${APPS[@]}")
    [[ $DEPLOY != 2 ]] || mode=Production
    if [[ $view == final ]]; then apps=("${ORDER[@]}"); fi
    summary_group Platform
    label 'Installer release' "$RELEASE"
    label 'Operating system' "Ubuntu $TARGET LTS"
    label 'Architecture' amd64
    label 'Frappe version' "$VERSION"
    label 'Installation profile' "${PROFILE_NAMES[PROFILE-1]}"
    label 'Deployment' "$mode"
    summary_group 'Site configuration'
    label 'Site domain' "$SITE"
    label 'Linux application user' "$APP_USER"
    label 'Timezone' "$TIMEZONE"
    label 'Developer mode' "$([[ $DEVELOPER == 1 ]] && echo Enabled || echo Disabled)"
    summary_group Applications
    label 'Frappe Framework' "version-$VERSION (Site)"
    for app in "${apps[@]}"; do
        label "$(app_name "$app")" "${REF[$app]} ($([[ ${ON_SITE[$app]} == yes ]] && echo Site || echo 'Bench only'))"
    done
    if [[ $view == plan ]]; then
        for app in "${CUSTOM[@]}"; do
            access=$([[ ${PRIVATE[$app]} == 2 ]] && echo private || echo public)
            label "Custom app: ${REQUESTED[${app#custom-}]}" "${REF[$app]}"
            label '  Access / destination' "$access / $([[ ${ON_SITE[$app]} == yes ]] && echo Site || echo 'Bench only')"
        done
    fi
    summary_group 'Runtime components'
    label 'Python' "${INSTALLED_PYTHON:-$PYTHON_SERIES}"
    label 'Node.js' "${INSTALLED_NODE:-$NODE_MAJOR}"
    label 'MariaDB' "${INSTALLED_MARIADB:-$DB_SERIES} ($DB_ORIGIN)"
    label 'Redis' "${INSTALLED_REDIS:-$REDIS_MAJOR}"
    label 'Yarn' "$YARN_VERSION"
    label 'PDF engine' "$PDF"
    if [[ -n ${PDF_BINARY:-} ]]; then
        label 'PDF executable' "$PDF_BINARY"
        label 'PDF version' "$PDF_VERSION"
    fi
    if [[ $view == final ]]; then
        label 'uv' "$UV_VERSION"
        label 'Bench CLI' "$BENCH_VERSION"
    fi
    summary_group 'Resource allocation'
    label 'Detected CPU cores' "$CPU"
    label 'OS-visible RAM' "$(format_kib "$RAM_KIB")"
    label 'Disk free on /' "$(format_kib "$DISK_KIB")"
    label 'Disk free for /home' "$(format_kib "$HOME_DISK_KIB")"
    label 'Disk free for /var' "$(format_kib "$VAR_DISK_KIB")"
    report_crash_reservation
    label 'Requested swap' "$((SWAP_GIB*1024)) MiB"
    label 'Existing active swap' "$((SWAP_KIB/1024)) MiB"
    if [[ $view == final ]]; then
        label 'Active swap after setup' "$(($(active_swap_kib)/1024)) MiB"
    else
        if (( SWAP_GIB == 0 )); then swap_action='Leave allocation unchanged'
        elif swap_acceptable "$SWAP_KIB" "$((SWAP_GIB*1024*1024))"; then swap_action='Keep existing (meets target or tolerance)'
        else swap_action='Offer deficit only if safe'; fi
        label 'Planned swap action' "$swap_action"
    fi
    worker_summary
    summary_group 'Security and web access'
    label 'UFW' "$([[ $FIREWALL == y ]] && echo Selected || echo 'Not configured by installer')"
    label 'Fail2ban' "$([[ $BAN == y ]] && echo Selected || echo 'Not configured by installer')"
    label 'Web access' "$([[ $TLS == 2 ]] && echo 'HTTPS (Let'\''s Encrypt)' || echo 'HTTP only')"
    if [[ $TLS == 1 ]]; then
        say 'WARN  HTTP is unencrypted. Use an isolated network or HTTPS reverse proxy.'
    fi
    if [[ $FIREWALL != y ]]; then say 'WARN  Ensure equivalent incoming network restrictions.'; fi
    if [[ $view == plan ]]; then info 'Deployment acceptance requires a clean VM test.'; fi
}
installer_banner() {
    say "$RULE"
    style_line 36 ' OSDuo Frappe Installer'
    say " Version $RELEASE | $OS_NAME $OS_VERSION $ARCH"
    say "$RULE"
    if [[ -n $1 ]]; then info "Planning target: Ubuntu $TARGET LTS amd64 (no changes)."; fi
}

occupied_ports() {
    local ports=0050,01BB,0CEA,18EB,1F40,2328,2AF8,32C8,8124
    awk -v ports="$ports" '
        $4=="0A" {split($2,a,":"); if (index(","ports",",","a[2]",")>0) print FILENAME, a[2]}
    ' /proc/net/tcp /proc/net/tcp6
}
preflight() {
    local path pkg existing unit
    [[ -d /run/systemd/system && $(cat /proc/1/comm) == systemd ]] || die 'A booted systemd server is required.'
    resources
    validate_host_resources || die 'One or more host resource requirements failed.'
    [[ $(readlink -f /home) == /home && $(stat -c '%u:%a' /home) =~ ^0:(755|751|711|750|700)$ ]] ||
        die 'Expected a root-owned, non-writable /home directory, not a symlink.'
    APP_HOME=/home/$APP_USER BENCH_DIR=/home/$APP_USER/$BENCH_NAME
    if getent passwd "$APP_USER" >/dev/null || getent group "$APP_USER" >/dev/null; then
        die 'The application user or group already exists.'
    fi
    for path in "$APP_HOME" "$RUNTIME" /var/lib/mysql /var/lib/postgresql /etc/mysql/mariadb.cnf \
        /etc/nginx /etc/supervisor /etc/redis /etc/letsencrypt /etc/default/google-chrome \
        /etc/apt/sources.list.d/osduo-{mariadb,chrome}.list /etc/apt/keyrings/osduo-{mariadb,chrome}.gpg \
        /etc/sysctl.d/99-osduo-frappe.conf /etc/fail2ban/jail.d/osduo-sshd.local \
        /var/log/osduo-frappe /var/lib/osduo-frappe /usr/local/bin/bench /usr/sbin/policy-rc.d; do
        [[ ! -e $path && ! -L $path ]] || die "Existing path $path; use a fresh dedicated server."
    done
    existing=$(find /home /root /opt /srv /var/www -maxdepth 5 \
        \( -name common_site_config.json -o -name frappe-bench \) -print 2>/dev/null || :)
    [[ -z $existing ]] || die 'Existing Bench or Frappe configuration detected.'
    for pkg in mariadb-server mysql-server mysql-server-core-8.0 mysql-server-core-8.4 \
        postgresql nginx nginx-core apache2 caddy supervisor redis-server valkey-server; do
        case $(package_status "$pkg" || :) in
            ''|not-installed|config-files) ;;
            *) die "Existing or incomplete $pkg installation." ;;
        esac
    done
    for unit in mariadb mysql postgresql nginx apache2 redis-server valkey-server supervisor; do
        if systemctl is-active --quiet "$unit"; then die "Existing service $unit is running."; fi
    done
    existing=$(occupied_ports)
    [[ -z $existing ]] || die "A required TCP listener is already occupied (/proc hexadecimal ports: $existing)."
}

start_log() {
    install -d -m 0700 -o root -g root /var/log/osduo-frappe
    LOG=/var/log/osduo-frappe/install.log
    root_config 0600 "$LOG" </dev/null
    TMP=$(mktemp -d /run/osduo-frappe.XXXXXXXX)
    chmod 0711 "$TMP"
    say "OSDuo $RELEASE: Ubuntu $TARGET, Frappe v$VERSION, $SITE; private repository URLs are omitted."
}
apt_do() { host_cmd timeout --kill-after=30s 30m apt-get -o DPkg::Lock::Timeout=90 "$@" </dev/null; }
package_status() { dpkg-query -W -f='${db:Status-Status}' -- "$1" 2>/dev/null; }
package_installed() { [[ $(package_status "$1") == installed ]]; }
apt_candidate() {
    # Consume all input so apt-cache cannot get SIGPIPE under pipefail.
    apt-cache policy "$1" | awk '
        $1 == "Candidate:" { count++; value=$2 }
        END { if (count != 1 || value == "" || value == "(none)") exit 1; print value }
    '
}
apt_check() {
    local pkg candidate
    for pkg in "$@"; do
        candidate=$(apt_candidate "$pkg") || die "No APT candidate for $pkg on $SUITE. Check signed release sources (including universe)."
        printf 'APT candidate: %s %s\n' "$pkg" "$candidate" >> "$LOG"
    done
}
apt_install() {
    apt_check "$@"
    apt_do -s --no-remove --no-install-recommends install "$@" || die 'APT dependency simulation failed; see the restricted log.'
    apt_do -y --no-remove --no-install-recommends install "$@"
    verify_packages "$@"
}
verify_packages() {
    local pkg
    for pkg; do package_installed "$pkg" || die "APT did not leave $pkg in the installed state."; done
}
repo_key() {
    local url=$1 fingerprint=$2 name=$3 got
    fetch_https "$url" -o "$TMP/$name.asc"
    got=$(gpg --batch --homedir "$TMP/gnupg" --with-colons --show-keys "$TMP/$name.asc" 2>>"$LOG" |
        awk -F: '$1=="pub"{p=1;next} p && $1=="fpr"{print $10;p=0}')
    [[ $got == "$fingerprint" ]] || die "Unexpected $name signing key fingerprint."
    gpg --batch --homedir "$TMP/gnupg" --dearmor < "$TMP/$name.asc" > "$TMP/$name.gpg"
    root_config 0644 "/etc/apt/keyrings/osduo-$name.gpg" < "$TMP/$name.gpg"
}
block_package_services() {
    if [[ -e /usr/sbin/policy-rc.d || -L /usr/sbin/policy-rc.d ]]; then
        die 'Existing package service policy; use a fresh booted Ubuntu Server VM.'
    fi
    (set -o noclobber; cat > /usr/sbin/policy-rc.d <<'SH'
#!/bin/sh
# Temporary OSDuo package service policy
case "$1" in
    mariadb*|mysql*|redis*|nginx*|supervisor*|fail2ban*|qemu-guest-agent*) exit 101 ;;
esac
exit 0
SH
    )
    PACKAGE_POLICY=1
    chown root:root /usr/sbin/policy-rc.d
    chmod 0755 /usr/sbin/policy-rc.d
}
remove_package_policy() {
    (( PACKAGE_POLICY )) || return 0
    [[ ! -L /usr/sbin/policy-rc.d ]] &&
        grep -qxF '# Temporary OSDuo package service policy' /usr/sbin/policy-rc.d &&
        rm -- /usr/sbin/policy-rc.d || return 1
    PACKAGE_POLICY=0
}
candidate_series() {
    /usr/bin/python3 - "$@" <<'PY'
import apt, sys
series, origin, host, *names = sys.argv[1:]
cache = apt.Cache()
for name in names:
    c = cache[name].candidate if name in cache else None
    if c is None or not c.version.split(":", 1)[-1].startswith(series + "."):
        sys.exit(f"Unexpected {name} candidate: {c.version if c else 'none'}; expected series {series}.")
    origins = [o for o in c.origins if o.site or o.archive != "now"]
    if not origins or not all(o.trusted and o.origin == origin and (host == "-" or o.site == host)
                              for o in origins):
        actual = ", ".join(f"{o.origin}@{o.site} (trusted={o.trusted})" for o in origins) or "none"
        sys.exit(f"Unexpected APT origin for {name}: {actual}; expected trusted {origin}, host {host}.")
PY
}
qemu_guest() { [[ $1 == kvm || $1 == qemu ]]; }
install_qemu_agent() {
    qemu_guest "$1" || return 0
    if package_installed qemu-guest-agent; then return 0; fi
    local candidate
    if ! candidate=$(apt_candidate qemu-guest-agent); then
        warn 'QEMU guest agent package is unavailable (no APT candidate).'
    elif ! apt_do -s --no-remove --no-install-recommends install qemu-guest-agent ||
         ! apt_do -y --no-remove --no-install-recommends install qemu-guest-agent; then
        warn "Optional QEMU guest agent $candidate could not be installed; see the restricted log."
    fi
}
start_qemu_agent() {
    qemu_guest "$1" || return 0
    local unit=qemu-guest-agent.service load
    if ! package_installed qemu-guest-agent; then
        say 'SKIP  QEMU guest agent service: package is not installed.'
        return 0
    fi
    say 'PASS  qemu-guest-agent package is installed.'
    if [[ ! -c $QEMU_CHANNEL ]]; then
        warn 'QEMU guest agent channel absent; enable it at the hypervisor if required.'
        return 0
    fi
    load=$(systemctl show --property=LoadState --value "$unit" 2>/dev/null) || load=unknown
    case $load in
        loaded)
            # Ubuntu packages use device-driven activation; do not enable or replace the unit.
            if systemctl is-active --quiet "$unit" ||
               { host_cmd systemctl start "$unit" && systemctl is-active --quiet "$unit"; }; then
                say 'PASS  QEMU guest agent service is active.'
            else warn 'QEMU guest agent service is not active after startup; inspect its journal.'; fi ;;
        not-found) warn 'QEMU guest agent systemd unit is missing; no startup attempted.' ;;
        *) warn "QEMU guest agent systemd unit is not loadable ($load); no startup attempted." ;;
    esac
}
package_setup() {
    export DEBIAN_FRONTEND=noninteractive
    export NEEDRESTART_MODE=l
    apt_do -o APT::Update::Error-Mode=any update
    apt_install ca-certificates curl git gpg python3 python3-apt
    install -d -m 0700 -o root -g root "$TMP/gnupg"
    install -d -m 0755 -o root -g root /etc/apt/keyrings
    if [[ $DB_ORIGIN == MariaDB ]]; then
        repo_key https://mariadb.org/mariadb_release_signing_key.pgp \
            177F4010FE56CA3336300305F1656F24C74CD1D8 mariadb
        root_config 0644 /etc/apt/sources.list.d/osduo-mariadb.list <<< \
            "deb [arch=amd64 signed-by=/etc/apt/keyrings/osduo-mariadb.gpg] https://dlm.mariadb.com/repo/mariadb-server/11.8/repo/ubuntu $SUITE main"
    fi
    if [[ $PDF == chromium ]]; then
        repo_key https://dl.google.com/linux/linux_signing_key.pub EB4C1BFD4F042F6DDDCCEC917721F63BD38B4796 chrome
        root_config 0644 /etc/apt/sources.list.d/osduo-chrome.list <<< \
            'deb [arch=amd64 signed-by=/etc/apt/keyrings/osduo-chrome.gpg] https://dl.google.com/linux/chrome/deb/ stable main'
        root_config 0644 /etc/default/google-chrome <<'CONF'
repo_add_once="false"
repo_reenable_on_distupgrade="false"
CONF
    fi
    if [[ $DB_ORIGIN == MariaDB || $PDF == chromium ]]; then
        apt_do -o APT::Update::Error-Mode=any update
    fi
    local host=- wk
    [[ $DB_ORIGIN != MariaDB ]] || host=dlm.mariadb.com
    candidate_series "$DB_SERIES" "$DB_ORIGIN" "$host" mariadb-server mariadb-client libmariadb-dev libmariadb-dev-compat
    candidate_series "$REDIS_MAJOR" Ubuntu - redis-server redis-tools
    PKGS=(acl bind9-dnsutils build-essential file gzip iproute2 jq libcairo2 libffi-dev libmariadb-dev
          libmariadb-dev-compat libpango-1.0-0 libpangoft2-1.0-0 libssl-dev
          mariadb-client mariadb-server nano nginx openssl pkg-config redis-server redis-tools
          sudo supervisor tar tzdata unzip xz-utils fonts-dejavu fonts-liberation)
    if [[ $PDF == chromium ]]; then
        PKGS+=(google-chrome-stable)
    else
        wk=''
        if ! package_installed wkhtmltox; then
            wk=wkhtmltox_0.12.6.1-3.jammy_amd64.deb
            fetch_https "https://github.com/wkhtmltopdf/packaging/releases/download/0.12.6.1-3/$wk" -o "$TMP/$wk"
            printf '%s  %s\n' "$WK_SHA" "$TMP/$wk" | host_cmd sha256sum -c -
        fi
        PKGS+=(fontconfig xfonts-base xfonts-75dpi)
    fi
    [[ $TLS != 2 ]] || PKGS+=(certbot)
    [[ $FIREWALL != y ]] || PKGS+=(ufw)
    [[ $BAN != y ]] || PKGS+=(fail2ban nftables python3-systemd)
    local virt
    virt=$(systemd-detect-virt --vm || :)
    block_package_services
    if [[ $PDF == wkhtmltopdf && -n $wk ]]; then
        # Let APT solve versioned t64 Provides against the current release, not Jammy sources.
        apt_check "${PKGS[@]}"
        apt_do -s --no-remove --no-install-recommends install "${PKGS[@]}" "$TMP/$wk" ||
            die 'Patched-Qt package does not resolve on this host; no fallback to unpatched wkhtmltopdf.'
        apt_do -y --no-remove --no-install-recommends install "${PKGS[@]}" "$TMP/$wk"
        verify_packages "${PKGS[@]}" wkhtmltox
    else
        apt_install "${PKGS[@]}"
    fi
    verify_pdf_package || die 'The installed PDF executable cannot start; check package dependencies.'
    install_qemu_agent "$virt"
    remove_package_policy
    host_cmd systemctl disable --now redis-server
    pass 'Required system dependencies installed.'
    if qemu_guest "$virt"; then start_qemu_agent "$virt"; else skip 'QEMU guest agent: not a KVM/QEMU guest.'; fi
}

swap_fstab_entries() {
    awk -v path="$SWAP_FILE" '$1 == path { n++ } END { print n+0 }' "$SWAP_FSTAB"
}
swap_allocation_safe() {
    local bytes=$1 entries free fs
    if [[ -e $SWAP_FILE || -L $SWAP_FILE || ! -f $SWAP_FSTAB || -L $SWAP_FSTAB ]] ||
       ! entries=$(swap_fstab_entries) || [[ $entries != 0 ]]; then
        warn 'Swap allocation skipped: supplemental file or fstab entry already exists, or fstab is unsafe.'
        return 1
    fi
    if ! fs=$(findmnt -n -o FSTYPE -T "${SWAP_FILE%/*}/") ||
       ! free=$(df -Pk "${SWAP_FILE%/*}/" | awk 'END {print $4}') ||
       [[ $fs != ext4 || ! $free =~ ^[0-9]+$ ]] || (( free*1024 < bytes+12*1024**3 )); then
        warn 'Swap allocation skipped: ext4 and at least 12 GiB free after allocation are required.'
        return 1
    fi
}
allocate_swap() {
    local bytes=$1 target=$2 active names
    # Recheck after confirmation. Never overwrite an existing file or follow a symlink.
    swap_allocation_safe "$bytes" || return 0
    (set -o noclobber; : > "$SWAP_FILE") || die 'Could not create a new supplemental swap file.'
    chown root:root "$SWAP_FILE"
    chmod 0600 "$SWAP_FILE"
    if ! host_cmd dd if=/dev/zero of="$SWAP_FILE" bs=1M count="$bytes" iflag=count_bytes conv=fsync ||
       ! host_cmd mkswap "$SWAP_FILE" || ! host_cmd swapon "$SWAP_FILE"; then
        rm -f -- "$SWAP_FILE"
        die 'Could not activate the supplemental swap file; existing swap was not changed.'
    fi
    active=$(active_swap_kib)
    names=$(swapon --show=NAME --noheadings --raw)
    if ! grep -Fxq -- "$SWAP_FILE" <<< "$names" || (( active < target )); then
        die "Supplemental swap verification failed: requested $((target/1024)) MiB, active $((active/1024)) MiB. Check active swap before editing fstab."
    fi
    [[ -f $SWAP_FSTAB && ! -L $SWAP_FSTAB && $(swap_fstab_entries) == 0 ]] ||
        die 'Swap fstab path changed or the supplemental entry appeared during allocation; not editing fstab.'
    printf '\n%s none swap sw 0 0\n' "$SWAP_FILE" >> "$SWAP_FSTAB"
    [[ $(swap_fstab_entries) == 1 ]] || die 'Could not verify the persistent supplemental swap entry.'
    say "PASS  Swap is active and persistent: requested $((target/1024)) MiB, active $((active/1024)) MiB."
}
prepare_swap() {
    local target=$((SWAP_GIB*1024*1024)) active deficit pagesize bytes accept
    active=$(active_swap_kib)
    info "Requested swap: $((target/1024)) MiB"
    info "Existing swap : $((active/1024)) MiB"
    if (( target == 0 )); then
        say "PASS  Swap allocation unchanged (target 0; existing $((active/1024)) MiB active)."
    elif swap_acceptable "$active" "$target"; then
        say "PASS  Existing swap accepted: requested $((target/1024)) MiB, existing $((active/1024)) MiB active (at target or within 5%)."
    else
        deficit=$((target-active))
        say "Swap requested: $((target/1024)) MiB; existing: $((active/1024)) MiB; deficit: $(((deficit+1023)/1024)) MiB (rounded up)."
        pagesize=$(getconf PAGESIZE)
        # Round up to whole pages and include the swap header page.
        bytes=$(( ((deficit*1024+pagesize-1)/pagesize+1)*pagesize ))
        if swap_allocation_safe "$bytes"; then
            info 'A supplemental file adds only the deficit; existing swap is kept.'
            choose accept 'Create persistent supplemental swap for the deficit? (y/n)' n '^[yn]$'
            if [[ $accept == y ]]; then allocate_swap "$bytes" "$target"; else
                say 'SKIP  Supplement declined; existing swap allocation preserved.'
            fi
        fi
    fi
    root_config 0644 "$SWAP_SYSCTL" <<< 'vm.swappiness = 10'
    host_cmd sysctl -p "$SWAP_SYSCTL"
    say 'PASS  Swap configuration complete; swappiness set to 10.'
}
configure_timezone() {
    host_cmd timedatectl set-timezone "$TIMEZONE"
    say "PASS  Server timezone configured: $TIMEZONE."
}
password_prompt() {
    say ''
    info "Set the Linux login password for user '$APP_USER'."
    say '      This password is for Linux login and authorized sudo operations.'
    say '      It is not the Frappe Administrator password or MariaDB password.'
}
set_login_password() { passwd "$1" </dev/tty >/dev/tty 2>/dev/tty; }
make_user() {
    info "Creating Linux application account: $APP_USER"
    host_cmd useradd -m -U -d "$APP_HOME" -s /bin/bash -G sudo -- "$APP_USER"
    chown "$APP_USER:$APP_USER" "$APP_HOME"
    chmod 0700 "$APP_HOME"
    password_prompt
    set_login_password "$APP_USER"
    runuser -u "$APP_USER" -- env -i HOME="$APP_HOME" PATH=/usr/bin:/bin bash -s <<'SH'
set -eu
umask 077
for f in .profile .bashrc; do
    printf '\nexport PATH="$HOME/.local/bin:/opt/osduo-frappe/bin:$PATH"\n' >> "$HOME/$f"
done
SH
    APP_PATH="$APP_HOME/.local/bin:$RUNTIME/bin:/usr/local/bin:/usr/bin:/bin"
    say "PASS  Linux application account $APP_USER is configured with password-protected sudo access."
}
app_at() {
    local dir=$1; shift
    # shellcheck disable=SC2016
    runuser -u "$APP_USER" -- env -i HOME="$APP_HOME" USER="$APP_USER" LOGNAME="$APP_USER" \
        PATH="$APP_PATH" LANG=C.UTF-8 UV_NO_MODIFY_PATH=1 GIT_TERMINAL_PROMPT=0 \
        bash -c 'umask 077; cd -- "$1" && shift && exec "$@"' bash "$dir" "$@" 9>&-
}
# Bench 5.31.1's supported image-build environment bypasses Supervisor reload,
# including the unconditional init path. No controlling terminal or elevation.
provision_at() {
    local directory=$1 limit=$2
    shift 2
    app_at "$directory" setsid --wait timeout --kill-after=15s "$limit" \
        setpriv --no-new-privs env CI=1 NO_COLOR=1 FRAPPE_DOCKER_BUILD=1 \
        GIT_TERMINAL_PROMPT=0 UV_NO_PROGRESS=1 "$@"
}
install_bench_command() {
    local operation=$1
    shift
    diagnostic_cmd "$operation" provision_at "$BENCH_DIR" 30m "$APP_HOME/.local/bin/bench" "$@" </dev/null
}
install_runtimes() {
    local node_base node_archive sha version bin
    install -d -m 0755 -o root -g root "$RUNTIME" "$RUNTIME"/{bin,node,yarn}
    info "Downloading Node.js $NODE_MAJOR and its published SHA-256 manifest."
    node_base=https://nodejs.org/dist/latest-v$NODE_MAJOR.x
    host_cmd fetch_https "$node_base/SHASUMS256.txt" -o "$TMP/node-sums"
    node_archive=$(awk -v major="$NODE_MAJOR" '$2 ~ "^node-v"major"\\.[0-9]+\\.[0-9]+-linux-x64\\.tar\\.xz$" {print $2}' "$TMP/node-sums")
    [[ $node_archive =~ ^node-v${NODE_MAJOR}\.[0-9]+\.[0-9]+-linux-x64\.tar\.xz$ ]]
    sha=$(awk -v name="$node_archive" '$2==name {print $1}' "$TMP/node-sums")
    [[ $sha =~ ^[a-f0-9]{64}$ ]]
    local node_version=${node_archive#node-}
    node_version=${node_version%-linux-x64.tar.xz}
    host_cmd fetch_https "https://nodejs.org/dist/$node_version/$node_archive" -o "$TMP/node.txz"
    printf '%s  %s\n' "$sha" "$TMP/node.txz" | host_cmd sha256sum -c -
    pass 'Node.js archive integrity verified.'
    info 'Installing Node.js.'
    (umask 022; host_cmd tar --no-same-owner --no-same-permissions -xJf "$TMP/node.txz" --strip-components=1 -C "$RUNTIME/node")
    for bin in node npm npx; do ln -s "../node/bin/$bin" "$RUNTIME/bin/$bin"; done
    version=$(app_at "$APP_HOME" node --version)
    [[ $version == "$node_version" ]] || die 'Installed Node.js version does not match the verified archive.'
    INSTALLED_NODE=$version
    pass "Node.js $version installed."

    info "Downloading and installing Yarn $YARN_VERSION."
    host_cmd fetch_https "https://registry.npmjs.org/yarn/-/yarn-$YARN_VERSION.tgz" -o "$TMP/yarn.tgz"
    printf '%s  %s\n' "$YARN_SHA" "$TMP/yarn.tgz" | host_cmd sha512sum -c -
    (umask 022; host_cmd tar --no-same-owner --no-same-permissions -xzf "$TMP/yarn.tgz" --strip-components=1 -C "$RUNTIME/yarn")
    ln -s ../yarn/bin/yarn.js "$RUNTIME/bin/yarn"
    version=$(app_at "$APP_HOME" yarn --version)
    [[ $version == "$YARN_VERSION" ]] || die 'Installed Yarn version is unexpected.'
    pass "Yarn $version installed and verified."

    info "Downloading and installing uv $UV_VERSION."
    host_cmd fetch_https "https://github.com/astral-sh/uv/releases/download/$UV_VERSION/uv-x86_64-unknown-linux-gnu.tar.gz" -o "$TMP/uv.tgz"
    printf '%s  %s\n' "$UV_SHA" "$TMP/uv.tgz" | host_cmd sha256sum -c -
    (umask 022; host_cmd tar --no-same-owner --no-same-permissions -xzf "$TMP/uv.tgz" --strip-components=1 -C "$RUNTIME/bin")
    version=$(app_at "$APP_HOME" uv --version)
    [[ $version == "uv $UV_VERSION" || $version == "uv $UV_VERSION "* ]] || die 'Installed uv version is unexpected.'
    pass "uv $UV_VERSION installed and verified."

    info "Installing managed Python $PYTHON_SERIES."
    host_cmd app_at "$APP_HOME" uv python install "$PYTHON_SERIES"
    APP_PYTHON=$(app_at "$APP_HOME" uv python find --managed-python --no-python-downloads "$PYTHON_SERIES")
    [[ $APP_PYTHON == "$APP_HOME/"* ]]
    app_at "$APP_HOME" test -x "$APP_PYTHON"
    version=$(app_at "$APP_HOME" "$APP_PYTHON" --version)
    [[ $version == "Python $PYTHON_SERIES."* ]] || die 'Installed managed Python version is unexpected.'
    INSTALLED_PYTHON=${version#Python }
    pass "Managed $version installed and verified."

    info "Installing Frappe Bench CLI $BENCH_VERSION."
    host_cmd app_at "$APP_HOME" uv tool install --python "$APP_PYTHON" --with packaging "frappe-bench==$BENCH_VERSION"
    version=$(app_at "$APP_HOME" "$APP_HOME/.local/bin/bench" --version)
    [[ $version == "$BENCH_VERSION" ]] || die 'Installed Bench CLI version is unexpected.'
    host_cmd runuser -l "$APP_USER" -c 'command -v bench && bench --version'
    pass "Frappe Bench CLI $version installed and available at login."
}

# Git sends only a matching HTTPS credential request to this read-only helper.
# The helper is passed to Git for ls-remote/clone only, never to package scripts.
write_git_helper() {
    root_config 0755 "$TMP/git-credential-osduo" <<'SH'
#!/bin/bash
set +x
set -eu
[[ ${1-} == get ]] || exit 0
protocol='' host='' path=''
while IFS='=' read -r key value && [[ -n $key ]]; do
    case $key in protocol) protocol=$value;; host) host=$value;; path) path=$value;; esac
done
[[ $protocol == https && $host == github.com ]] || exit 0
{
    IFS= read -r repo
    [[ $path == "$repo" ]] || exit 0
    IFS= read -r login
    IFS= read -r token
} < "${0%/*}/github.credential"
printf 'username=%s\npassword=%s\n' "$login" "$token"
SH
}
write_git_credential() {
    local repo=$1 login=$2
    # GITHUB_PAT is a non-exported shell variable; printf is a Bash builtin.
    (umask 077; set -o noclobber; printf '%s\n' "$repo" "$login" "$GITHUB_PAT" > "$TMP/github.credential")
}
collect_git_credential() {
    local repo=$1 login
    choose login 'GitHub username for this private repository' '' '^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$'
    info 'Use a GitHub personal access token with Contents read access.'
    while :; do
        read_hidden GITHUB_PAT 'GitHub PAT (hidden)'
        [[ $GITHUB_PAT =~ ^[A-Za-z0-9_]{20,255}$ ]] && break
        unset GITHUB_PAT
        printf 'Invalid GitHub PAT format.\n' >&2
    done
    write_git_credential "$repo" "$login"
    unset GITHUB_PAT
    chown "$APP_USER:$APP_USER" "$TMP/github.credential"
    readable_by "$APP_USER" "$TMP/github.credential"
}
git_fetch() {
    local helper=$1; shift
    local -a config=(-c credential.helper= -c credential.useHttpPath=true -c http.followRedirects=false
                     -c http.sslVerify=true -c core.hooksPath=/dev/null -c protocol.file.allow=never)
    [[ -z $helper ]] || config+=(-c "credential.helper=$helper")
    provision_at "$APP_HOME" 4m env GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
        git "${config[@]}" "$@" </dev/null
}
remote_revision() {
    local helper=$1 url=$2 ref=$3 out head tag peeled
    out=$(git_fetch "$helper" ls-remote --exit-code -- "$url" "refs/heads/$ref" "refs/tags/$ref" "refs/tags/$ref^{}" 2>/dev/null) || return 1
    head=$(awk -v ref="refs/heads/$ref" '$2==ref {print $1}' <<< "$out")
    tag=$(awk -v ref="refs/tags/$ref" '$2==ref {print $1}' <<< "$out")
    peeled=$(awk -v ref="refs/tags/$ref^{}" '$2==ref {print $1}' <<< "$out")
    [[ -z $head || -z $tag ]] || return 1
    local commit=${head:-${peeled:-$tag}}
    [[ $commit =~ ^[a-f0-9]{40}$ ]] || return 1
    printf '%s\n' "$commit"
}
inspect_app() {
    # Parse source files without importing the application or running packaging hooks.
    app_at "$APP_HOME" /usr/bin/python3 - "$@" <<'PY'
import ast, pathlib, re, sys, tomllib

root, expected = pathlib.Path(sys.argv[1]), sys.argv[2]
valid = re.compile(r"[a-z][a-z0-9_]{0,62}\Z")
choices = [p.parent.name for p in root.glob("*/hooks.py")
           if valid.fullmatch(p.parent.name) and not p.is_symlink() and not p.parent.is_symlink()]
if expected == "auto":
    if len(choices) != 1:
        sys.exit("App name cannot be detected unambiguously; provide the verified package name.")
    expected = choices[0]
if expected not in choices:
    sys.exit("Expected app package with a regular hooks.py was not found.")
hooks_path = root / expected / "hooks.py"
tree = ast.parse(hooks_path.read_text())

def literal(key, default):
    writes = [n for n in ast.walk(tree) if isinstance(n, ast.Name) and n.id == key and
              isinstance(n.ctx, (ast.Store, ast.Del))]
    if key == "required_apps" and any((isinstance(n, ast.Name) and n.id == key and isinstance(n.ctx, ast.Load))
                                     or (isinstance(n, ast.alias) and (n.asname or n.name) == key)
                                     for n in ast.walk(tree)):
        sys.exit("Cannot resolve dynamic required_apps; review the application manually.")
    if not writes:
        return default
    for n in tree.body:
        if (len(writes) == 1 and isinstance(n, ast.Assign) and len(n.targets) == 1 and
                n.targets[0] is writes[0]):
            try:
                return ast.literal_eval(n.value)
            except (TypeError, ValueError):
                break
    sys.exit(f"Cannot resolve dynamic {key}; review the application manually.")

if literal("app_name", expected) != expected:
    sys.exit("hooks.py app_name does not match the app package.")
deps = literal("required_apps", [])
if not isinstance(deps, (list, tuple)):
    sys.exit("Cannot resolve required_apps: expected a literal list or tuple.")
project = root / "pyproject.toml"
if project.is_symlink():
    sys.exit("Symlinked pyproject.toml is not supported.")
if project.is_file():
    metadata = tomllib.loads(project.read_text())
    if metadata.get("project", {}).get("name", expected) != expected:
        sys.exit("Bench requires the Python distribution name to match the Frappe package.")
    tool = metadata.get("tool", {}).get("bench", {})
    deps = [*deps, *tool.get("frappe-dependencies", {})]
result = set()
for dep in deps:
    if not isinstance(dep, str) or not re.fullmatch(r"(?:[A-Za-z0-9_.-]+/)?[A-Za-z0-9_.-]+", dep):
        sys.exit("Unresolved dependency syntax; use a verified literal app or owner/repository name.")
    dep = dep.rsplit("/", 1)[-1].removesuffix(".git").replace("-", "_").lower()
    if not valid.fullmatch(dep):
        sys.exit("Unresolved dependency app name.")
    if dep != "frappe":
        result.add(dep)
print(expected, *sorted(result))
PY
}
stage_repo() {
    local id=$1 expected=$2 dir=$3 helper='' info revision got
    if [[ $id == custom-* ]]; then info "Verifying custom repository $(( ${id#custom-} + 1 )) (URL hidden)."
    else info "Verifying $(app_name "$id") repository."; fi
    if [[ ${PRIVATE[$id]} == 2 ]]; then
        collect_git_credential "${URL[$id]#https://github.com/}"
        helper=$TMP/git-credential-osduo
    fi
    revision=$(remote_revision "$helper" "${URL[$id]}" "${REF[$id]}") ||
        die "Repository/ref inaccessible or ambiguous for $id; check URL, branch/tag and token permissions."
    git_fetch "$helper" clone --depth 1 --single-branch --no-recurse-submodules --origin upstream --branch "${REF[$id]}" \
        -- "${URL[$id]}" "$dir" >/dev/null 2>&1 || die "Could not clone $id."
    [[ -z $helper ]] || rm -- "$TMP/github.credential"
    got=$(app_at "$dir" git rev-parse HEAD)
    [[ $got == "$revision" ]] || die "The ref for $id changed while cloning; review the fetched checkout."
    info=$(inspect_app "$dir" "$expected" 2>/dev/null) ||
        die "Cannot determine app identity or static dependencies for $id. Review app_name, required_apps, and pyproject.toml."
    FOUND_APP=${info%% *}
    FOUND_DEP=''
    [[ $info == "$FOUND_APP" ]] || FOUND_DEP=${info#* }
    valid_app "$FOUND_APP" || die 'Invalid application package detected.'
    REV[$FOUND_APP]=$revision
    pass "Verified $(app_name "$FOUND_APP") at ${revision:0:12}."
}
visit() {
    local app=$1 dependency
    [[ ${MARK[$app]-} != 'done' ]] || return 0
    [[ ${MARK[$app]-} != active ]] || die "Application dependency cycle at $app."
    MARK[$app]=active
    for dependency in ${DEP[$app]-}; do
        [[ ${ON_SITE[$dependency]+set} ]] || die "$app requires missing application $dependency."
        if [[ ${ON_SITE[$app]} == yes && ${ON_SITE[$dependency]} != yes ]]; then
            die "$app requires $dependency on the site, but it was selected for Bench only."
        fi
        visit "$dependency"
    done
    MARK[$app]='done' ORDER+=("$app")
}
resolve_apps() {
    local app
    MARK=() ORDER=()
    for app in "${APPS[@]}"; do visit "$app"; done
}
prepare_app_repos() {
    local app id reserved
    declare -gA APP_SOURCE=()
    IMPORTS=$APP_HOME/.osduo-imports
    app_at "$APP_HOME" mkdir -m 0700 -- "$IMPORTS"
    URL[frappe]=https://github.com/frappe/frappe.git REF[frappe]=version-$VERSION PRIVATE[frappe]=0
    stage_repo frappe frappe "$IMPORTS/frappe"
    APP_SOURCE[frappe]=$IMPORTS/frappe
    write_git_helper
    for app in "${APPS[@]}"; do
        stage_repo "$app" "$app" "$IMPORTS/$app"
        DEP[$app]="${DEP[$app]-} $FOUND_DEP"
        APP_SOURCE[$app]=$IMPORTS/$app
    done
    for id in "${CUSTOM[@]}"; do
        stage_repo "$id" "${REQUESTED[${id#custom-}]}" "$IMPORTS/$id"
        app=$FOUND_APP
        [[ $app != frappe && ! ${ON_SITE[$app]+set} ]] || die 'Duplicate custom app package.'
        for reserved in erpnext hrms india_compliance crm helpdesk telephony insights; do
            [[ $app != "$reserved" ]] || die "Reserved standard app name: $app."
        done
        APP_SOURCE[$app]=$IMPORTS/$id APPS+=("$app")
        DEP[$app]=$FOUND_DEP URL[$app]=${URL[$id]} REF[$app]=${REF[$id]} ON_SITE[$app]=${ON_SITE[$id]}
    done
    rm -- "$TMP/git-credential-osduo"
    [[ ! -e $TMP/github.credential ]] || die 'Temporary Git credential still exists.'
    resolve_apps
    pass 'Repository references and application dependency order verified.'
}

write_mariadb_config() {
    root_config 0644 "$DB_CONFIG" <<'CNF'
[mysqld]
bind-address = 127.0.0.1
character-set-server = utf8mb4
collation-server = utf8mb4_unicode_ci
local_infile = 0
CNF
}
db_parameter() {
    local label=$1 query=$2 expected=$3 match=${4:-exact} value
    if ! value=$(db_root -e "$query" 2>/dev/null); then
        say "FAIL  MariaDB $label: expected $expected; actual unavailable (socket query failed)."
        return 1
    fi
    case $match in
        series) [[ $value == "$expected."* ]] ;;
        socket) [[ $value == /* && -S $value ]] ;;
        exact) [[ $value == "$expected" ]] ;;
    esac && {
        case $match in
            socket) DB_SOCKET=$value ;;
            series) INSTALLED_MARIADB=$value ;;
        esac
        say "PASS  MariaDB $label: $value."
        return 0
    }
    say "FAIL  MariaDB $label: expected $expected; actual ${value:-<empty>}."
    return 1
}
root_auth_methods() {
    # MariaDB 10.11 and 11.8: auth_or, when present, is the effective list.
    # Entries without a plugin inherit the top-level method. Only emit verdicts.
    db_root --raw -e "SELECT Priv FROM mysql.global_priv WHERE User='root' AND Host='localhost'" 2>/dev/null |
        /usr/bin/python3 -c '
import json, sys

def unique_keys(pairs):
    result = {}
    for key, val in pairs:
        if key in result:
            raise ValueError()
        result[key] = val
    return result

try:
    record = json.load(sys.stdin, object_pairs_hook=unique_keys)
    branches = record.get("auth_or", [{}])
    if not isinstance(branches, list) or not branches:
        raise ValueError()
    socket = False
    safe = True
    for branch in branches:
        if not isinstance(branch, dict):
            raise ValueError()
        method = branch if "plugin" in branch else record
        plugin = method["plugin"]
        auth = method.get("authentication_string", "")
        if not isinstance(plugin, str) or not isinstance(auth, str):
            raise ValueError()
        socket |= plugin == "unix_socket"
        safe &= plugin == "unix_socket" or (plugin == "mysql_native_password" and auth == "invalid")
    print("yes" if socket else "no", "yes" if safe else "no")
except (ValueError, AttributeError, TypeError, KeyError):
    sys.exit(1)
' 2>/dev/null
}
unprivileged_root_probe() {
    local uid output rc
    local denied="^ERROR (1698|1045) \\(28000\\): Access denied for user 'root'@'localhost'( \\(using password: NO\\))?$"
    if ! uid=$(id -u nobody 2>/dev/null) || [[ ! $uid =~ ^[1-9][0-9]*$ ]]; then
        say 'FAIL  Unprivileged root authentication test account is unavailable.'
        return 1
    fi
    if output=$(mariadb_socket nobody -e 'SELECT CURRENT_USER()' </dev/null 2>&1); then
        say 'FAIL  Unprivileged account unexpectedly connected as MariaDB root.'
        return 1
    else
        rc=$?
    fi
    if [[ $rc == 1 && $output =~ $denied ]]; then
        say 'PASS  Unprivileged root authentication rejected by MariaDB.'
    else
        say "FAIL  Unprivileged root probe did not reach a MariaDB authentication rejection (exit $rc)."
        say 'INFO  Check the unprivileged account, socket permissions and service health.'
        return 1
    fi
}
validate_root_authentication() {
    local effective methods method_socket method_safe failed=0
    if ! is_os_root; then
        say 'FAIL  MariaDB root authentication validation requires effective OS root.'
        return 1
    fi
    if ! effective=$(db_root -e 'SELECT CURRENT_USER()' </dev/null 2>/dev/null); then
        say 'FAIL  MariaDB root socket connection without credentials failed.'
        return 1
    fi
    say 'PASS  MariaDB root socket connection without credentials.'
    if [[ $effective != root@localhost ]]; then
        say 'FAIL  MariaDB effective identity is not root@localhost.'
        return 1
    fi
    say 'PASS  MariaDB effective identity: root@localhost.'
    db_parameter 'Unix socket authentication plugin status' \
        "SELECT PLUGIN_STATUS FROM information_schema.PLUGINS WHERE PLUGIN_NAME='unix_socket'" ACTIVE ||
        failed=1
    if methods=$(root_auth_methods); then
        read -r method_socket method_safe <<< "$methods"
        if [[ $method_socket == yes ]]; then say 'PASS  Root account supports Unix socket authentication.'
        else say 'FAIL  Root account does not support Unix socket authentication.'; failed=1; fi
        if [[ $method_safe == yes ]]; then say 'PASS  Root password authentication disabled.'
        else say 'FAIL  Root account has a usable or unsupported authentication alternative.'; failed=1; fi
    else
        say 'FAIL  Could not validate structured MariaDB root authentication metadata.'
        failed=1
    fi
    unprivileged_root_probe || failed=1
    (( failed == 0 ))
}
validate_database() {
    local failed=0
    db_parameter 'version series' 'SELECT VERSION()' "$DB_SERIES" series || failed=1
    db_parameter 'bind address' 'SELECT @@bind_address' 127.0.0.1 || failed=1
    db_parameter 'port' 'SELECT @@port' 3306 || failed=1
    db_parameter 'character set' 'SELECT @@character_set_server' utf8mb4 || failed=1
    db_parameter 'collation' 'SELECT @@collation_server' utf8mb4_unicode_ci || failed=1
    db_parameter 'local_infile' "SELECT IF(@@local_infile, 'ON', 'OFF')" OFF || failed=1
    if db_parameter 'Unix socket' 'SELECT @@socket' 'an absolute path to an available Unix socket' socket; then
        validate_root_authentication || failed=1
    else
        say 'SKIP  MariaDB root authentication probes: no verified socket.'
        failed=1
    fi
    if [[ ${1-} == before-site ]]; then
        db_parameter 'non-system database count' \
            "SELECT COUNT(*) FROM information_schema.schemata WHERE schema_name NOT IN ('mysql','information_schema','performance_schema','sys')" \
            0 || failed=1
        if [[ $VERSION == 15 && -n $INSTALLED_MARIADB ]]; then
            warn 'This MariaDB series exceeds the historical 10.8 test threshold reported by Frappe v15.'
        fi
    fi
    (( failed == 0 ))
}
configure_database() {
    write_mariadb_config
    readable_by mysql "$DB_CONFIG"
    say 'PASS  MariaDB configuration is root-owned (0644) and readable by mysql.'
    host_cmd systemctl enable mariadb supervisor
    host_cmd systemctl restart mariadb supervisor
    validate_database before-site || die 'MariaDB runtime validation failed. No site was created.'
}
init_bench() {
    local tool_python=$APP_HOME/.local/share/uv/tools/frappe-bench/bin/python
    check_app_constraints || die 'Selected refs do not satisfy declared application constraints.'
    info 'Initializing Bench without separate per-app Python installs.'
    # Stock Bench init always calls get-app. Use its pinned setup methods,
    # creating env before moving any app into apps/ (env() otherwise installs Frappe).
    diagnostic_cmd 'Initialize Bench directories, environment and configuration' \
        provision_at "$APP_HOME" 5m "$tool_python" -I - "$BENCH_DIR" "$APP_PYTHON" <<'PY' ||
import sys
from bench.bench import Bench

bench = Bench(sys.argv[1])
bench.setup.dirs()
bench.setup.logging()
bench.setup.env(python=sys.argv[2])
bench.setup.config()
bench.setup.patches()
PY
        die 'Bench scaffolding failed.'
    SITE_DIR=$BENCH_DIR/sites/$SITE
    prepare_python_and_apps
    [[ -x $BENCH_DIR/env/bin/gunicorn ]] || die 'Gunicorn is missing from the Bench environment.'
    local chrome=''
    [[ $PDF != chromium ]] || chrome=$(pdf_executable)
    app_at "$BENCH_DIR" /usr/bin/python3 - "$SOCKET_FILE" "$WEB_WORKERS" "$BACK_WORKERS" "$SITE" "$chrome" <<'PY'
import json, pathlib, sys
socket, web, workers, site, chrome = sys.argv[1:]
p = pathlib.Path("sites/common_site_config.json")
c = json.loads(p.read_text())
c.update(redis_cache="redis://127.0.0.1:13000", redis_queue="redis://127.0.0.1:11000",
         redis_socketio="redis://127.0.0.1:11000", socketio_uds=socket,
         webserver_host="127.0.0.1", webserver_port=8000, gunicorn_workers=int(web),
         background_workers=int(workers), default_site=site,
         restart_supervisor_on_update=False, restart_systemd_on_update=False)
if chrome:
    c["chromium_path"] = chrome
t = p.with_suffix(".tmp")
t.write_text(json.dumps(c, indent=2) + "\n")
t.chmod(0o600)
t.replace(p)
PY
    pass 'Bench initialized with verified applications and consistent dependencies.'
}

supervisor_program() {
    local name=$1 cmd=$2 dir=$3 priority=$4 wait=$5 count=$6 mask=${7:-0077}
    cat <<CONF
[program:osduo-$name]
command=$cmd
directory=$dir
user=$APP_USER
environment=HOME="$APP_HOME",PATH="$APP_PATH",USER="$APP_USER",LANG="C.UTF-8"
umask=$mask
priority=$priority
numprocs=$count
process_name=%(program_name)s-%(process_num)02d
autostart=true
autorestart=true
startsecs=3
startretries=5
stopasgroup=true
killasgroup=true
stopwaitsecs=$wait
redirect_stderr=true
stdout_logfile=/var/log/osduo-frappe/$name-%(process_num)02d.log
stdout_logfile_maxbytes=10MB
stdout_logfile_backups=2

CONF
}
redis_ready() {
    [[ $(timeout 4s redis-cli -h 127.0.0.1 -p "$1" ping 2>/dev/null) == PONG ]]
}
retry() {
    local count=$1 delay=$2; shift 2
    local i
    for ((i=1; i<=count; i++)); do
        if "$@"; then return 0; fi
        (( i == count )) || sleep "$delay"
    done
    return 1
}
supervisor_ready() {
    local pid
    pid=$(timeout --kill-after=1s 2s supervisorctl pid 2>/dev/null) || return 1
    [[ $pid =~ ^[1-9][0-9]*$ ]]
}
start_redis() {
    write_redis_supervisor_config /etc/supervisor/conf.d/osduo-redis.conf
    retry 15 1 supervisor_ready || die 'Supervisor control endpoint is not ready; inspect the Supervisor service before Redis setup.'
    host_cmd supervisorctl update
    if ! retry 30 1 redis_ready 13000 || ! retry 30 1 redis_ready 11000; then
        die 'Bench Redis is not ready.'
    fi
}
write_redis_supervisor_config() {
    local rendered
    rendered=$(render_redis_services) || return 1
    root_config 0640 "$1" <<< "$rendered"
}
render_redis_services() {
    local kind port
    for kind in cache queue; do
        if [[ $kind == cache ]]; then port=13000; else port=11000; fi
        app_at "$BENCH_DIR" mkdir -m 0700 -- "config/redis-$kind" || return 1
        # shellcheck disable=SC2016
        app_at "$BENCH_DIR" bash -c 'cat > "config/redis-$1.conf" && chmod 0600 "config/redis-$1.conf"' bash "$kind" <<CONF || return 1
bind 127.0.0.1
protected-mode yes
port $port
daemonize no
dir $BENCH_DIR/config/redis-$kind
save ""
appendonly $([[ $kind == queue ]] && echo yes || echo no)
maxmemory-policy $([[ $kind == cache ]] && echo allkeys-lru || echo noeviction)
maxmemory $([[ $kind == cache ]] && echo 192mb || echo 0)
CONF
        app_at "$BENCH_DIR" test -r "config/redis-$kind.conf" || return 1
        supervisor_program "redis-$kind" "/usr/bin/redis-server $BENCH_DIR/config/redis-$kind.conf" \
            "$BENCH_DIR" 10 30 1
    done
    printf '[group:%s-redis]\npriority=10\nprograms=osduo-redis-cache,osduo-redis-queue\n' "$BENCH_NAME"
}

create_database() {
    local proposed
    DB_NAME=osduosite$(openssl rand -hex 9)
    proposed=osduoprov$(openssl rand -hex 9)
    DB_ADMIN_PASSWORD=$(openssl rand -hex 32)
    SITE_DB_PASSWORD=$(openssl rand -hex 32)
    [[ $(db_root -e "SELECT (SELECT COUNT(*) FROM information_schema.schemata WHERE schema_name='$DB_NAME')+(SELECT COUNT(*) FROM mysql.user WHERE User IN ('$DB_NAME','$proposed'))") == 0 ]] ||
        die 'Database identity collision; refusing to overwrite.'
    DB_ADMIN=$proposed
    if ! diagnostic_cmd 'Create temporary MariaDB administrator' db_root <<SQL
CREATE USER '$DB_ADMIN'@'localhost' IDENTIFIED BY '$DB_ADMIN_PASSWORD';
GRANT CREATE USER ON *.* TO '$DB_ADMIN'@'localhost';
GRANT ALL PRIVILEGES ON \`$DB_NAME\`.* TO '$DB_ADMIN'@'localhost' WITH GRANT OPTION;
SQL
    then
        die 'Could not create temporary MariaDB administrator.'
    fi
    printf '[client]\nuser=%s\npassword=%s\nprotocol=socket\nsocket=%s\n' "$DB_ADMIN" "$DB_ADMIN_PASSWORD" "$DB_SOCKET" > "$TMP/maria.cnf"
    unset DB_ADMIN_PASSWORD
    if ! diagnostic_cmd 'Provision scoped site database' timeout --kill-after=2s 20s /usr/bin/env -i LC_ALL=C \
        /usr/bin/mariadb --defaults-file="$TMP/maria.cnf" --skip-reconnect --batch <<SQL
CREATE DATABASE \`$DB_NAME\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER '$DB_NAME'@'localhost' IDENTIFIED BY '$SITE_DB_PASSWORD';
GRANT ALL PRIVILEGES ON \`$DB_NAME\`.* TO '$DB_NAME'@'localhost';
SQL
    then
        rm -f -- "$TMP/maria.cnf"
        die 'Temporary MariaDB administrator could not provision the new site database.'
    fi
    rm -- "$TMP/maria.cnf"
    drop_db_admin || die 'Could not verify removal of the temporary database administrator.'
    [[ $(db_root -e "SELECT COUNT(*) FROM mysql.global_priv WHERE User='$DB_NAME'" 2>/dev/null) == 1 &&
       $(db_root -e "SELECT COUNT(*) FROM mysql.global_priv WHERE User='$DB_NAME' AND Host='localhost'" 2>/dev/null) == 1 ]] ||
        die 'Site database account is not scoped exclusively to localhost.'
    say 'PASS  Temporary database administrator removed and verified.'
}
guarded_python_header() {
    cat <<'PY'
import os, re, sys, traceback
os.umask(0o077)

# Do not retain arbitrary output, trace source, exception messages, or locals.
# Use a separate non-inheritable descriptor for deliberately selected diagnostics.
report = os.fdopen(os.dup(1), "w", encoding="ascii", errors="backslashreplace", buffering=1)
with open(os.devnull, "wb") as sink:
    os.dup2(sink.fileno(), 1)
    os.dup2(sink.fileno(), 2)

class ContractError(Exception):
    pass

def require(ok, reason):
    if not ok:
        raise ContractError(reason)

def guarded(operation):
    try:
        operation()
    except BaseException as exc:
        print("OSDUO exception", type(exc).__name__, file=report)
        if type(exc) is ContractError:
            print("OSDUO reason", exc.args[0], file=report)
        for frame, line in traceback.walk_tb(exc.__traceback__):
            file = os.path.basename(frame.f_code.co_filename)
            if file == "<string>":
                file = "installer-bootstrap.py"
            name = frame.f_code.co_name
            if re.fullmatch(r"[A-Za-z0-9_.-]+", file) and re.fullmatch(r"[A-Za-z0-9_<>]+", name):
                print(f"OSDUO frame {file}:{line} {name}", file=report)
        if type(exc).__module__.startswith(("pymysql.", "MySQLdb.", "mariadb.")) and exc.args:
            if type(exc.args[0]) is int and 1000 <= exc.args[0] <= 9999:
                print("OSDUO database-code", exc.args[0], file=report)
        sys.exit(1)
PY
}
site_contract_program() {
    cat <<'PY'
def validate_site(site, db, socket, apps, administrator=None):
    import json, pathlib, stat
    import frappe
    from frappe.utils.scheduler import is_scheduler_disabled

    for path in (pathlib.Path("common_site_config.json"), pathlib.Path(site) / "site_config.json"):
        st = path.lstat()
        require(stat.S_ISREG(st.st_mode) and stat.S_IMODE(st.st_mode) == 0o600 and st.st_uid == os.getuid(),
                "unsafe_site_config_permissions")
    config = json.loads((pathlib.Path(site) / "site_config.json").read_text())
    require(config["db_name"] == db and config.get("db_user", db) == db and config["db_password"]
            and "admin_password" not in config and "root_password" not in config,
            "unexpected_site_database_config")
    require(config["db_type"] == "mariadb" and config["db_host"] == "localhost" and config["db_socket"] == socket,
            "unexpected_site_database_transport")
    frappe.init(site)
    try:
        frappe.connect()
        require(tuple(frappe.db.sql("SELECT DATABASE(), CURRENT_USER()")[0]) == (db, db + "@localhost"),
                "unexpected_site_database_identity")
        required = {"__Auth", "__global_search", "__UserSettings", "tabDocType", "tabUser",
                    "tabSingles", "tabRole", "tabScheduled Job Type"}
        require(required <= set(frappe.db.get_tables()), "incomplete_frappe_schema")
        require(frappe.db.get_value("User", "Administrator", "enabled") == 1, "administrator_missing_or_disabled")
        require(set(apps) == set(frappe.get_installed_apps()), "unexpected_installed_apps")
        if administrator is not None:
            from frappe.utils.password import check_password
            require(is_scheduler_disabled(verbose=False), "scheduler_enabled_during_bootstrap")
            require(check_password("Administrator", administrator) == "Administrator",
                    "administrator_password_verification_failed")
    finally:
        frappe.destroy()
PY
}
bootstrap_program() {
    guarded_python_header
    site_contract_program
    cat <<'PY'
def bootstrap():
    import inspect, tempfile
    import frappe
    import frappe.database
    from frappe.installer import _new_site

    site, db, major, temporary, socket = sys.argv[1:]
    password = sys.stdin.readline().rstrip("\n")
    administrator = sys.stdin.readline().rstrip("\n")
    require(re.fullmatch(r"[0-9a-f]{64}", password) and administrator, "missing_bootstrap_credentials")
    require(major in ("15", "16") and str(frappe.__version__).split(".")[0] == major,
            "unexpected_frappe_version")
    options = dict(db_name=db, site=site, db_password=password, admin_password=administrator,
                   db_type="mariadb", db_host="localhost", db_socket=socket, setup_db=False,
                   install_apps=[])
    if major == "16":
        options["db_user"] = db
    inspect.signature(_new_site).bind(**options)
    original = frappe.database.get_command
    signature = inspect.signature(original)
    require({"user", "password", "socket", "db_name", "dump"} <= signature.parameters.keys(),
            "unsupported_database_command_signature")
    require(not os.path.lexists(site), "site_directory_already_exists")

    # Both versions build a shell import command; keep --password out of it.
    # `--defaults-file` must be the first argv option, after the binary.
    with tempfile.NamedTemporaryFile(mode="w", dir=temporary, encoding="ascii") as client:
        client.write(f"[client]\nprotocol=socket\npassword={password}\n")
        client.flush()

        def with_client_file(*args, **kwargs):
            bound = signature.bind(*args, **kwargs)
            bound.apply_defaults()
            values = bound.arguments
            require(values["password"] == password and values["user"] == db and
                    values["socket"] == socket and values["db_name"] == db and not values["dump"],
                    "unexpected_bootstrap_database_client_arguments")
            values["password"] = None
            binary, cli, name = original(*bound.args, **bound.kwargs)
            require(binary and os.path.realpath(binary) == "/usr/bin/mariadb" and
                    not any(arg.startswith(("--password", "--defaults", "--no-defaults")) for arg in cli),
                    "unexpected_database_client_command")
            return "/usr/bin/mariadb", ["--defaults-file=" + client.name, *cli], name

        frappe.database.get_command = with_client_file
        try:
            frappe.init(site, new_site=True)
            _new_site(**options)
        finally:
            frappe.database.get_command = original
            frappe.destroy()
    validate_site(site, db, socket, ["frappe"], administrator)

guarded(bootstrap)
PY
}
bootstrap_site() {
    local script rc reason
    script=$(bootstrap_program)
    install -d -m 0700 -o "$APP_USER" -g "$APP_USER" "$TMP/bootstrap"
    # PIPESTATUS preserves a producer failure even when Python exits successfully.
    local -a status
    if printf '%s\n' "$SITE_DB_PASSWORD" "$ADMIN_PASSWORD" |
        provision_at "$BENCH_DIR/sites" 15m ../env/bin/python -c "$script" "$SITE" "$DB_NAME" "$VERSION" "$TMP/bootstrap" "$DB_SOCKET" \
        2>&1 | safe_diagnostics > "$TMP/bootstrap.diagnostic"; then
        status=("${PIPESTATUS[@]}")
    else
        status=("${PIPESTATUS[@]}")
    fi
    unset SITE_DB_PASSWORD ADMIN_PASSWORD
    rm -rf -- "$TMP/bootstrap"
    if (( status[0] || status[1] || status[2] )); then
        rc=${status[1]}
        (( rc != 0 )) || rc=${status[0]}
        (( rc != 0 )) || rc=${status[2]}
        printf 'Bootstrap failure at %s (input=%s bootstrap=%s diagnostic=%s)\n' "$STEP" "${status[@]}" >> "$LOG"
        if [[ -s $TMP/bootstrap.diagnostic ]]; then
            cat "$TMP/bootstrap.diagnostic" >> "$LOG"
        else
            printf '%s\n' 'No structured diagnostic returned (raw output not retained).' >> "$LOG"
        fi
        reason=$(awk '$1=="OSDUO" && $2=="exception" && !seen++ {print $3}' "$TMP/bootstrap.diagnostic")
        rm -f -- "$TMP/bootstrap.diagnostic"
        die "Frappe bootstrap failed (${reason:-subprocess or diagnostic failure}, exit $rc). See the restricted log."
    fi
    rm -f -- "$TMP/bootstrap.diagnostic"
    pass 'Frappe schema, installed app, Administrator login and inactive scheduler verified.'
}
site_check() {
    local script
    script=$(guarded_python_header; site_contract_program; printf '%s\n' \
        'guarded(lambda: validate_site(sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]))')
    diagnostic_cmd 'Frappe site validation' provision_at "$BENCH_DIR/sites" 2m \
        ../env/bin/python -c "$script" "$SITE" "$DB_NAME" "$DB_SOCKET" "$@" </dev/null
}

check_app_constraints() {
    local -a paths=("${APP_SOURCE[frappe]}" frappe)
    local app
    for app in "${ORDER[@]}"; do paths+=("${APP_SOURCE[$app]}" "$app"); done
    filtered_cmd app_constraint_diagnostics 'Validate selected application versions' provision_at "$APP_HOME" 2m \
        "$APP_HOME/.local/share/uv/tools/frappe-bench/bin/python" -I - \
        "$APP_PYTHON" "$VERSION" "${paths[@]}" <<'PY'
import ast, pathlib, subprocess, sys, tomllib
from packaging.specifiers import SpecifierSet
from packaging.version import InvalidVersion, Version

python = subprocess.check_output([sys.argv[1], "-I", "-S", "-c",
                                  "import platform; print(platform.python_version())"], text=True).strip()
versions, specs = {}, {}
for source, name in zip(sys.argv[3::2], sys.argv[4::2], strict=True):
    root = pathlib.Path(source)
    path = root / name
    meta = root / "pyproject.toml"
    data = tomllib.loads(meta.read_text()) if meta.is_file() else {}
    project = data.get("project", {})
    version = project.get("version")
    init = path / "__init__.py"
    if not version and init.is_file():
        for node in ast.parse(init.read_text()).body:
            if isinstance(node, ast.Assign) and any(isinstance(t, ast.Name) and t.id == "__version__"
                                                   for t in node.targets) and isinstance(node.value, ast.Constant):
                version = node.value.value
    versions[path.name] = version
    requires = project.get("requires-python")
    python_spec = SpecifierSet(requires) if requires else None
    try:
        version_label = str(Version(version)) if version else "unknown"
    except (InvalidVersion, TypeError):
        version_label = "unknown"
    python_label = f" python {python_spec}" if python_spec else ""
    print(f"OSDUO app {path.name} version {version_label}{python_label}")
    if name == "frappe" and (not version or str(Version(version).major) != sys.argv[2]):
        print("OSDUO reason unexpected_frappe_version", file=sys.stderr)
        sys.exit(1)
    if python_spec and not python_spec.contains(python):
        print("OSDUO reason python_version_mismatch", file=sys.stderr)
        sys.exit(1)
    specs[path.name] = data.get("tool", {}).get("bench", {}).get("frappe-dependencies", {})
for app, deps in specs.items():
    for dep, required in deps.items():
        name = dep.rsplit("/", 1)[-1].removesuffix(".git").replace("-", "_").lower()
        version = versions.get(name)
        spec = SpecifierSet(required)
        print(f"OSDUO app {app} requires {name} {spec}")
        if not version or not spec.contains(version, prereleases=True):
            print("OSDUO reason incompatible_application_version", file=sys.stderr)
            sys.exit(1)
PY
}
dependency_check() {
    filtered_cmd dependency_diagnostics 'Check Python dependencies' provision_at "$BENCH_DIR" 2m \
        "$RUNTIME/bin/uv" --offline pip check --python "$BENCH_DIR/env/bin/python" </dev/null
}
resolve_python_dependencies() {
    local app
    local -a editable=()
    for app in frappe "${ORDER[@]}"; do editable+=(-e "$BENCH_DIR/apps/$app"); done
    filtered_cmd dependency_diagnostics 'Resolve and install combined Python dependencies' \
        provision_at "$BENCH_DIR" 30m "$RUNTIME/bin/uv" pip install --link-mode=copy \
        --python "$BENCH_DIR/env/bin/python" "${editable[@]}" </dev/null
}
register_bench_apps() {
    # Bench's sync() registers apps without resolving Python or reloading services.
    # Keep the verified dependency order and Git metadata in its standard state files.
    diagnostic_cmd 'Register prepared applications in Bench' provision_at "$BENCH_DIR" 2m \
        "$APP_HOME/.local/share/uv/tools/frappe-bench/bin/python" -I - "$@" <<'PY'
import json, pathlib, subprocess, sys
from bench.bench import Bench

bench = Bench(".")
names = sys.argv[1:]
bench.apps.sync()
if set(bench.apps) != set(names):
    raise ValueError("Unexpected Bench application registry")
state_path = pathlib.Path(bench.apps.states_path)
states = json.loads(state_path.read_text())
for index, name in enumerate(names, start=1):
    def git(*args):
        return subprocess.check_output(["git", *args], cwd=pathlib.Path("apps") / name, text=True).strip()

    states[name].update(idx=index, is_repo=True,
                        resolution={"commit_hash": git("rev-parse", "HEAD"),
                                    "branch": git("rev-parse", "--abbrev-ref", "HEAD")})
pathlib.Path(bench.apps_txt).write_text("\n".join(names) + "\n")
state_path.write_text(json.dumps(states, indent=4))
PY
}
dependency_inventory() {
    # Read the installed metadata without executing the app-owned interpreter,
    # package imports, .pth files, or any application code.
    provision_at "$BENCH_DIR" 2m /usr/bin/python3 -I -S - "$INSTALLED_PYTHON" "$@" <<'PY'
import importlib.metadata as metadata
import json, pathlib, re, sys, tomllib
from urllib.parse import unquote, urlsplit

def checked(pattern, value):
    if not isinstance(value, str) or not re.fullmatch(pattern, value):
        raise ValueError("Invalid inventory metadata")
    return value

def canonical(name):
    return re.sub(r"[-_.]+", "-", name).lower()

python, mode, release, uv, bench, *args = sys.argv[1:]
checked(r"3\.[0-9]+\.[0-9]+", python)
root = pathlib.Path.cwd()
site_packages = root / "env/lib" / f"python{python.rsplit('.', 1)[0]}" / "site-packages"
packages, editable_locations = {}, {}

for dist in metadata.distributions(path=[str(site_packages)]):
    name = canonical(checked(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,127}", dist.metadata["Name"]))
    if name in packages:
        raise ValueError("Duplicate installed distribution")
    row = {"name": name, "version": checked(r"[0-9][0-9A-Za-z.!+_-]{0,127}", dist.version)}
    raw = dist.read_text("direct_url.json")
    if raw:
        source = json.loads(raw)
        url = urlsplit(source["url"])
        if "vcs_info" in source:
            vcs = source["vcs_info"]
            row["source"] = "vcs"
            if vcs.get("vcs") == "git" and re.fullmatch(r"[0-9a-f]{40,64}", vcs.get("commit_id", "")):
                row["git_revision"] = vcs["commit_id"]
        elif url.scheme == "file":
            editable = source.get("dir_info", {}).get("editable") is True
            row["source"] = "local-editable" if editable else "local"
            if editable and not url.netloc:
                editable_locations[name] = pathlib.Path(unquote(url.path)).resolve()
        else:
            row["source"] = "direct"
    else:
        row["source"] = "index-or-wheel"
    packages[name] = row

def require_editable(name, expected):
    if editable_locations.get(canonical(name)) != expected.resolve():
        raise ValueError("Unexpected editable Python source")

apps = []
for name, revision, scope in zip(args[::3], args[1::3], args[2::3], strict=True):
    checked(r"[a-z][a-z0-9_]{0,62}", name)
    require_editable(name, root / "apps" / name)
    apps.append({"name": name, "version": packages[canonical(name)]["version"],
                 "revision": checked(r"[0-9a-f]{40}", revision),
                 "scope": checked(r"site|bench", scope)})
project = root / "apps/frappe/pyproject.toml"
if project.is_file():
    frappe = tomllib.loads(project.read_text())
    flow = frappe.get("tool", {}).get("uv", {}).get("sources", {}).get("frappe-flow")
    if isinstance(flow, dict) and "path" in flow and flow.get("editable") is True:
        require_editable("frappe-flow", project.parent / flow["path"])
if mode == "record":
    print(json.dumps({"schema": 1, "installer": release, "python": python,
                      "uv": checked(r"[0-9.]+", uv), "bench": checked(r"[0-9.]+", bench),
                      "applications": apps, "packages": sorted(packages.values(), key=lambda p: p["name"])},
                     indent=2, sort_keys=True))
PY
}
inventory_apps() {
    local mode=$1 uv=$2 bench=$3 app scope
    local -a args=()
    for app in frappe "${ORDER[@]}"; do
        scope=bench
        if [[ $app == frappe || ${ON_SITE[$app]} == yes ]]; then scope=site; fi
        args+=("$app" "${REV[$app]}" "$scope")
    done
    dependency_inventory "$mode" "$RELEASE" "$uv" "$bench" "${args[@]}"
}
validate_editable_sources() {
    diagnostic_cmd 'Verify installed editable sources' inventory_apps validate '' ''
}
write_dependency_record() {
    local uv bench record
    uv=$(provision_at "$BENCH_DIR" 30s "$RUNTIME/bin/uv" --version </dev/null) || return 1
    [[ $uv == "uv $UV_VERSION" || $uv == "uv $UV_VERSION "* ]] || return 1
    bench=$(provision_at "$BENCH_DIR" 30s "$APP_HOME/.local/bin/bench" --version </dev/null) || return 1
    [[ $bench == "$BENCH_VERSION" ]] || return 1
    record=$(inventory_apps record "$UV_VERSION" "$bench" 2>/dev/null) || return 1
    [[ -n $record ]] || return 1
    root_config 0600 "${LOG%/*}/python-dependencies.json" <<< "$record"
}
prepare_python_and_apps() {
    local app
    for app in frappe "${ORDER[@]}"; do
        info "Preparing $(app_name "$app") at ${REV[$app]:0:12} in Bench."
        app_at "$BENCH_DIR" mv -T -- "${APP_SOURCE[$app]}" "$BENCH_DIR/apps/$app" ||
            die "Could not move the verified checkout for $app into Bench."
    done
    app_at "$APP_HOME" rmdir "$IMPORTS" || die 'Could not close the application staging directory.'
    if [[ $VERSION == 16 ]]; then
        diagnostic_cmd 'Check MariaDB build prerequisites' provision_at "$BENCH_DIR" 1m \
            "$APP_HOME/.local/share/uv/tools/frappe-bench/bin/python" -I -c \
            'from bench.utils.system import check_pkg_config; check_pkg_config()' </dev/null ||
            die 'Bench MariaDB build prerequisites are unavailable.'
    fi
    resolve_python_dependencies || die 'Combined Python dependency resolution or installation failed. No site was created.'
    register_bench_apps frappe "${ORDER[@]}" || die 'Bench application registration failed.'
    for app in frappe "${ORDER[@]}"; do
        if app_at "$BENCH_DIR" test -f "apps/$app/package.json"; then
            diagnostic_cmd "Prepare JavaScript dependencies for $app" provision_at \
                "$BENCH_DIR/apps/$app" 30m yarn install --check-files </dev/null ||
                die "JavaScript dependency setup failed for $app."
        fi
        provision_at "$BENCH_DIR" 1m env/bin/python -I -c \
            'import importlib.util,sys; sys.exit(0 if importlib.util.find_spec(sys.argv[1]) else 1)' "$app" </dev/null ||
            die "Python package $app is not importable in Bench."
    done
    dependency_check || die 'Bench Python dependencies are inconsistent after preparation. No site was created.'
    validate_editable_sources || die 'A selected application or local Frappe Flow source was not installed as declared.'
    pass 'Combined Python dependencies, Bench registration and JavaScript preparation verified before site creation.'
}
install_apps() {
    local app expected
    local -a installed=(frappe)
    dependency_check || die 'Bench Python dependencies changed after preparation; site app installation was stopped.'
    validate_editable_sources || die 'Bench Python sources changed after preparation; site app installation was stopped.'
    if (( ${#ORDER[@]} )); then
        # The core-only bootstrap leaves a module-to-app map cached. Reopen
        # subsequent site commands with the newly registered Bench app set.
        info 'Refreshing the site cache before application installation hooks.'
        install_bench_command 'Invalidate module cache after Bench registration' --site "$SITE" clear-cache ||
            die 'Could not refresh the site cache after registering applications.'
    fi
    for app in "${ORDER[@]}"; do
        if [[ ${ON_SITE[$app]} == yes ]]; then
            info "Installing $(app_name "$app") on the site."
            install_bench_command "Install $app on site" --site "$SITE" install-app "$app" ||
                die "Site installation failed for $app."
            installed+=("$app")
            site_check "${installed[@]}" || die "The site does not report $app installed."
            pass "$(app_name "$app") installed on the site."
        else
            pass "$(app_name "$app") registered in Bench only."
        fi
    done
    install_bench_command 'Select default site' use "$SITE"
    info 'Compiling Frappe and application assets.'
    install_bench_command 'Compile assets' build --force || die 'Bench asset build failed.'
    info 'Migrating the site and checking the build output.'
    install_bench_command 'Migrate site' --site "$SITE" migrate || die 'Bench migration failed.'
    install_bench_command 'Clear site cache' --site "$SITE" clear-cache
    install_bench_command 'Clear website cache' --site "$SITE" clear-website-cache
    install_bench_command 'Enable scheduler' --site "$SITE" enable-scheduler
    EXPECTED_APPS=("${installed[@]}")
    site_check "${EXPECTED_APPS[@]}" || die 'Post-migration site or app validation failed.'
    expected=$(app_at "$BENCH_DIR" find sites/assets/frappe/dist -type f -name '*.css' -print -quit)
    [[ $expected == sites/assets/frappe/dist/* && $expected =~ ^sites/assets/[A-Za-z0-9_./-]+$ ]] ||
        die 'The asset build did not produce a Frappe CSS bundle.'
    ASSET_PATH=${expected#sites}
    pass 'Asset compilation and site migration verified.'
}

configure_site() {
    local canonical=$1
    diagnostic_cmd 'Apply site configuration' provision_at "$BENCH_DIR/sites" 2m ../env/bin/python - \
        "$SITE" "$TIMEZONE" "$DEVELOPER" "$canonical" "$PDF" <<'PY'
import sys
import frappe
from frappe.installer import update_site_config

site, zone, developer, canonical, engine = sys.argv[1:]
frappe.init(site)
try:
    for key, value in dict(developer_mode=int(developer), host_name=canonical, pause_scheduler=0).items():
        update_site_config(key, value, validate=False)
    frappe.connect()
    frappe.db.set_single_value("System Settings", "time_zone", zone)
    if engine == "chromium":
        frappe.db.set_single_value("Print Settings", "pdf_generator", "chrome")
    frappe.db.commit()
finally:
    frappe.destroy()
PY
}
configure_permissions() {
    # Only traverse parent paths and grant read on explicit static/upload trees.
    setfacl -m u:www-data:--x /home
    app_at "$BENCH_DIR" /usr/bin/python3 - "$APP_HOME" "$BENCH_DIR" "$SITE_DIR" <<'PY'
import os, pathlib, subprocess, sys

home, bench, site = map(pathlib.Path, sys.argv[1:])
assets = bench / "sites/assets"
apps = bench / "apps"
uploads = (site / "private/files", site / "public/files")

def acl(path, perms, default=False):
    if path.is_symlink():
        raise RuntimeError("Unexpected symlink in ACL path")
    subprocess.run(["setfacl", "-m", ("d:" if default else "") + "u:www-data:" + perms, "--", path],
                   check=True)

def tree(path, defaults=False):
    if not path.is_dir() or path.is_symlink():
        raise RuntimeError("Expected a real asset/upload directory")
    for directory, _, files in os.walk(path, followlinks=False):
        p = pathlib.Path(directory)
        acl(p, "r-x")
        if defaults:
            acl(p, "r-x", default=True)
        regular = [f for name in files if not (f := p / name).is_symlink() and f.is_file()]
        for start in range(0, len(regular), 128):
            subprocess.run(["setfacl", "-m", "u:www-data:r--", "--", *regular[start:start+128]], check=True)

for p in (home, bench, bench / "sites", apps, site, site / "private", site / "public"):
    acl(p, "--x")
tree(assets)
for item in assets.iterdir():
    if not item.is_symlink():
        continue
    real = item.resolve(strict=True)
    rel = real.relative_to(apps).parts if real.is_relative_to(apps) else ()
    if not ((len(rel) == 3 and rel[2] == "public" and item.name == rel[0]) or
            (rel[2:] in (("docs",), ("www", "docs")) and item.name == rel[0] + "_docs")):
        raise RuntimeError("Unexpected asset symlink outside an application public directory.")
    for parent in reversed(real.parents):
        if parent.is_relative_to(apps) and parent != apps:
            acl(parent, "--x")
    tree(real)
for path in uploads:
    tree(path, defaults=True)
PY
    app_at "$BENCH_DIR" chmod 0600 sites/common_site_config.json "$SITE_DIR/site_config.json"
    app_at "$BENCH_DIR" chmod 0700 "$SITE_DIR/private/backups"
    readable_by www-data "$BENCH_DIR/sites$ASSET_PATH"
    if ! protected_file "$SITE_DIR/site_config.json" || ! protected_file "$BENCH_DIR/sites/common_site_config.json"; then
        die 'Site configuration is not protected from Nginx.'
    fi
}
write_realtime_launcher() {
    root_config 0644 "$1" <<'PY'
import errno, os, socket, stat, sys

sock, node, entry = sys.argv[1:]
if os.path.lexists(sock):
    if not stat.S_ISSOCK(os.lstat(sock).st_mode):
        raise RuntimeError("Unexpected realtime socket file type")
    with socket.socket(socket.AF_UNIX) as probe:
        try:
            probe.connect(sock)
        except OSError as exc:
            if exc.errno != errno.ECONNREFUSED:
                raise
        else:
            raise RuntimeError("Realtime socket already listening")
    os.unlink(sock)
os.execv(node, [node, entry])
PY
}
write_app_supervisor_config() {
    local supervisor_conf=$1
    local cli=$APP_HOME/.local/bin/bench
    {
        supervisor_program web "$BENCH_DIR/env/bin/gunicorn -b 127.0.0.1:8000 -w $WEB_WORKERS -t 120 --graceful-timeout 30 --max-requests 2500 --max-requests-jitter 250 --preload frappe.app:application" \
            "$BENCH_DIR/sites" 20 45 1
        supervisor_program socketio "/usr/bin/python3 $RUNTIME/socketio.py $SOCKET_FILE $RUNTIME/bin/node $BENCH_DIR/apps/frappe/socketio.js" \
            "$BENCH_DIR" 30 30 1 0007
        supervisor_program schedule "$cli schedule" "$BENCH_DIR" 40 30 "$SCHEDULER_PROCESSES"
        supervisor_program worker-short "$cli worker --queue short,default" "$BENCH_DIR" 40 360 "$BACK_WORKERS"
        supervisor_program worker-long "$cli worker --queue long,default,short" "$BENCH_DIR" 40 1560 "$BACK_WORKERS"
        printf '[group:%s-web]\npriority=20\nprograms=osduo-web,osduo-socketio\n\n' "$BENCH_NAME"
        printf '[group:%s-workers]\npriority=40\nprograms=osduo-schedule,osduo-worker-short,osduo-worker-long\n' "$BENCH_NAME"
    } | root_config 0640 "$supervisor_conf"
}
start_application_services() {
    configure_pdf_browser
    install -d -m 0755 -o root -g root /var/lib/osduo-frappe
    install -d -m 2750 -o "$APP_USER" -g www-data /var/lib/osduo-frappe/realtime
    runuser -u www-data -- stat /var/lib/osduo-frappe/realtime/. >/dev/null ||
        die 'Nginx service account cannot traverse the realtime socket directory.'
    write_realtime_launcher "$RUNTIME/socketio.py"
    readable_by "$APP_USER" "$RUNTIME/socketio.py"
    write_app_supervisor_config /etc/supervisor/conf.d/osduo-app.conf
    host_cmd supervisorctl update
}
enable_supervisor_mode() {
    retry 20 2 validate_supervisor || die 'Supervisor application groups were not ready.'
    install_bench_command 'Set production-style Supervisor mode' \
        set-config -g -p restart_supervisor_on_update True
    host_cmd supervisorctl restart "$BENCH_NAME-web:*" "$BENCH_NAME-workers:*"
}
find_ssh() {
    local raw socket status
    raw=$(ss -H -lntp | awk '/"sshd(-session|-auth)?"/ {print $4}' | awk -F: '{print $NF}')
    if systemctl is-active --quiet ssh.socket; then
        socket=$(systemctl show -p Listen --value ssh.socket | grep -oE ':[0-9]+ \(Stream\)' | tr -cd '0-9\n' || :)
        raw+=$'\n'$socket
    fi
    if [[ -n ${SSH_CONNECTION-} ]]; then
        read -r SSH_CLIENT_ADDR _ _ status _ <<< "$SSH_CONNECTION"
        if [[ $status =~ ^[0-9]{1,5}$ ]]; then raw+=$'\n'$status; fi
    fi
    SSH_PORTS=$(awk '/^[0-9]+$/ && $1>0 && $1<=65535' <<< "$raw" | sort -un)
}
check_new_firewall_listeners() {
    local endpoints port endpoint
    endpoints=$(ss -H -lnt | awk '$4 !~ /^127\./ && $4 !~ /^\[::1\]:/ {print $4}')
    while IFS= read -r endpoint; do
        port=${endpoint##*:}
        [[ -n $port ]] || continue
        if ! grep -Fxq -- "$port" <<< "$SSH_PORTS"; then
            die "Another non-loopback TCP service is listening on $port. Review administrative access and activate UFW from a console before using installer-managed UFW."
        fi
    done <<< "$endpoints"
    endpoints=$(ss -H -lnu | awk '$4 !~ /^127\./ && $4 !~ /^\[::1\]:/ {print $4}')
    while IFS= read -r endpoint; do
        port=${endpoint##*:}
        case $port in
            ''|68|546) ;; # DHCP client listeners are handled by UFW's built-in rules.
            *) die "A non-loopback UDP service is listening on $port. Review administrative access (including VPNs) before enabling UFW." ;;
        esac
    done <<< "$endpoints"
}
fail2ban_readiness() {
    # Only structured state and fixed diagnostic descriptions reach the log.
    # Client/status/journal output can contain administrator addresses and paths.
    host_cmd /usr/bin/python3 -I - "$1" "$FAIL2BAN_POLL_SECONDS" <<'PY'
import re
import subprocess
import sys
import time

budget, interval = map(float, sys.argv[1:])
started = time.monotonic()
deadline = started + budget

def run(end, *args):
    remaining = end - time.monotonic()
    if remaining <= 0:
        return None, "", "deadline reached"
    try:
        result = subprocess.run(args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, timeout=min(3, remaining),
                                text=True, errors="replace")
    except subprocess.TimeoutExpired:
        return None, "", "command timed out"
    except OSError:
        return None, "", "command could not be run"
    return result.returncode, result.stdout, f"exit {result.returncode}"

def detail(output, result):
    text = output.lower()
    if "permission denied" in text:
        return f"permission denied ({result})"
    if "failed to access socket" in text or "connection refused" in text or "no such file or directory" in text:
        return f"control endpoint unavailable ({result})"
    if "does not exist" in text or "unknown jail" in text:
        return f"SSH jail not available ({result})"
    return result

attempts = 0
phase = "service not active"
service = ping = jail = "not attempted"
observed = {"ping": [], "sshd status": []}

def remember(kind, value):
    values = observed[kind]
    if value not in values:
        values.append(value)

while time.monotonic() < deadline:
    attempts += 1
    rc, _, service = run(deadline, "systemctl", "is-active", "--quiet", "fail2ban")
    if rc == 0:
        rc, text, ping = run(deadline, "fail2ban-client", "ping")
        if rc == 0 and text.strip() == "Server replied: pong":
            ping = "pong"
            remember("ping", ping)
            rc, text, jail = run(deadline, "fail2ban-client", "status", "sshd")
            if rc == 0 and "Status for the jail: sshd" in text.splitlines():
                finished = time.monotonic()
                if finished <= deadline:
                    print(f"Fail2ban readiness: ready; attempts={attempts}; elapsed={finished-started:.2f}s")
                    sys.exit(0)
                phase = "deadline elapsed during SSH jail probe"
                jail = "response received too late"
                break
            phase = "SSH jail did not initialize"
            jail = detail(text, jail) if rc != 0 else "unexpected jail status response"
            remember("sshd status", jail)
        else:
            phase = "control endpoint did not return pong"
            ping = detail(text, ping) if rc != 0 else "unexpected ping response"
            remember("ping", ping)
    else:
        phase = "service not active"
    remaining = deadline - time.monotonic()
    if remaining > 0:
        time.sleep(min(interval, remaining))

elapsed = time.monotonic() - started
# One separate, shared budget for the failure snapshot, never for readiness.
snapshot_deadline = time.monotonic() + 5
rc, text, outcome = run(snapshot_deadline, "systemctl", "show", "fail2ban",
                        "-p", "ActiveState", "-p", "SubState", "-p", "Result", "-p", "ExecMainStatus")
allowed = {
    "ActiveState": r"active|reloading|inactive|failed|activating|deactivating|maintenance|refreshing",
    "SubState": r"dead|start-pre|start|start-post|running|exited|reload|stop|stop-sigterm|stop-sigkill|stop-post|failed|auto-restart|auto-restart-queued",
    "Result": r"success|resources|protocol|timeout|exit-code|signal|core-dump|watchdog|start-limit-hit|oom-kill|exec-condition",
    "ExecMainStatus": r"[0-9]{1,3}",
}
state = {}
if rc == 0:
    for line in text.splitlines():
        key, sep, value = line.partition("=")
        if sep and key in allowed and re.fullmatch(allowed[key], value):
            state[key] = value
if state.get("ActiveState") == "failed":
    phase = "service failed"
print(f"Fail2ban readiness: {phase}; attempts={attempts}; elapsed={elapsed:.2f}s")
print(f"Fail2ban probes: last service={service}; last ping={ping}; last sshd status={jail}")
for kind, values in observed.items():
    if values:
        print(f"Fail2ban {kind} outcomes: {'; '.join(values[-8:])}")
print("Fail2ban service status:", " ".join(f"{k}={v}" for k, v in state.items()) or f"unavailable ({outcome})")
rc, text, outcome = run(snapshot_deadline, "journalctl", "--unit=fail2ban.service", "--lines=25",
                        "--no-pager", "--output=cat")
print("Fail2ban recent journal (classified; raw text omitted):")
events = {
    "server ready": "server reported ready",
    "jail 'sshd' started": "SSH jail started",
    "failed to start": "startup failure reported",
    "failed to access socket": "control endpoint unavailable",
    "failed during configuration": "configuration failure reported",
    "main process exited": "main process exited",
    "start request repeated too quickly": "service restart limit reached",
}
seen = []
if rc == 0:
    for line in text.splitlines():
        lower = line.lower()
        event = next((label for pattern, label in events.items() if pattern in lower), None)
        if event is None and re.search(r"\b(?:error|critical|failed)\b", lower):
            event = "error reported (inspect local journal)"
        if event is not None:
            seen.append(event)
    for event in seen[-8:]:
        print(f"  {event}")
    if not seen:
        print("  no recognized readiness entries")
else:
    print(f"  unavailable ({outcome})")
sys.exit(1)
PY
}
configure_firewall() {
    local state added port
    find_ssh
    if [[ $FIREWALL == y ]]; then
        state=$(ufw status)
        if [[ $state == 'Status: inactive'* ]]; then
            added=$(ufw show added)
            if grep -q '^ufw ' <<< "$added"; then
                die 'Inactive UFW already has rules. Have an administrator review and activate them from a console before installing with UFW enabled.'
            fi
            check_new_firewall_listeners
            if [[ -z $SSH_PORTS ]]; then
                warn 'No SSH listener detected; UFW will be enabled for a console-managed host.'
            else
                for port in $SSH_PORTS; do host_cmd ufw allow "$port/tcp" comment 'Existing SSH listener'; done
            fi
            host_cmd ufw allow 80/tcp comment 'Frappe HTTP'
            [[ $TLS != 2 ]] || host_cmd ufw allow 443/tcp comment 'Frappe HTTPS'
            host_cmd ufw --force enable
        elif [[ $state == 'Status: active'* ]]; then
            info 'Existing active UFW: preserving all SSH rules and policies.'
            host_cmd ufw allow 80/tcp comment 'Frappe HTTP'
            [[ $TLS != 2 ]] || host_cmd ufw allow 443/tcp comment 'Frappe HTTPS'
            warn 'Review existing firewall rule order and verify SSH/web reachability from another session.'
        else die 'Could not determine UFW state.'; fi
        validate_firewall || die 'UFW did not report active after configuration.'
        pass 'UFW is active; web rules configured.'
    else skip 'UFW was not selected.'; fi
    if [[ $BAN == y ]]; then
        install -d -m 0755 /etc/fail2ban/jail.d
        local comma_ports
        comma_ports=$(paste -sd, <<< "$SSH_PORTS")
        if [[ -z $comma_ports ]]; then
            skip 'Fail2ban SSH jail: no SSH listener was found.'
        else
            {
                cat <<CONF
[sshd]
enabled = true
backend = systemd
port = $comma_ports
banaction = nftables-multiport
maxretry = 6
CONF
                if [[ $SSH_CLIENT_ADDR =~ ^[a-fA-F0-9:.]+$ ]]; then
                    printf 'ignoreip = 127.0.0.1/8 ::1 %s\n' "$SSH_CLIENT_ADDR"
                fi
            } | root_config 0640 /etc/fail2ban/jail.d/osduo-sshd.local
            if [[ $SSH_CLIENT_ADDR =~ ^[a-fA-F0-9:.]+$ ]]; then
                warn 'Current administrative SSH client IP excluded from the Fail2ban jail; review this exemption.'
            fi
            diagnostic_cmd 'Validate Fail2ban configuration' fail2ban-client -t ||
                die 'Fail2ban configuration is invalid; inspect the restricted log. The service was not activated.'
            host_cmd systemctl enable fail2ban || die 'Could not enable Fail2ban; inspect the restricted log.'
            host_cmd systemctl restart fail2ban || die 'Could not restart Fail2ban; inspect the restricted log and the Fail2ban service status.'
            info 'Waiting for the Fail2ban control endpoint and SSH jail.'
            fail2ban_readiness "$FAIL2BAN_READY_SECONDS" ||
                die "Fail2ban did not become ready within ${FAIL2BAN_READY_SECONDS}s. Review service, client and SSH jail diagnostics in the restricted log; Nginx was not configured."
            pass 'Fail2ban SSH jail is active.'
        fi
    else skip 'Fail2ban was not selected.'; fi
}

nginx_headers() {
    cat <<'NGINX'
    add_header X-Content-Type-Options nosniff always;
    add_header Referrer-Policy strict-origin-when-cross-origin always;
    add_header X-Frame-Options SAMEORIGIN always;
NGINX
}
render_proxy_headers() {
    cat <<'NGINX'
        proxy_set_header Host $host;
        proxy_set_header X-Frappe-Site-Name $server_name;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $remote_addr;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header X-Forwarded-Host $host;
        proxy_set_header X-Forwarded-Port $server_port;
        proxy_set_header X-Forwarded-Scheme $scheme;
        proxy_set_header X-Forwarded-SSL "";
        proxy_set_header X-Forwarded-Protocol "";
        proxy_set_header X-Forwarded-Prefix "";
        proxy_set_header Forwarded "";
        proxy_set_header SCRIPT_NAME "";
        proxy_set_header PATH_INFO "";
        proxy_set_header REMOTE_ADDR "";
        proxy_set_header X-Frappe-Socket-Secret "";
NGINX
}
nginx_listen() {
    local port=$1 flags=$2
    printf '    listen %s%s;\n' "$port" "${flags:+ $flags}"
    if [[ -s /proc/net/if_inet6 ]]; then printf '    listen [::]:%s%s;\n' "$port" "${flags:+ $flags}"; fi
}
render_nginx() {
    local scheme=$1 escaped=${SITE//./\\.}
    cat <<NGINX
map \$http_upgrade \$osduo_upgrade {
    default upgrade;
    "" close;
}
map \$http_origin \$osduo_explicit_origin {
    default 0;
    "$scheme://$SITE" 1;
}
map "\$http_origin|\$http_sec_fetch_site|\$arg_transport|\$http_upgrade" \$osduo_same_origin_polling {
    default 0;
    "|same-origin|polling|" 1;
}
map \$http_referer \$osduo_valid_referer {
    default 0;
    ~^$scheme://$escaped/ 1;
}
map "\$osduo_explicit_origin:\$osduo_same_origin_polling:\$osduo_valid_referer" \$osduo_socket_origin {
    default "";
    ~^1: "$scheme://$SITE";
    "0:1:1" "$scheme://$SITE";
}
map \$uri \$osduo_attachment {
    default "";
    ~*\\.(svgz?|x?html?|xht|shtm[l]?|mhtml?|xml|xsl[t]?|swf|m?js)\$ attachment;
}
upstream osduo_frappe_app { server 127.0.0.1:8000; }
upstream osduo_frappe_socket { server unix:$SOCKET_FILE; }
server {
NGINX
    nginx_listen 80 default_server
    printf '    server_name _;\n    return 444;\n}\n'
    if [[ $scheme == https ]]; then
        printf 'server {\n'
        nginx_listen 443 'ssl default_server'
        printf '    ssl_reject_handshake on;\n    return 444;\n}\nserver {\n'
        nginx_listen 80 ''
        cat <<NGINX
    server_name $SITE;
    location ^~ /.well-known/acme-challenge/ { root /var/lib/osduo-frappe/acme; try_files \$uri =404; }
    location / { return 301 https://$SITE\$request_uri; }
}
server {
NGINX
        nginx_listen 443 ssl
        cat <<NGINX
    ssl_certificate /etc/letsencrypt/live/$SITE/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/$SITE/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
NGINX
    else
        printf 'server {\n'
        nginx_listen 80 ''
        if [[ $TLS == 2 ]]; then
            printf '    allow 127.0.0.1;\n    allow ::1;\n    deny all;\n'
        fi
        # shellcheck disable=SC2016
        printf '    location ^~ /.well-known/acme-challenge/ { allow all; root /var/lib/osduo-frappe/acme; try_files $uri =404; }\n'
    fi
    cat <<NGINX
    server_name $SITE;
    access_log /var/log/nginx/osduo-frappe-access.log main;
    client_max_body_size 50m;
    server_tokens off;
    if (\$host != $SITE) { return 444; }
NGINX
    nginx_headers
    cat <<NGINX
    location ^~ /assets/ {
        root $BENCH_DIR/sites;
        autoindex off;
        try_files \$uri =404;
    }
    location ^~ /files/ {
        alias $SITE_DIR/public/files/;
        autoindex off;
        disable_symlinks on from=$SITE_DIR/public/files;
        add_header Content-Disposition \$osduo_attachment;
NGINX
    nginx_headers
    cat <<NGINX
    }
    location ^~ /protected/private/files/ {
        internal;
        alias $SITE_DIR/private/files/;
        disable_symlinks on from=$SITE_DIR/private/files;
    }
    location /protected/ { return 404; }
    location ^~ /backups/ { return 404; }
    location /socket.io {
        if (\$osduo_socket_origin = "") { return 403; }
        proxy_http_version 1.1;
        proxy_read_timeout 120s;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$osduo_upgrade;
        proxy_set_header Origin \$osduo_socket_origin;
NGINX
    render_proxy_headers
    printf '        proxy_pass http://osduo_frappe_socket;\n    }\n    location / {\n'
    render_proxy_headers
    cat <<'NGINX'
        proxy_set_header X-Use-X-Accel-Redirect True;
        proxy_read_timeout 120s;
        proxy_pass http://osduo_frappe_app;
    }
}
NGINX
}
write_nginx_site_config() { render_nginx "$1" | root_config 0644 "$2"; }
write_nginx_log_config() {
    root_config 0644 "$1" <<'NGINX'
log_format main '$remote_addr [$time_local] "$request_method $uri $server_protocol" '
                '$status $body_bytes_sent';
NGINX
}
activate_nginx() {
    local scheme=$1 nginx_conf=/etc/nginx/conf.d/10-osduo-frappe.conf
    local old=$TMP/nginx.last
    [[ ! -f $nginx_conf ]] || cp -- "$nginx_conf" "$old"
    write_nginx_site_config "$scheme" "$nginx_conf"
    if ! host_cmd nginx -t || ! host_cmd systemctl enable --now nginx || ! host_cmd systemctl reload nginx; then
        if [[ -f $old ]]; then
            root_config 0644 "$nginx_conf" < "$old"
            if ! host_cmd nginx -t || ! host_cmd systemctl reload nginx; then
                warn 'Could not re-activate the previous Nginx configuration.'
            fi
        else
            rm -- "$nginx_conf"
        fi
        die "Could not activate the $scheme Nginx configuration; inspect the restricted log."
    fi
    rm -f -- "$old"
}
start_nginx() {
    local acme=/var/lib/osduo-frappe/acme
    install -d -m 0755 -o root -g root "$acme"
    if [[ $TLS == 2 ]]; then
        install -d -m 0755 -o root -g root "$acme/.well-known" "$acme/.well-known/acme-challenge"
        runuser -u www-data -- stat "$acme/.well-known/acme-challenge/." >/dev/null ||
            die 'Nginx service account cannot traverse the ACME challenge directory.'
    fi
    write_nginx_log_config /etc/nginx/conf.d/00-osduo-log-format.conf
    local default=/etc/nginx/sites-enabled/default
    if [[ -L $default && $(readlink -f "$default") == /etc/nginx/sites-available/default ]]; then
        unlink "$default"
    elif [[ -e $default || -L $default ]]; then
        die 'Unexpected Nginx default site; not removing it.'
    fi
    activate_nginx http
}
validate_dns() {
    local resolver rr ans
    for resolver in 1.1.1.1 8.8.8.8; do
        for rr in A AAAA; do
            ans=$(dig @"$resolver" "$SITE." "$rr" +time=4 +tries=2 +noall +comments +answer) || return 1
            [[ $ans == *'status: NOERROR,'* ]] || return 1
            /usr/bin/python3 -c '
import ipaddress as ip, json, subprocess, sys
rr, expected = sys.argv[1:]
records = {ip.ip_address(p[4]) for row in sys.stdin if len(p := row.split()) == 5 and p[3] == rr}
if rr == "A":
    addr = ip.IPv4Address(expected)
    if not (addr.is_global and not addr.is_multicast and records == {addr}):
        sys.exit(1)
else:
    local = {ip.IPv6Address(a["local"]) for link in json.loads(subprocess.check_output(["ip", "-j", "-6", "addr", "show"]))
             for a in link["addr_info"] if a["family"] == "inet6" and a["scope"] == "global"}
    if not (all(a.is_global and not a.is_multicast for a in records) and records <= local):
        sys.exit(1)
' "$rr" "$PUBLIC_IP" <<< "$ans" >/dev/null 2>&1 || return 1
        done
    done
}
local_get() {
    local proto=$1 uri=$2 port=80; shift 2
    [[ $proto != https ]] || port=443
    curl -q --noproxy '*' --silent --show-error --connect-timeout 4 --max-time 12 \
        --resolve "$SITE:$port:127.0.0.1" "$@" "$proto://$SITE$uri"
}
api_ping() {
    local_get "$1" /api/method/ping --fail 2>/dev/null | jq -e '.message == "pong"' >/dev/null 2>&1
}
provision_https() {
    validate_dns || die 'Public DNS did not verify: both resolvers must return the expected public A, and any AAAA must be locally assigned. No DNS changes were made.'
    host_cmd timeout --kill-after=10s 10m certbot certonly --webroot --webroot-path /var/lib/osduo-frappe/acme --cert-name "$SITE" \
        --domain "$SITE" --email "$EMAIL" --non-interactive --agree-tos </dev/null ||
        die 'Certificate issuance failed. The installer has not enabled HTTPS; check public TCP 80, DNS and Certbot logs.'
    [[ -s /etc/letsencrypt/live/$SITE/fullchain.pem && -s /etc/letsencrypt/live/$SITE/privkey.pem ]] ||
        die 'Certbot did not produce the expected certificate files.'
    activate_nginx https
    retry 10 2 api_ping https || die 'Nginx did not serve a trusted HTTPS API response.'
    configure_site "https://$SITE" || die 'Could not set the canonical HTTPS site URL.'
    install_bench_command 'Refresh cache after TLS configuration' --site "$SITE" clear-cache
    host_cmd supervisorctl restart "$BENCH_NAME-web:*"
    retry 10 2 api_ping https || die 'HTTPS did not recover after applying the canonical URL.'
    install -d -m 0755 -o root -g root /etc/letsencrypt/renewal-hooks/deploy
    root_config 0755 /etc/letsencrypt/renewal-hooks/deploy/osduo-nginx <<'SH'
#!/bin/sh
/usr/sbin/nginx -t && /usr/bin/systemctl reload nginx
SH
    host_cmd systemctl enable --now certbot.timer
    host_cmd timeout --kill-after=10s 10m certbot renew --cert-name "$SITE" --dry-run --non-interactive </dev/null ||
        die 'HTTPS is serving but the renewal dry-run failed. Do not treat provisioning as complete.'
    say 'PASS  Certificate issuance, trusted local TLS and renewal dry-run.'
}

check() {
    local title=$1; shift
    if "$@"; then say "PASS  $title"; else
        FAILURES=$((FAILURES+1))
        say "FAIL  $title"
    fi
}
validate_versions() {
    local python node yarn uv bench_version
    python=$(app_at "$BENCH_DIR" env/bin/python --version)
    node=$(app_at "$BENCH_DIR" node --version)
    yarn=$(app_at "$BENCH_DIR" yarn --version)
    uv=$(app_at "$BENCH_DIR" uv --version)
    bench_version=$(app_at "$BENCH_DIR" "$APP_HOME/.local/bin/bench" --version)
    [[ $python == "Python $PYTHON_SERIES."* && $node == "v$NODE_MAJOR."* && $yarn == "$YARN_VERSION" &&
        $uv == "uv $UV_VERSION"* && $bench_version == "$BENCH_VERSION" ]] || return 1
    say "      $python; Node $node; Yarn $yarn; Bench $bench_version; $uv"
}
validate_revisions() {
    local app actual ref version
    for app in frappe "${ORDER[@]}"; do
        actual=$(app_at "$BENCH_DIR/apps/$app" git rev-parse HEAD) || return 1
        [[ $actual == "${REV[$app]}" ]] || return 1
        if ! ref=$(app_at "$BENCH_DIR/apps/$app" git symbolic-ref --quiet --short HEAD 2>/dev/null); then
            [[ $app != frappe ]] || return 1
            ref=${REF[$app]}
            [[ $(app_at "$BENCH_DIR/apps/$app" git rev-parse --verify "refs/tags/$ref^{commit}") == "$actual" ]] ||
                return 1
        fi
        if [[ $app == frappe ]]; then
            [[ $ref == "version-$VERSION" ]] || return 1
            [[ $(app_at "$BENCH_DIR/apps/frappe" git remote get-url upstream) == https://github.com/frappe/frappe.git ]] ||
                return 1
        else
            [[ $ref == "${REF[$app]}" ]] || return 1
            [[ $(app_at "$BENCH_DIR/apps/$app" git remote get-url upstream) == "${URL[$app]}" ]] || return 1
        fi
        version=$(app_at "$BENCH_DIR" env/bin/python -c \
            'from importlib.metadata import version; import sys; print(version(sys.argv[1]))' "$app" 2>/dev/null) ||
            version=unreported
        [[ $version =~ ^[A-Za-z0-9.][A-Za-z0-9.+_-]{0,100}$ ]] || version=unreported
        say "      $app $version ($ref, ${actual:0:12})"
    done
}
validate_redis() {
    local port=$1 info protected version
    redis_ready "$port" || return 1
    info=$(redis-cli -p "$port" --raw INFO server) || return 1
    protected=$(redis-cli -p "$port" --raw CONFIG GET protected-mode) || return 1
    version=$(awk -F: '$1=="redis_version" { sub(/\r$/, "", $2); print $2 }' <<< "$info")
    [[ $version == "$REDIS_MAJOR."* && $protected == $'protected-mode\nyes' ]] || return 1
    INSTALLED_REDIS=$version
}
validate_supervisor() {
    local status
    status=$(supervisorctl status) || return 1
    awk -v name="$BENCH_NAME" -v workers="$((SCHEDULER_PROCESSES + $(background_processes)))" '
        index($1,name "-web:")==1 {web++; if ($2!="RUNNING") bad=1}
        index($1,name "-workers:")==1 {work++; if ($2!="RUNNING") bad=1}
        index($1,name "-redis:")==1 {redis++; if ($2!="RUNNING") bad=1}
        END {exit (bad || web!=2 || work!=workers || redis!=2)}
    ' <<< "$status"
}
validate_scheduler() {
    diagnostic_cmd 'Verify scheduler and site settings' provision_at "$BENCH_DIR/sites" 2m \
        ../env/bin/python - "$SITE" "$TIMEZONE" "$DEVELOPER" "$1://$SITE" <<'PY'
import sys
import frappe
from frappe.utils import get_url
from frappe.utils.scheduler import is_scheduler_disabled
site, zone, dev, canonical = sys.argv[1:]
frappe.init(site)
try:
    frappe.connect()
    if is_scheduler_disabled() or frappe.conf.pause_scheduler or frappe.conf.maintenance_mode:
        raise RuntimeError("Scheduler disabled or site in maintenance")
    if frappe.get_system_settings("time_zone") != zone:
        raise RuntimeError("Unexpected site timezone")
    if frappe.conf.developer_mode != int(dev) or frappe.conf.host_name != canonical:
        raise RuntimeError("Unexpected site configuration")
    if frappe.conf.restart_supervisor_on_update is not True or frappe.conf.restart_systemd_on_update is not False:
        raise RuntimeError("Unexpected production service manager flags")
    if get_url() != canonical:
        raise RuntimeError("Effective canonical URL differs from configured public URL")
finally:
    frappe.destroy()
PY
}
validate_private() {
    local scheme=$1 probe code internal readable=no
    probe=osduo-permission-check-$(openssl rand -hex 12).txt
    # shellcheck disable=SC2016
    app_at "$SITE_DIR" bash -c 'printf "%s\n" "installer permission check" > "private/files/$1"' bash "$probe" || return 1
    code=$(local_get "$scheme" "/private/files/$probe" -o /dev/null -w '%{http_code}' 2>/dev/null) || code=000
    internal=$(local_get "$scheme" "/protected/private/files/$probe" -o /dev/null -w '%{http_code}' 2>/dev/null) || internal=000
    if open_file_as www-data "$SITE_DIR/private/files/$probe"; then readable=yes; fi
    app_at "$SITE_DIR" rm -- "private/files/$probe" || return 1
    [[ $readable == yes && $code =~ ^(401|403|404)$ && $internal == 404 ]] &&
        protected_file "$SITE_DIR/site_config.json" &&
        protected_file "$BENCH_DIR/sites/common_site_config.json"
}
validate_public_file() {
    local scheme=$1 probe body
    probe=osduo-public-check-$(openssl rand -hex 12).txt
    # shellcheck disable=SC2016
    app_at "$SITE_DIR" bash -c 'printf "%s\n" "$1" > "public/files/$1"' bash "$probe" || return 1
    body=$(local_get "$scheme" "/files/$probe" --fail 2>/dev/null) || body=''
    app_at "$SITE_DIR" rm -- "public/files/$probe" || return 1
    [[ $body == "$probe" ]]
}
validate_socket_permissions() {
    local mode
    [[ -S $SOCKET_FILE ]] || return 1
    mode=$(stat -c '%U:%G:%a' "$SOCKET_FILE") || return 1
    [[ $mode == "$APP_USER:www-data:770" ]] &&
        runuser -u www-data -- /usr/bin/python3 -c 'import socket, sys
with socket.socket(socket.AF_UNIX) as conn:
    conn.settimeout(3)
    conn.connect(sys.argv[1])' "$SOCKET_FILE"
}
validate_socket() {
    local scheme=$1 response code
    response=$(local_get "$scheme" '/socket.io/?EIO=4&transport=polling' \
        -H "Origin: $scheme://$SITE" --fail 2>/dev/null) || return 1
    [[ $response == '0{"sid":'* ]] || return 1
    code=$(local_get "$scheme" '/socket.io/?EIO=4&transport=websocket' --http1.1 --max-time 3 \
        -H "Origin: $scheme://$SITE" -H 'Connection: Upgrade' -H 'Upgrade: websocket' \
        -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' \
        -w '%{http_code}' -o /dev/null 2>/dev/null) || :
    [[ $code == 101 ]]
}
validate_untrusted_origin() {
    local code
    code=$(local_get "$1" '/socket.io/?EIO=4&transport=polling' \
        -H 'Origin: https://invalid.example.org' -o /dev/null -w '%{http_code}' 2>/dev/null) || return 1
    [[ $code == 403 ]]
}
pdf_executable() {
    case $PDF in
        wkhtmltopdf) printf '%s\n' /usr/local/bin/wkhtmltopdf ;;
        chromium) printf '%s\n' /usr/bin/google-chrome-stable ;;
        *) return 1 ;;
    esac
}
configure_pdf_browser() {
    [[ $PDF == chromium && $TLS == 1 ]] || return 0
    # Current Chrome can block plain-HTTP DevTools print navigation before
    # Frappe can intercept it. Exempt only the explicitly selected HTTP site.
    [[ ! -e $CHROME_HTTP_POLICY && ! -L $CHROME_HTTP_POLICY ]] ||
        die 'The OSDuo Chrome HTTP policy path already exists.'
    # install -d uses the current umask for newly created intermediate paths.
    [[ -d ${CHROME_HTTP_POLICY%/*} ]] ||
        (umask 022; install -d -m 0755 -o root -g root "${CHROME_HTTP_POLICY%/*}")
    jq -n --arg site "$SITE" '{HttpAllowlist:[$site]}' | root_config 0644 "$CHROME_HTTP_POLICY"
    readable_by "$APP_USER" "$CHROME_HTTP_POLICY"
}
pdf_version_matches() {
    case $PDF in
        wkhtmltopdf) [[ $1 == 'wkhtmltopdf '*'(with patched qt)' ]] ;;
        chromium) [[ $1 == 'Google Chrome '* ]] ;;
        *) return 1 ;;
    esac
}
verify_pdf_package() {
    local binary version
    binary=$(pdf_executable) || return 1
    # Chrome's package wrapper creates an xdg MIME file even with --version.
    # Give this pre-account probe a throwaway home, never the administrator's.
    # shellcheck disable=SC2016
    version=$(runuser -u nobody -- /usr/bin/env -i PATH="$PATH" LC_ALL=C \
        /usr/bin/bash -c '
            HOME=$(mktemp -d) || exit
            export HOME
            trap '\''rm -rf -- "$HOME"'\'' EXIT
            timeout --kill-after=2s 15s "$1" --version
        ' bash "$binary") || return 1
    pdf_version_matches "$version" || return 1
    pass "Installed PDF runtime: $binary — $version"
}
validate_pdf_runtime() {
    local expected version resolved
    PDF_BINARY='' PDF_VERSION=''
    expected=$(pdf_executable) || return 1
    # shellcheck disable=SC2016
    resolved=$(app_at "$APP_HOME" timeout --kill-after=2s 10s bash -c 'command -v -- "$1"' bash "${expected##*/}") || return 1
    [[ $resolved == "$expected" ]] || return 1
    version=$(app_at "$APP_HOME" timeout --kill-after=2s 15s "$resolved" --version) || return 1
    pdf_version_matches "$version" || return 1
    PDF_BINARY=$resolved PDF_VERSION=$version
    info "$PDF_BINARY — $PDF_VERSION"
}
validate_service_path() {
    local pid
    pid=$(supervisorctl pid "$BENCH_NAME-web:osduo-web-00") || return 1
    [[ $pid =~ ^[1-9][0-9]*$ ]] || return 1
    # Reading as the process owner also works without root's CAP_SYS_PTRACE.
    app_at "$BENCH_DIR" /usr/bin/python3 - "$pid" "$APP_PATH" <<'PY'
import os, pathlib, sys
entries = pathlib.Path(f"/proc/{sys.argv[1]}/environ").read_bytes().split(b"\0")
expected = b"PATH=" + os.fsencode(sys.argv[2])
sys.exit([entry for entry in entries if entry.startswith(b"PATH=")] != [expected])
PY
}
pdf_probe_program() {
    guarded_python_header
    cat <<'PY'
def pdf_probe():
    from html import escape
    from io import BytesIO
    from shutil import which
    from urllib.request import HTTPRedirectHandler, ProxyHandler, build_opener
    import frappe
    from frappe.utils import get_url
    from frappe.utils.pdf import get_pdf
    from pypdf import PdfReader

    site, canonical, engine, binary, resource = sys.argv[1:]
    frappe.init(site)
    try:
        frappe.connect()
        require(get_url() == canonical, "incorrect_effective_print_url")
        if engine == "chromium":
            from frappe.utils.pdf import get_chrome_pdf
            require(frappe.get_common_site_config().get("chromium_path") == binary and which(binary) == binary,
                    "incorrect_chromium_path")
            require(frappe.db.get_single_value("Print Settings", "pdf_generator") == "chrome",
                    "incorrect_default_pdf_engine")
        class NoRedirect(HTTPRedirectHandler):
            def redirect_request(self, *args, **kwargs):
                return None

        url = get_url(resource)
        opener = build_opener(ProxyHandler({}), NoRedirect())
        with opener.open(url, timeout=8) as response:
            require(response.geturl() == url and response.read(512) == b"#osduo-pdf-marker { display: block !important; }\n",
                    "print_resource_unavailable")
        marker = "OSDuo PDF resource check"
        html = (f'<html><head><link rel="stylesheet" href="{escape(url, quote=True)}"></head>'
                f'<body><p id="osduo-pdf-marker" style="display:none">{marker}</p></body></html>')
        content = (get_chrome_pdf(None, html, {}, None, pdf_generator="chrome")
                   if engine == "chromium" else get_pdf(html))
        require(isinstance(content, bytes) and content.startswith(b"%PDF-"), "invalid_pdf_bytes")
        pages = PdfReader(BytesIO(content)).pages
        require(len(pages) > 0, "pdf_has_no_pages")
        require(marker in " ".join(" ".join((p.extract_text() or "").split()) for p in pages),
                "pdf_expected_content_missing")
    finally:
        frappe.destroy()

guarded(pdf_probe)
PY
}
validate_pdf_render() {
    local scheme=$1 probe program rc=0
    [[ -n ${PDF_BINARY:-} ]] || return 1
    probe=$(openssl rand -hex 16) || return 1
    probe=osduo-pdf-$probe.css
    # Public, inert CSS with no credentials. An exclusive create avoids collisions.
    # shellcheck disable=SC2016
    app_at "$SITE_DIR" bash -c 'set -o noclobber; printf "%s\n" "#osduo-pdf-marker { display: block !important; }" >"public/files/$1"' \
        bash "$probe" || return 1
    PDF_PROBE_FILE=$probe
    program=$(pdf_probe_program) || { remove_pdf_probe; return 1; }
    diagnostic_cmd 'Native PDF and canonical resource rendering' provision_at "$BENCH_DIR/sites" 3m \
        ../env/bin/python -c "$program" "$SITE" "$scheme://$SITE" "$PDF" "$PDF_BINARY" "/files/$probe" </dev/null || rc=$?
    remove_pdf_probe || return 1
    return "$rc"
}
remove_pdf_probe() {
    [[ -n ${PDF_PROBE_FILE:-} ]] || return 0
    app_at "$SITE_DIR" rm -f -- "public/files/$PDF_PROBE_FILE" || return 1
    PDF_PROBE_FILE=''
}
validate_backup_privacy() {
    local folder=$SITE_DIR/private/backups status
    [[ -d $folder && ! -L $folder && $(stat -c '%U:%a' "$folder") == "$APP_USER:700" ]] &&
        ! runuser -u www-data -- stat "$folder/." >/dev/null 2>&1 || return 1
    status=$(local_get "$1" /backups/osduo-nonexistent -o /dev/null -w '%{http_code}') || return 1
    [[ $status == 404 ]]
}
validate_bindings() {
    local rows
    rows=$(ss -H -lnt) || return 1
    awk '$4 ~ /:(3306|8000|11000|13000)$/ {
             if ($4 !~ /^127\.0\.0\.1:/) bad=1
             split($4,a,":"); seen[a[2]]=1
         }
         $4 ~ /:(33060|9000|6379)$/ {bad=1}
         END {exit (bad || length(seen)!=4)}' <<< "$rows"
}
validate_redirect() {
    local headers
    headers=$(local_get http /api/method/ping -D - -o /dev/null 2>/dev/null) || return 1
    [[ $headers == HTTP/*' 301 '* && ${headers,,} == *"location: https://$SITE/api/method/ping"* ]]
}
validate_firewall() {
    local state
    state=$(ufw status) || return 1
    [[ $state == 'Status: active'* ]]
}
validate_services() {
    local unit
    for unit in mariadb supervisor nginx; do
        systemctl is-active --quiet "$unit" && systemctl is-enabled --quiet "$unit" || return 1
    done
    if [[ $TLS == 2 ]]; then
        systemctl is-active --quiet certbot.timer && systemctl is-enabled --quiet certbot.timer || return 1
    fi
    if [[ $BAN == y && -n $SSH_PORTS ]]; then
        timeout --kill-after=1s 3s systemctl is-enabled --quiet fail2ban &&
            fail2ban_readiness "$FAIL2BAN_READY_SECONDS" || return 1
    fi
}
cpu_sample() {
    local first second
    first=$(awk 'NR==1 {printf "%.0f %.0f\n", $2+$3+$4+$5+$6+$7+$8+$9, $5+$6}' /proc/stat)
    sleep 1
    second=$(awk 'NR==1 {printf "%.0f %.0f\n", $2+$3+$4+$5+$6+$7+$8+$9, $5+$6}' /proc/stat)
    awk -v a="$first" -v b="$second" 'BEGIN {
        split(a,x); split(b,y); total=y[1]-x[1];
        if (total>0) printf "CPU busy (1-second sample): %.1f%%\n",100*(1-(y[2]-x[2])/total)
    }'
}
finish_validation() {
    local scheme=http report
    [[ $TLS != 2 ]] || scheme=https
    check 'Python, Node.js, Yarn, Bench and uv versions' validate_versions
    check 'Bench on PATH after a fresh login' host_cmd runuser -l "$APP_USER" -c 'command -v bench && bench --version'
    check 'Application revisions, refs and clean Git remotes' validate_revisions
    check 'Final Python dependency consistency' dependency_check
    check 'Site permissions, MariaDB access and exact installed app list' site_check "${EXPECTED_APPS[@]}"
    check 'MariaDB runtime security and configuration' validate_database
    check 'Redis cache version, protection and PING' validate_redis 13000
    check 'Redis queue version, protection and PING' validate_redis 11000
    check 'Supervisor processes running' retry 20 2 validate_supervisor
    check 'Nginx configuration' host_cmd nginx -t
    check 'Gunicorn direct API ping' direct_ping
    check "$scheme API ping" retry 10 2 api_ping "$scheme"
    if [[ $TLS == 2 ]]; then check 'HTTP redirects to canonical HTTPS' validate_redirect; fi
    check 'Static asset served by Nginx' local_get "$scheme" "$ASSET_PATH" --fail -o /dev/null
    check 'Public upload served by Nginx' validate_public_file "$scheme"
    check 'Anonymous private file denied and site config inaccessible to Nginx' validate_private "$scheme"
    check 'Realtime socket ownership, mode and web-user access' retry 10 2 validate_socket_permissions
    check 'Socket.IO polling and WebSocket upgrade' retry 3 2 validate_socket "$scheme"
    check 'Cross-origin Socket.IO request rejected' validate_untrusted_origin "$scheme"
    check 'PDF executable accessible to application account' validate_pdf_runtime
    check 'Running Gunicorn inherits controlled runtime PATH' validate_service_path
    check 'Scheduler, site settings and effective canonical URL' validate_scheduler "$scheme"
    check 'Native PDF rendering with canonical HTTP(S) resources' validate_pdf_render "$scheme"
    check 'Backup directory is private and HTTP backup route blocked' validate_backup_privacy "$scheme"
    check 'Service startup enabled and active' validate_services
    check 'Backend TCP listeners only on loopback' validate_bindings
    if [[ $FIREWALL == y ]]; then
        check 'UFW active' validate_firewall
        host_cmd ufw status verbose
    else
        warn 'Installer did not configure UFW; ensure equivalent network restrictions.'
    fi
    check 'Temporary credential artifacts and package service policy removed' temporary_clean
    if (( FAILURES == 0 )); then
        check 'Protected Python dependency inventory recorded' write_dependency_record
    fi
    info 'Recording listeners, load and memory/disk details in the restricted log.'
    for report in 'ss -lnt' 'getconf _NPROCESSORS_ONLN' 'uptime' 'df -h / /home /var' 'free -h' 'swapon --show'; do
        host_cmd bash -c "$report"
    done
    host_cmd cpu_sample
    heading 'Final installation report'
    summary final
    summary_group 'Validation outcome'
    label 'Failed checks' "$FAILURES"
    label 'Execution warnings' "$WARNINGS"
    label 'Restricted installation log' "$LOG"
    info 'Manual checks: browser login, authenticated realtime, document downloads and attachments.'
    info 'Also verify reboot persistence, firewall reachability and client TLS trust.'
    (( FAILURES == 0 )) || die 'One or more acceptance checks failed.'
    pass 'Installation checks passed.'
    label 'Python dependency inventory' "${LOG%/*}/python-dependencies.json"
    label 'Sign-in URL' "$scheme://$SITE"
    label 'Frappe account' Administrator
    bench_login_hint
}
bench_login_hint() {
    info 'Run Bench as the Linux application user, not as root:'
    say "      sudo -iu $APP_USER"
    say "      cd $BENCH_DIR && bench version"
}
temporary_clean() {
    [[ -z $DB_ADMIN && ! -e $TMP/maria.cnf && ! -e $TMP/github.credential && ! -e $TMP/git-credential-osduo &&
        ! -e $TMP/bootstrap && -z ${PDF_PROBE_FILE:-} && ! ${ADMIN_PASSWORD+set} && ! ${GITHUB_PAT+set} &&
        ! ${SITE_DB_PASSWORD+set} && ! ${DB_ADMIN_PASSWORD+set} && $PACKAGE_POLICY == 0 ]] || return 1
    rm -rf -- "$TMP" && [[ ! -e $TMP ]] || return 1
    TMP=''
}
direct_ping() {
    curl -q --noproxy '*' -fsS --max-time 5 -H "Host: $SITE" http://127.0.0.1:8000/api/method/ping 2>/dev/null |
        jq -e '.message == "pong"' >/dev/null 2>&1
}
usage() {
    cat <<'HELP'
OSDuo Frappe Installer — fresh dedicated Ubuntu Server 24.04/26.04 LTS (amd64)

  sudo ./install.sh                 Interactive installation; requires a terminal
  ./install.sh --plan               Prompt and print a non-destructive plan
  ./install.sh --plan --target 26.04
                                    Preview a specific release on any Linux host
  ./install.sh --help                Show help
  ./install.sh --version             Print the installer version

Planning does not request passwords, make network calls, install packages, or change files.
Only run a real installation on a clean VM/server. This is not an upgrade or repair tool.
HELP
}
confirm_and_lock() {
    local confirmation
    preflight
    info 'Only proceed if this is a clean dedicated server and you trust the apps.'
    ask confirmation 'Type INSTALL to proceed (Enter cancels)'
    [[ $confirmation == INSTALL ]] || { skip 'Cancelled; no installation changes made.'; exit 0; }
    info 'Set the Frappe web Administrator password, not the Linux login password.'
    get_password ADMIN_PASSWORD 'Frappe Administrator password (hidden)'
    exec 9>/run/osduo-frappe.lock
    flock -n 9 || die 'Another OSDuo installation is running.'
    preflight
    start_log
    printf '%s\n%s\n' "$STEP" "$RULE" >> "$LOG"
    pass 'Clean host preflight completed under the installer lock.'
}
execute_installation() {
    stage 1
    info 'Checking for existing services, installations and port conflicts.'
    confirm_and_lock
    stage 2
    info 'Installing system packages from verified APT sources.'
    package_setup
    if [[ $TLS == 2 ]]; then
        info 'Checking public DNS prerequisites early.'
        validate_dns || die 'Set the expected public A record and remove unreachable AAAA records.'
        pass 'Public DNS prerequisites verified.'
    else skip 'Public DNS check: HTTPS was not selected.'; fi
    stage 3
    prepare_swap
    stage 4
    configure_timezone
    stage 5
    make_user
    stage 6
    validate_pdf_runtime || die 'PDF package is missing or its executable is unusable as the application account.'
    pass 'PDF executable and runtime version verified before Bench installation.'
    install_runtimes
    stage 7
    prepare_app_repos
    stage 8
    info 'Configuring MariaDB and validating local root authentication.'
    configure_database
    stage 9
    init_bench
    stage 10
    info 'Starting Bench-managed Redis before any site initialization.'
    start_redis
    pass 'Redis cache and queue both respond.'
    info 'Creating and verifying the MariaDB database and Frappe site.'
    create_database
    bootstrap_site
    configure_site "http://$SITE" || die 'Could not set initial site configuration.'
    pass 'Frappe site created and initial configuration applied.'
    stage 11
    install_apps
    stage 12
    info 'Setting Nginx filesystem access and starting Supervisor app processes.'
    configure_permissions
    start_application_services
    retry 30 2 direct_ping || die 'Gunicorn never returned a Frappe ping on loopback.'
    enable_supervisor_mode
    retry 30 2 direct_ping || die 'Gunicorn did not recover after enabling Supervisor mode.'
    pass 'Gunicorn responds on loopback under Supervisor.'
    stage 13
    configure_firewall
    info 'Validating and activating the Nginx HTTP virtual host.'
    start_nginx
    retry 15 2 api_ping http || die 'HTTP did not return a Frappe ping through Nginx.'
    pass 'Nginx HTTP health check responded.'
    if [[ $TLS == 2 ]]; then
        info 'Provisioning public HTTPS and checking certificate renewal.'
        provision_https
    else skip 'Public HTTPS was not selected.'; fi
    stage 14
    finish_validation
}
main() {
    local plan=no override=''
    case ${1-} in
        --help|-h) [[ $# == 1 ]] || die 'Unexpected arguments.'; usage; return ;;
        --version) [[ $# == 1 ]] || die 'Unexpected arguments.'; say "$RELEASE"; return ;;
        --plan)
            plan=yes; shift
            if [[ ${1-} == --target && $# == 2 ]]; then
                [[ $2 =~ ^(24|26)\.04$ ]] || die 'Planning target must be 24.04 or 26.04.'
                override=$2; shift 2
            fi ;;
    esac
    [[ $# == 0 ]] || die 'Unknown arguments. See --help.'
    detect_host
    TARGET=${override:-$OS_VERSION}
    if [[ -z $override ]]; then
        supported_host "$OS_ID" "$OS_VERSION" "$ARCH" ||
            die "Detected $OS_ID $OS_VERSION $ARCH. Ubuntu Server 24.04/26.04 LTS amd64 is required; use --plan --target to preview."
    fi
    if [[ $plan == no ]]; then
        is_os_root || die 'Run the installer with sudo on the target server.'
        [[ -t 0 && -t 1 && -t 2 ]] || die 'Installation requires an interactive terminal; do not pipe the script into Bash.'
        trap cleanup EXIT
        trap 'exit 130' INT
        trap 'exit 143' TERM
        trap 'exit 129' HUP
        trap 'say "FAIL  $STEP, near installer line $LINENO. See the restricted log if available."' ERR
    fi
    terminal_style
    installer_banner "$override"
    resources
    collect
    section 09 'Installation configuration summary'
    summary
    [[ $plan != yes ]] || return 0
    execute_installation
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
