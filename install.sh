#!/usr/bin/env bash
# OSDuo Frappe Installer — MIT
set +x
set -Eeuo pipefail
umask 077
export LC_ALL=C
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
unset CDPATH ENV BASH_ENV

RELEASE=1.0.0
UV_VERSION=0.13.10
UV_SHA=bf65ac1a0af10f92c522d91ac096c7c0a39657647b155577e7836c2cbbb4526c
BENCH_VERSION=5.31.1
YARN_VERSION=1.22.22
YARN_SHA=a6b2f7906b721bba3d67d4aff083df04dad64c399707841b7acf00f6b133b7ac24255f2652fa22ae3534329dc6180534e98d17432037ff6fd140556e2bb3137e
WK_SHA=4f723b2691ad8638a9df960e0421d346d7315083e3583a334f33362280ddba15
RUNTIME=/opt/osduo-frappe
SOCKET_FILE=/var/lib/osduo-frappe/realtime/socketio.sock
STEP=configuration LOG='' TMP='' DB_ADMIN='' PACKAGE_POLICY=0 SSH_PORTS='' SSH_CLIENT_ADDR=''
FAILURES=0 WARNINGS=0
VERSION='' SITE='' SWAP_GIB=''
unset ADMIN_PASSWORD GITHUB_PAT DB_ADMIN_PASSWORD SITE_DB_PASSWORD
unset MYSQL_PWD MYSQL_HOST MYSQL_HOME MYSQL_TCP_PORT MYSQL_UNIX_PORT
declare -a APPS=() ORDER=() CUSTOM=() REQUESTED=() PKGS=()
declare -A URL=() REF=() DEP=() PRIVATE=() ON_SITE=() REV=() MARK=()

say() {
    printf '%s\n' "$*"
    if [[ -n $LOG ]]; then printf '%s\n' "$*" >> "$LOG"; fi
}
warn() { WARNINGS=$((WARNINGS+1)); say "WARN  $*"; }
phase() { STEP=$*; say "== $STEP =="; }
die() { say "FAIL  $*"; exit 1; }
host_cmd() { "$@" >> "$LOG" 2>&1; }
fetch_https() { curl -q -fsSL --proto '=https' --proto-redir '=https' --retry 3 --connect-timeout 10 --max-time 600 "$@"; }

db_root() { /usr/bin/mariadb --no-defaults --protocol=socket --user=root --batch --skip-column-names "$@"; }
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
    printf '%s%s: ' "$label" "${fallback:+ [$fallback]}" >&2
    IFS= read -r input || die 'Input ended before configuration was complete.'
    printf -v "$dest" '%s' "${input:-$fallback}"
}
choose() {
    local dest=$1 label=$2 default=$3 pattern=$4 reply
    ask reply "$label" "$default"
    [[ $reply =~ $pattern ]] || die "Invalid selection for $label."
    printf -v "$dest" '%s' "$reply"
}
read_hidden() {
    local dest=$1 label=$2 hidden
    printf '%s: ' "$label" >&2
    if ! IFS= read -rs hidden </dev/tty; then printf '\n' >&2; die 'Could not read secret from terminal.'; fi
    printf '\n' >&2
    printf -v "$dest" '%s' "$hidden"
}
get_password() {
    local dest=$1 label=$2 first second
    read_hidden first "$label (at least 12 characters)"
    read_hidden second "Confirm $label"
    [[ $first == "$second" && ${#first} -ge 12 && ${#first} -le 256 && ! $first =~ [[:cntrl:]] ]] ||
        die 'Passwords must match, be 12–256 bytes long and contain no control characters.'
    printf -v "$dest" '%s' "$first"
}

detect_host() {
    OS_ID=unknown OS_VERSION=unknown ARCH=unknown
    if [[ -r /etc/os-release ]]; then
        # shellcheck disable=SC1091
        . /etc/os-release
        OS_ID=${ID:-unknown} OS_VERSION=${VERSION_ID:-unknown}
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
    CPU=$(getconf _NPROCESSORS_ONLN)
    RAM_KIB=$(awk '/^MemTotal:/ {print $2; exit}' /proc/meminfo)
    SWAP_KIB=$(awk '/^SwapTotal:/ {print $2; exit}' /proc/meminfo)
    DISK_KIB=$(df -Pk / | awk 'END {print $4}')
    WEB_DEFAULT=2
    (( CPU < 4 || RAM_KIB < 7500000 )) || WEB_DEFAULT=4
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
                choose flag "Include $app? (y/n)" n '^[yn]$'
                [[ $flag != y ]] || add_standard "$app"
            done ;;
        *) die 'Unknown installation profile.' ;;
    esac
}
custom_app() {
    local url ref name access install=y app other id="custom-${#CUSTOM[@]}"
    ask url 'GitHub HTTPS repository URL (no credentials)'
    url=${url%/}; url=${url%.git}
    valid_repo "$url" || die 'Enter a clean https://github.com/OWNER/REPOSITORY URL.'
    for app in "${!URL[@]}"; do
        other=${URL[$app]}
        [[ ${url,,}.git != "${other,,}" ]] || die 'Duplicate repository or standard application selected as custom.'
    done
    [[ ${url,,} != https://github.com/frappe/frappe ]] || die 'Frappe is already included.'
    ask ref 'Git branch or release tag (short name)'
    valid_ref "$ref" || die 'Invalid Git branch or release tag.'
    ask name 'Frappe app name (auto detects a single hooks.py package)' auto
    if [[ $name != auto ]]; then
        valid_app "$name" || die 'Invalid app name (use lowercase letters, digits and underscores).'
        [[ $name != frappe && ! ${URL[$name]+set} ]] || die 'App name is reserved or already selected.'
        for app in "${CUSTOM[@]}"; do
            [[ $name != "${REQUESTED[${app#custom-}]}" ]] || die 'Duplicate custom application name.'
        done
    fi
    choose access 'Repository (1 public / 2 private GitHub PAT)' 1 '^[12]$'
    if [[ $PROFILE != 4 ]]; then choose install 'Install on site? (y/n; n registers in Bench only)' y '^[yn]$'; fi
    URL[$id]=$url.git REF[$id]=$ref PRIVATE[$id]=$access ON_SITE[$id]=$install
    [[ $install != y ]] || ON_SITE[$id]=yes
    CUSTOM+=("$id") REQUESTED+=("$name")
}
collect() {
    local tz flag default=n
    choose VERSION 'Frappe major (15 / 16)' 16 '^(15|16)$'
    set_versions "$VERSION" "$TARGET"
    standard_matrix
    printf '%s\n' 'Profiles: 1 Standalone | 2 ERPNext | 3 ERPNext + HRMS | 4 Business Connect (v16 only) | 5 Custom selection'
    choose PROFILE 'Installation profile' 1 '^[1-5]$'
    profile_apps
    if [[ $PROFILE == 4 ]]; then
        printf '%s\n' 'Configure the required Business Connect application.'
        custom_app
    else
        while :; do
            choose flag 'Add a custom GitHub application? (y/n)' n '^[yn]$'
            [[ $flag == y ]] || break
            custom_app
        done
    fi
    ask SITE 'Site FQDN (lowercase)'
    valid_site "$SITE" || die 'Invalid FQDN; use a DNS name such as frappe.example.org.'
    ask APP_USER 'New Linux application username' frappe
    valid_user "$APP_USER" || die 'Invalid Linux application username.'
    tz=Etc/UTC
    if [[ -f /etc/timezone && -r /etc/timezone ]]; then IFS= read -r tz </etc/timezone || tz=Etc/UTC; fi
    if [[ $tz == Etc/UTC && -L /etc/localtime ]]; then
        tz=$(readlink -f /etc/localtime)
        tz=${tz#/usr/share/zoneinfo/}
    fi
    if ! valid_zone "$tz"; then tz=Etc/UTC; fi
    ask TIMEZONE 'Server and site IANA timezone' "$tz"
    valid_zone "$TIMEZONE" || die 'Invalid IANA timezone.'
    choose DEPLOY 'Deployment (1 development/testing / 2 production)' 1 '^[12]$'
    DEVELOPER=0
    if [[ $DEPLOY == 1 ]]; then
        choose flag 'Enable Frappe developer mode? (y/n)' n '^[yn]$'
        [[ $flag != y ]] || DEVELOPER=1
    else default=y; fi
    choose FIREWALL 'Configure UFW? (y/n)' "$default" '^[yn]$'
    choose BAN 'Configure Fail2ban for SSH? (y/n)' "$default" '^[yn]$'
    choose TLS 'Web access (1 HTTP only / 2 public Let'\''s Encrypt HTTPS)' 1 '^[12]$'
    EMAIL='' PUBLIC_IP=''
    if [[ $TLS == 2 ]]; then
        ask EMAIL 'Certificate registration email'
        valid_email "$EMAIL" || die 'Invalid registration email.'
        ask PUBLIC_IP 'Expected public IPv4 for the site (also required behind NAT)'
        [[ $PUBLIC_IP =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || die 'Invalid public IPv4 format.'
    fi
    printf 'Host capacity: %s CPU, %s MiB RAM, %s MiB active swap, %s MiB free on /.\n' \
        "$CPU" "$((RAM_KIB/1024))" "$((SWAP_KIB/1024))" "$((DISK_KIB/1024))"
    choose SWAP_GIB 'Minimum swap target GiB (0 leaves swap alone)' 4 '^([0-9]|1[0-6])$'
    choose WEB_WORKERS 'Gunicorn workers' "$WEB_DEFAULT" '^[1-8]$'
    choose BACK_WORKERS 'Background workers per group (one short/default group, one long/default/short group)' 1 '^[1-4]$'
}
summary() {
    local app mode=development
    [[ $DEPLOY != 2 ]] || mode=production
    printf '\nOSDuo %s plan: Ubuntu %s amd64 | Frappe v%s | profile %s (%s)\n' "$RELEASE" "$TARGET" "$VERSION" "$PROFILE" "$mode"
    printf 'Python %s, Node %s, MariaDB %s (%s), Redis %s, Yarn %s, PDF %s\n' \
        "$PYTHON_SERIES" "$NODE_MAJOR" "$DB_SERIES" "$DB_ORIGIN" "$REDIS_MAJOR" "$YARN_VERSION" "$PDF"
    printf 'Site: %s; new Linux user: %s; timezone: %s; developer mode: %s\n' "$SITE" "$APP_USER" "$TIMEZONE" "$DEVELOPER"
    printf 'Swap target: %s GiB; Gunicorn: %s; background per group: %s; UFW: %s; Fail2ban: %s; HTTPS: %s\n' \
        "$SWAP_GIB" "$WEB_WORKERS" "$BACK_WORKERS" "$FIREWALL" "$BAN" "$([[ $TLS == 2 ]] && echo yes || echo no)"
    printf '%s\n' "  frappe @ version-$VERSION [site]"
    for app in "${APPS[@]}"; do printf '  %s @ %s [site]\n' "$app" "${REF[$app]}"; done
    for app in "${CUSTOM[@]}"; do
        printf '  custom %s @ %s [%s; site: %s]\n' "${REQUESTED[${app#custom-}]}" "${REF[$app]}" \
            "$([[ ${PRIVATE[$app]} == 2 ]] && echo private || echo public)" "${ON_SITE[$app]}"
    done
    if [[ $TLS == 1 ]]; then printf '%s\n' 'HTTP sends credentials in cleartext; use an isolated network or an HTTPS reverse proxy.'; fi
    printf '%s\n\n' 'Compatibility is targeted; deployment acceptance requires a clean VM test.'
}

occupied_ports() {
    local ports=0050,01BB,0CEA,18EB,1F40,2328,2AF8,32C8,8124
    awk -v ports="$ports" '
        $4=="0A" {split($2,a,":"); if (index(","ports",",","a[2]",")>0) print FILENAME, a[2]}
    ' /proc/net/tcp /proc/net/tcp6
}
preflight() {
    local path pkg state existing unit
    [[ -d /run/systemd/system && $(cat /proc/1/comm) == systemd ]] || die 'A booted systemd server is required.'
    [[ $(readlink -f /home) == /home && $(stat -c '%u:%a' /home) =~ ^0:(755|751|711|750|700)$ ]] ||
        die 'Expected a root-owned, non-writable /home directory, not a symlink.'
    APP_HOME=/home/$APP_USER BENCH_DIR=/home/$APP_USER/frappe-bench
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
        state=$(dpkg-query -W -f='${db:Status-Status}' "$pkg" 2>/dev/null || :)
        [[ $state != installed && $state != unpacked && $state != half-configured ]] ||
            die "Existing or incomplete $pkg installation."
    done
    for unit in mariadb mysql postgresql nginx apache2 redis-server valkey-server supervisor; do
        if systemctl is-active --quiet "$unit"; then die "Existing service $unit is running."; fi
    done
    existing=$(occupied_ports)
    [[ -z $existing ]] || die "A required TCP listener is already occupied (/proc hexadecimal ports: $existing)."
    (( CPU >= 2 && RAM_KIB >= 3600000 && DISK_KIB >= 12*1024*1024 )) ||
        die 'Provide 2 vCPUs, 4 GB RAM and at least 12 GiB free on /.'
    for path in /home /var; do
        (( $(df -Pk "$path" | awk 'END {print $4}') >= 8*1024*1024 )) ||
            die "Provide at least 8 GiB free on the filesystem containing $path."
    done
}

start_log() {
    install -d -m 0700 /var/log/osduo-frappe
    LOG=/var/log/osduo-frappe/install.log
    : > "$LOG"
    TMP=$(mktemp -d /run/osduo-frappe.XXXXXXXX)
    chmod 0711 "$TMP"
    say "OSDuo $RELEASE: Ubuntu $TARGET, Frappe v$VERSION, $SITE; private repository URLs are omitted."
}
apt_do() { host_cmd apt-get -o DPkg::Lock::Timeout=90 "$@"; }
apt_check() {
    local pkg candidate
    for pkg in "$@"; do
        candidate=$(apt-cache policy "$pkg" | awk '/Candidate:/ {print $2}')
        [[ -n $candidate && $candidate != '(none)' ]] || die "No APT candidate for $pkg on $SUITE. Check signed release sources (including universe)."
        printf 'APT candidate: %s %s\n' "$pkg" "$candidate" >> "$LOG"
    done
}
apt_install() {
    apt_check "$@"
    apt_do -s --no-remove --no-install-recommends install "$@" || die 'APT dependency simulation failed; see the restricted log.'
    apt_do -y --no-remove --no-install-recommends install "$@"
}
repo_key() {
    local url=$1 fingerprint=$2 name=$3 got
    fetch_https "$url" -o "$TMP/$name.asc"
    got=$(gpg --batch --homedir "$TMP/gnupg" --with-colons --show-keys "$TMP/$name.asc" 2>>"$LOG" |
        awk -F: '$1=="pub"{p=1;next} p && $1=="fpr"{print $10;p=0}')
    [[ $got == "$fingerprint" ]] || die "Unexpected $name signing key fingerprint."
    gpg --batch --homedir "$TMP/gnupg" --dearmor < "$TMP/$name.asc" > "$TMP/$name.gpg"
    install -m 0644 "$TMP/$name.gpg" "/etc/apt/keyrings/osduo-$name.gpg"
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
        sys.exit(f"Unexpected {name} candidate; expected series {series}.")
    origins = [o for o in c.origins if o.site or o.archive != "now"]
    if not origins or not all(o.trusted and o.origin == origin and (host == "-" or o.site == host)
                              for o in origins):
        sys.exit(f"Unexpected APT origin for {name}; expected {origin}.")
PY
}
package_setup() {
    export DEBIAN_FRONTEND=noninteractive
    apt_do -o APT::Update::Error-Mode=any update
    apt_install ca-certificates curl git gpg python3 python3-apt
    install -d -m 0700 "$TMP/gnupg"
    install -d -m 0755 /etc/apt/keyrings
    if [[ $DB_ORIGIN == MariaDB ]]; then
        repo_key https://mariadb.org/mariadb_release_signing_key.pgp \
            177F4010FE56CA3336300305F1656F24C74CD1D8 mariadb
        printf '%s\n' "deb [arch=amd64 signed-by=/etc/apt/keyrings/osduo-mariadb.gpg] https://dlm.mariadb.com/repo/mariadb-server/11.8/repo/ubuntu $SUITE main" \
            > /etc/apt/sources.list.d/osduo-mariadb.list
        chmod 0644 /etc/apt/sources.list.d/osduo-mariadb.list
    fi
    if [[ $PDF == chromium ]]; then
        repo_key https://dl.google.com/linux/linux_signing_key.pub EB4C1BFD4F042F6DDDCCEC917721F63BD38B4796 chrome
        printf '%s\n' 'deb [arch=amd64 signed-by=/etc/apt/keyrings/osduo-chrome.gpg] https://dl.google.com/linux/chrome/deb/ stable main' \
            > /etc/apt/sources.list.d/osduo-chrome.list
        printf '%s\n' 'repo_add_once="false"' 'repo_reenable_on_distupgrade="false"' > /etc/default/google-chrome
        chmod 0644 /etc/apt/sources.list.d/osduo-chrome.list /etc/default/google-chrome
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
          mariadb-client mariadb-server nginx openssl pkg-config redis-server redis-tools
          sudo supervisor tar tzdata unzip xz-utils fonts-dejavu fonts-liberation)
    if [[ $PDF == chromium ]]; then
        PKGS+=(google-chrome-stable)
    else
        wk=wkhtmltox_0.12.6.1-3.jammy_amd64.deb
        fetch_https "https://github.com/wkhtmltopdf/packaging/releases/download/0.12.6.1-3/$wk" -o "$TMP/$wk"
        printf '%s  %s\n' "$WK_SHA" "$TMP/$wk" | host_cmd sha256sum -c -
        PKGS+=(fontconfig xfonts-base xfonts-75dpi)
    fi
    [[ $TLS != 2 ]] || PKGS+=(certbot)
    [[ $FIREWALL != y ]] || PKGS+=(ufw)
    [[ $BAN != y ]] || PKGS+=(fail2ban nftables python3-systemd)
    local virt
    virt=$(systemd-detect-virt --vm || :)
    if [[ $virt == kvm || $virt == qemu ]]; then
        if [[ $(apt-cache policy qemu-guest-agent) == *'Candidate:'* && $(apt-cache policy qemu-guest-agent) != *'(none)'* ]]; then
            PKGS+=(qemu-guest-agent)
        else warn 'QEMU guest agent package is unavailable.'; fi
    fi
    block_package_services
    if [[ $PDF == wkhtmltopdf ]]; then
        # Let APT solve versioned t64 Provides against the current release, not Jammy sources.
        apt_check "${PKGS[@]}"
        apt_do -s --no-remove --no-install-recommends install "${PKGS[@]}" "$TMP/$wk" ||
            die 'Patched-Qt package does not resolve on this host; no fallback to unpatched wkhtmltopdf.'
        apt_do -y --no-remove --no-install-recommends install "${PKGS[@]}" "$TMP/$wk"
    else
        apt_install "${PKGS[@]}"
    fi
    remove_package_policy
    host_cmd systemctl disable --now redis-server
    if [[ $virt == kvm || $virt == qemu ]]; then
        if [[ -e /dev/virtio-ports/org.qemu.guest_agent.0 ]]; then
            host_cmd systemctl start qemu-guest-agent || warn 'QEMU guest agent could not start; inspect its journal.'
        else warn 'QEMU guest agent channel absent; enable it at the hypervisor if required.'; fi
    fi
}

prepare_swap() {
    local file=/swapfile-osduo-frappe mib free
    if (( SWAP_GIB > 0 && SWAP_KIB < SWAP_GIB*1024*1024 )); then
        mib=$(( (SWAP_GIB*1024*1024 - SWAP_KIB + 1023)/1024 ))
        free=$(df -Pk / | awk 'END {print $4}')
        if awk '$1 !~ /^#/ && $3=="swap" {f=1} END {exit !f}' /etc/fstab ||
           [[ -e $file || -L $file ]]; then
            warn 'Existing swap configuration preserved; add any deficit manually.'
        elif [[ $(findmnt -n -o FSTYPE -T /) != ext4 ]] || (( free < (mib+12288)*1024 )); then
            warn 'Swap not extended: automatic allocation requires ext4 and 12 GiB free after allocation.'
        else
            (set -o noclobber; : > "$file")
            host_cmd dd if=/dev/zero of="$file" bs=1M count="$mib" conv=fsync
            host_cmd mkswap "$file"
            host_cmd swapon "$file"
            printf '\n%s none swap sw 0 0\n' "$file" >> /etc/fstab
        fi
    fi
    printf '%s\n' 'vm.swappiness = 10' > /etc/sysctl.d/99-osduo-frappe.conf
    chmod 0644 /etc/sysctl.d/99-osduo-frappe.conf
    host_cmd sysctl -p /etc/sysctl.d/99-osduo-frappe.conf
}
make_user() {
    host_cmd useradd -m -U -d "$APP_HOME" -s /bin/bash -G sudo -- "$APP_USER"
    chmod 0700 "$APP_HOME"
    passwd "$APP_USER" </dev/tty >/dev/tty 2>/dev/tty
    runuser -u "$APP_USER" -- env -i HOME="$APP_HOME" PATH=/usr/bin:/bin bash -s <<'SH'
set -eu
umask 077
for f in .profile .bashrc; do
    printf '\nexport PATH="$HOME/.local/bin:/opt/osduo-frappe/bin:$PATH"\n' >> "$HOME/$f"
done
SH
    APP_PATH="$APP_HOME/.local/bin:$RUNTIME/bin:/usr/local/bin:/usr/bin:/bin"
}
app_at() {
    local dir=$1; shift
    # shellcheck disable=SC2016
    runuser -u "$APP_USER" -- env -i HOME="$APP_HOME" USER="$APP_USER" LOGNAME="$APP_USER" \
        PATH="$APP_PATH" LANG=C.UTF-8 UV_NO_MODIFY_PATH=1 GIT_TERMINAL_PROMPT=0 \
        bash -c 'umask 077; cd -- "$1" && shift && exec "$@"' bash "$dir" "$@" 9>&-
}
bench() { app_at "$BENCH_DIR" "$APP_HOME/.local/bin/bench" "$@"; }
quiet_bench() { bench "$@" </dev/null >/dev/null 2>&1; }
install_runtimes() {
    local node_base node_archive sha
    install -d -m 0755 "$RUNTIME"/{bin,node,yarn}
    node_base=https://nodejs.org/dist/latest-v$NODE_MAJOR.x
    fetch_https "$node_base/SHASUMS256.txt" -o "$TMP/node-sums"
    node_archive=$(awk -v major="$NODE_MAJOR" '$2 ~ "^node-v"major"\\.[0-9]+\\.[0-9]+-linux-x64\\.tar\\.xz$" {print $2}' "$TMP/node-sums")
    [[ $node_archive =~ ^node-v${NODE_MAJOR}\.[0-9]+\.[0-9]+-linux-x64\.tar\.xz$ ]]
    sha=$(awk -v name="$node_archive" '$2==name {print $1}' "$TMP/node-sums")
    [[ $sha =~ ^[a-f0-9]{64}$ ]]
    local node_version=${node_archive#node-}
    node_version=${node_version%-linux-x64.tar.xz}
    fetch_https "https://nodejs.org/dist/$node_version/$node_archive" -o "$TMP/node.txz"
    printf '%s  %s\n' "$sha" "$TMP/node.txz" | host_cmd sha256sum -c -
    fetch_https "https://registry.npmjs.org/yarn/-/yarn-$YARN_VERSION.tgz" -o "$TMP/yarn.tgz"
    printf '%s  %s\n' "$YARN_SHA" "$TMP/yarn.tgz" | host_cmd sha512sum -c -
    fetch_https "https://github.com/astral-sh/uv/releases/download/$UV_VERSION/uv-x86_64-unknown-linux-gnu.tar.gz" -o "$TMP/uv.tgz"
    printf '%s  %s\n' "$UV_SHA" "$TMP/uv.tgz" | host_cmd sha256sum -c -
    (umask 022; tar --no-same-owner --no-same-permissions -xJf "$TMP/node.txz" --strip-components=1 -C "$RUNTIME/node")
    (umask 022; tar --no-same-owner --no-same-permissions -xzf "$TMP/yarn.tgz" --strip-components=1 -C "$RUNTIME/yarn")
    (umask 022; tar --no-same-owner --no-same-permissions -xzf "$TMP/uv.tgz" --strip-components=1 -C "$RUNTIME/bin")
    local bin
    for bin in node npm npx; do ln -s "../node/bin/$bin" "$RUNTIME/bin/$bin"; done
    ln -s ../yarn/bin/yarn.js "$RUNTIME/bin/yarn"
    app_at "$APP_HOME" uv python install "$PYTHON_SERIES" >> "$LOG" 2>&1
    APP_PYTHON=$(app_at "$APP_HOME" uv python find --managed-python --no-python-downloads "$PYTHON_SERIES")
    [[ $APP_PYTHON == "$APP_HOME/"* ]]
    app_at "$APP_HOME" uv tool install --python "$APP_PYTHON" --with packaging "frappe-bench==$BENCH_VERSION" >> "$LOG" 2>&1
    host_cmd runuser -l "$APP_USER" -c 'command -v bench && bench --version'
}

# Git sends only a matching HTTPS credential request to this read-only helper.
# The helper is passed to Git for ls-remote/clone only, never to package scripts.
write_git_helper() {
    cat > "$TMP/git-credential-osduo" <<'SH'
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
    chmod 0755 "$TMP/git-credential-osduo"
}
write_git_credential() {
    local repo=$1 login=$2
    # GITHUB_PAT is a non-exported shell variable; printf is a Bash builtin.
    (umask 077; set -o noclobber; printf '%s\n' "$repo" "$login" "$GITHUB_PAT" > "$TMP/github.credential")
}
collect_git_credential() {
    local repo=$1 login
    ask login 'GitHub username for this private repository'
    [[ $login =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$ ]] || die 'Invalid GitHub username.'
    read_hidden GITHUB_PAT 'GitHub PAT (Contents read access)'
    [[ $GITHUB_PAT =~ ^[A-Za-z0-9_]{20,255}$ ]] || die 'Invalid GitHub PAT format.'
    write_git_credential "$repo" "$login"
    unset GITHUB_PAT
    chown "$APP_USER" "$TMP/github.credential"
}
git_fetch() {
    local helper=$1; shift
    local -a config=(-c credential.helper= -c credential.useHttpPath=true -c http.followRedirects=false
                     -c http.sslVerify=true -c core.hooksPath=/dev/null -c protocol.file.allow=never)
    [[ -z $helper ]] || config+=(-c "credential.helper=$helper")
    app_at "$APP_HOME" env GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
        timeout 240 git "${config[@]}" "$@"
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
    say "PASS  Verified repository refs and resolved app order: frappe ${ORDER[*]}"
}

configure_database() {
    cat > /etc/mysql/mariadb.conf.d/99-osduo-frappe.cnf <<'CNF'
[mysqld]
bind-address = 127.0.0.1
character-set-server = utf8mb4
collation-server = utf8mb4_unicode_ci
local_infile = 0
CNF
    host_cmd systemctl enable mariadb supervisor
    host_cmd systemctl restart mariadb supervisor
    local result
    result=$(db_root -e 'SELECT VERSION(), @@bind_address, @@port, @@character_set_server, @@collation_server')
    [[ $result == "$DB_SERIES."*$'\t127.0.0.1\t3306\tutf8mb4\tutf8mb4_unicode_ci' ]] ||
        die 'MariaDB runtime version or binding does not match the selected configuration.'
    [[ $(db_root -e "SELECT COUNT(*) FROM information_schema.schemata WHERE schema_name NOT IN ('mysql','information_schema','performance_schema','sys')" ) == 0 ]] ||
        die 'Unexpected non-system database detected. No site was created.'
    DB_SOCKET=$(db_root -e 'SELECT @@socket')
    [[ $DB_SOCKET == /* && -S $DB_SOCKET ]] || die 'MariaDB socket is not available.'
}
init_bench() {
    local rev
    rev=$(remote_revision '' https://github.com/frappe/frappe.git "version-$VERSION") ||
        die 'The Frappe release branch is not accessible.'
    app_at "$APP_HOME" "$APP_HOME/.local/bin/bench" init --no-backups --skip-assets \
        --frappe-path https://github.com/frappe/frappe.git --frappe-branch "version-$VERSION" \
        --python "$APP_PYTHON" "$BENCH_DIR" </dev/null >> "$LOG" 2>&1
    SITE_DIR=$BENCH_DIR/sites/$SITE
    [[ -x $BENCH_DIR/env/bin/python && -x $BENCH_DIR/env/bin/gunicorn ]]
    [[ $(app_at "$BENCH_DIR/apps/frappe" git rev-parse HEAD) == "$rev" ]] ||
        die 'Frappe revision differs from the verified branch revision.'
    [[ $(app_at "$BENCH_DIR/apps/frappe" git symbolic-ref --short HEAD) == "version-$VERSION" ]]
    REV[frappe]=$rev
    local chrome=''
    [[ $PDF != chromium ]] || chrome=/usr/bin/google-chrome-stable
    app_at "$BENCH_DIR" /usr/bin/python3 - "$SOCKET_FILE" "$WEB_WORKERS" "$BACK_WORKERS" "$SITE" "$chrome" <<'PY'
import json, pathlib, sys
socket, web, workers, site, chrome = sys.argv[1:]
p = pathlib.Path("sites/common_site_config.json")
c = json.loads(p.read_text())
c.update(redis_cache="redis://127.0.0.1:13000", redis_queue="redis://127.0.0.1:11000",
         redis_socketio="redis://127.0.0.1:11000", socketio_uds=socket,
         webserver_host="127.0.0.1", webserver_port=8000, gunicorn_workers=int(web),
         background_workers=int(workers), default_site=site)
if chrome:
    c["chromium_path"] = chrome
t = p.with_suffix(".tmp")
t.write_text(json.dumps(c, indent=2) + "\n")
t.chmod(0o600)
t.replace(p)
PY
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
    [[ $(redis-cli -h 127.0.0.1 -p "$1" ping 2>/dev/null) == PONG ]]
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
start_redis() {
    local kind port
    for kind in cache queue; do
        if [[ $kind == cache ]]; then port=13000; else port=11000; fi
        app_at "$BENCH_DIR" mkdir -m 0700 -- "config/redis-$kind"
        # shellcheck disable=SC2016
        app_at "$BENCH_DIR" bash -c 'cat > "config/redis-$1.conf"' bash "$kind" <<CONF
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
        supervisor_program "redis-$kind" "/usr/bin/redis-server $BENCH_DIR/config/redis-$kind.conf" \
            "$BENCH_DIR" 10 30 1
    done > /etc/supervisor/conf.d/osduo-redis.conf
    host_cmd supervisorctl update
    if ! retry 30 1 redis_ready 13000 || ! retry 30 1 redis_ready 11000; then
        die 'Bench Redis is not ready.'
    fi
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
    db_root >/dev/null 2>&1 <<SQL || die 'Could not create temporary MariaDB administrator.'
CREATE USER '$DB_ADMIN'@'localhost' IDENTIFIED BY '$DB_ADMIN_PASSWORD';
GRANT CREATE USER ON *.* TO '$DB_ADMIN'@'localhost';
GRANT ALL PRIVILEGES ON \`$DB_NAME\`.* TO '$DB_ADMIN'@'localhost' WITH GRANT OPTION;
SQL
    printf '[client]\nuser=%s\npassword=%s\nprotocol=socket\nsocket=%s\n' "$DB_ADMIN" "$DB_ADMIN_PASSWORD" "$DB_SOCKET" > "$TMP/maria.cnf"
    unset DB_ADMIN_PASSWORD
    /usr/bin/mariadb --defaults-file="$TMP/maria.cnf" --batch >/dev/null 2>&1 <<SQL ||
CREATE DATABASE \`$DB_NAME\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER '$DB_NAME'@'localhost' IDENTIFIED BY '$SITE_DB_PASSWORD';
GRANT ALL PRIVILEGES ON \`$DB_NAME\`.* TO '$DB_NAME'@'localhost';
SQL
        die 'Temporary MariaDB administrator could not provision the new site database.'
    rm -- "$TMP/maria.cnf"
    drop_db_admin || die 'Could not verify removal of the temporary database administrator.'
    say 'PASS  Temporary database administrator removed and verified.'
}
bootstrap_site() {
    local script
    script=$(cat <<'PY'
import os, sys, tempfile
import frappe
import frappe.database
from frappe.installer import _new_site

site, db, major, temporary, socket = sys.argv[1:]
password = sys.stdin.readline().rstrip("\n")
administrator = sys.stdin.readline().rstrip("\n")
assert password and administrator
os.umask(0o077)

# Upstream's bootstrap SQL import otherwise puts the site password in mysql argv.
# Use the upstream command builder without a password and a short-lived client file.
with tempfile.NamedTemporaryFile(mode="w", dir=temporary, encoding="ascii") as client:
    client.write(f"[client]\npassword={password}\n")
    client.flush()
    original = frappe.database.get_command

    def with_client_file(*args, **kwargs):
        if kwargs.pop("password", None) != password:
            raise RuntimeError("Unexpected bootstrap database client credentials")
        binary, options, name = original(*args, **kwargs)
        return binary, ["--defaults-file=" + client.name, *options], name

    frappe.database.get_command = with_client_file
    extra = {"db_user": db} if major == "16" else {}
    frappe.init(site, new_site=True)
    try:
        _new_site(db_name=db, site=site, db_password=password, admin_password=administrator,
                  db_type="mariadb", db_host="localhost", db_socket=socket, setup_db=False, **extra)
    finally:
        frappe.destroy()
PY
)
    install -d -m 0700 -o "$APP_USER" -g "$APP_USER" "$TMP/bootstrap"
    # No credentials in argv, environment or retained output.
    printf '%s\n' "$SITE_DB_PASSWORD" "$ADMIN_PASSWORD" |
        app_at "$BENCH_DIR/sites" ../env/bin/python -c "$script" "$SITE" "$DB_NAME" "$VERSION" "$TMP/bootstrap" "$DB_SOCKET" \
        >/dev/null 2>&1 || die 'Frappe bootstrap failed; site or database may already exist.'
    unset SITE_DB_PASSWORD ADMIN_PASSWORD
    rm -rf -- "$TMP/bootstrap"
    site_check frappe || die 'Frappe bootstrap did not produce a usable site.'
}
site_check() {
    app_at "$BENCH_DIR/sites" ../env/bin/python - "$SITE" "$DB_NAME" "$DB_SOCKET" "$@" >/dev/null 2>&1 <<'PY'
import json, pathlib, stat, sys
import frappe

site, database, socket, *apps = sys.argv[1:]
path = pathlib.Path(site) / "site_config.json"
assert stat.S_IMODE(path.stat().st_mode) == 0o600 and not path.is_symlink()
config = json.loads(path.read_text())
assert config["db_name"] == database and config.get("db_user", database) == database
assert config["db_type"] == "mariadb" and config["db_host"] == "localhost" and config["db_socket"] == socket
assert config["db_password"]
frappe.init(site)
try:
    frappe.connect()
    assert frappe.db.sql("SELECT DATABASE()")[0][0] == database
    assert frappe.db.exists("User", "Administrator")
    assert set(apps) == set(frappe.get_installed_apps())
finally:
    frappe.destroy()
PY
}

check_app_constraints() {
    local -a paths=("$BENCH_DIR/apps/frappe" frappe)
    local app
    for app in "${ORDER[@]}"; do paths+=("${APP_SOURCE[$app]}" "$app"); done
    app_at "$BENCH_DIR" "$APP_HOME/.local/share/uv/tools/frappe-bench/bin/python" - \
        "$BENCH_DIR/env/bin/python" "${paths[@]}" <<'PY'
import ast, pathlib, subprocess, sys, tomllib
from packaging.specifiers import SpecifierSet

python = subprocess.check_output([sys.argv[1], "-c", "import platform; print(platform.python_version())"], text=True).strip()
versions, specs = {}, {}
for source, name in zip(sys.argv[2::2], sys.argv[3::2], strict=True):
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
    if requires and not SpecifierSet(requires).contains(python):
        sys.exit(f"Python requirement for {path.name} is not satisfied by {python}.")
    specs[path.name] = data.get("tool", {}).get("bench", {}).get("frappe-dependencies", {})
for app, deps in specs.items():
    for dep, required in deps.items():
        name = dep.rsplit("/", 1)[-1].removesuffix(".git").replace("-", "_").lower()
        version = versions.get(name)
        if not version or not SpecifierSet(required).contains(version, prereleases=True):
            sys.exit(f"Unresolved version requirement: {app} needs a compatible {name}.")
PY
}
install_apps() {
    local app expected
    local -a installed=(frappe)
    check_app_constraints || die 'Selected refs do not satisfy declared application constraints.'
    for app in "${ORDER[@]}"; do
        say "Registering $app in Bench."
        app_at "$BENCH_DIR" mv -T -- "${APP_SOURCE[$app]}" "$BENCH_DIR/apps/$app"
        quiet_bench setup requirements "$app" || die "Bench dependency setup failed for $app."
        app_at "$BENCH_DIR" grep -Fxq "$app" sites/apps.txt || die "Bench did not register $app."
        app_at "$BENCH_DIR" env/bin/python -c \
            'import importlib.util,sys; assert importlib.util.find_spec(sys.argv[1])' "$app" >/dev/null 2>&1 ||
            die "Python package $app is not importable in Bench."
        if [[ ${ON_SITE[$app]} == yes ]]; then
            quiet_bench --site "$SITE" install-app "$app" || die "Site installation failed for $app."
            installed+=("$app")
            site_check "${installed[@]}" || die "The site does not report $app installed."
        fi
    done
    app_at "$APP_HOME" rmdir "$IMPORTS"
    app_at "$BENCH_DIR" uv pip check --python "$BENCH_DIR/env/bin/python" >/dev/null 2>&1 ||
        die 'Installed Python dependencies are inconsistent; review the selected app requirements.'
    quiet_bench use "$SITE"
    quiet_bench build --force || die 'Bench asset build failed.'
    quiet_bench --site "$SITE" migrate || die 'Bench migration failed.'
    quiet_bench --site "$SITE" clear-cache
    quiet_bench --site "$SITE" clear-website-cache
    quiet_bench --site "$SITE" enable-scheduler
    EXPECTED_APPS=("${installed[@]}")
    site_check "${EXPECTED_APPS[@]}" || die 'Post-migration site or app validation failed.'
    expected=$(app_at "$BENCH_DIR" find sites/assets/frappe/dist -type f -name '*.css' -print -quit)
    [[ $expected == sites/assets/frappe/dist/* && $expected =~ ^sites/assets/[A-Za-z0-9_./-]+$ ]] ||
        die 'The asset build did not produce a Frappe CSS bundle.'
    ASSET_PATH=${expected#sites}
}

configure_site() {
    local canonical=$1
    app_at "$BENCH_DIR/sites" ../env/bin/python - "$SITE" "$TIMEZONE" "$DEVELOPER" "$canonical" >/dev/null 2>&1 <<'PY'
import sys
import frappe
from frappe.installer import update_site_config

site, zone, developer, canonical = sys.argv[1:]
frappe.init(site)
try:
    for key, value in dict(developer_mode=int(developer), host_name=canonical, pause_scheduler=0).items():
        update_site_config(key, value, validate=False)
    frappe.connect()
    frappe.db.set_single_value("System Settings", "time_zone", zone)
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
}
start_application_services() {
    install -d -m 0755 /var/lib/osduo-frappe
    install -d -m 2750 -o "$APP_USER" -g www-data /var/lib/osduo-frappe/realtime
    cat > "$RUNTIME/socketio.py" <<'PY'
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
    local cli=$APP_HOME/.local/bin/bench
    {
        supervisor_program web "$BENCH_DIR/env/bin/gunicorn -b 127.0.0.1:8000 -w $WEB_WORKERS -t 120 --graceful-timeout 30 --max-requests 2500 --max-requests-jitter 250 --preload frappe.app:application" \
            "$BENCH_DIR/sites" 20 45 1
        supervisor_program socketio "/usr/bin/python3 $RUNTIME/socketio.py $SOCKET_FILE $RUNTIME/bin/node $BENCH_DIR/apps/frappe/socketio.js" \
            "$BENCH_DIR" 30 30 1 0007
        supervisor_program schedule "$cli schedule" "$BENCH_DIR" 40 30 1
        supervisor_program worker-short "$cli worker --queue short,default" "$BENCH_DIR" 40 360 "$BACK_WORKERS"
        supervisor_program worker-long "$cli worker --queue long,default,short" "$BENCH_DIR" 40 1560 "$BACK_WORKERS"
    } > /etc/supervisor/conf.d/osduo-app.conf
    host_cmd supervisorctl update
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
            say 'Existing active UFW: preserving all SSH rules and policies.'
            host_cmd ufw allow 80/tcp comment 'Frappe HTTP'
            [[ $TLS != 2 ]] || host_cmd ufw allow 443/tcp comment 'Frappe HTTPS'
            warn 'Review existing firewall rule order and verify SSH/web reachability from another session.'
        else die 'Could not determine UFW state.'; fi
    fi
    if [[ $BAN == y ]]; then
        install -d -m 0755 /etc/fail2ban/jail.d
        local comma_ports
        comma_ports=$(paste -sd, <<< "$SSH_PORTS")
        if [[ -z $comma_ports ]]; then
            warn 'Fail2ban SSH jail skipped: no SSH listener was found.'
        else
            cat > /etc/fail2ban/jail.d/osduo-sshd.local <<CONF
[sshd]
enabled = true
backend = systemd
port = $comma_ports
banaction = nftables-multiport
maxretry = 6
CONF
            if [[ $SSH_CLIENT_ADDR =~ ^[a-fA-F0-9:.]+$ ]]; then
                printf 'ignoreip = 127.0.0.1/8 ::1 %s\n' "$SSH_CLIENT_ADDR" >> /etc/fail2ban/jail.d/osduo-sshd.local
                warn 'Current administrative SSH client IP excluded from the Fail2ban jail; review this exemption.'
            fi
            host_cmd fail2ban-client -t
            host_cmd systemctl enable fail2ban
            host_cmd systemctl restart fail2ban
        fi
    fi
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
activate_nginx() {
    local scheme=$1 nginx_conf=/etc/nginx/conf.d/10-osduo-frappe.conf
    local old=$TMP/nginx.last
    [[ ! -f $nginx_conf ]] || cp -- "$nginx_conf" "$old"
    render_nginx "$scheme" > "$nginx_conf"
    if ! host_cmd nginx -t || ! host_cmd systemctl enable --now nginx || ! host_cmd systemctl reload nginx; then
        if [[ -f $old ]]; then
            cp -- "$old" "$nginx_conf"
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
    install -d -m 0755 /var/lib/osduo-frappe/acme
    cat > /etc/nginx/conf.d/00-osduo-log-format.conf <<'NGINX'
log_format main '$remote_addr [$time_local] "$request_method $uri $server_protocol" '
                '$status $body_bytes_sent';
NGINX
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
    assert addr.is_global and not addr.is_multicast and records == {addr}
else:
    local = {ip.IPv6Address(a["local"]) for link in json.loads(subprocess.check_output(["ip", "-j", "-6", "addr", "show"]))
             for a in link["addr_info"] if a["family"] == "inet6" and a["scope"] == "global"}
    assert all(a.is_global and not a.is_multicast for a in records) and records <= local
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
    host_cmd certbot certonly --webroot --webroot-path /var/lib/osduo-frappe/acme --cert-name "$SITE" \
        --domain "$SITE" --email "$EMAIL" --non-interactive --agree-tos ||
        die 'Certificate issuance failed. The installer has not enabled HTTPS; check public TCP 80, DNS and Certbot logs.'
    [[ -s /etc/letsencrypt/live/$SITE/fullchain.pem && -s /etc/letsencrypt/live/$SITE/privkey.pem ]] ||
        die 'Certbot did not produce the expected certificate files.'
    activate_nginx https
    retry 10 2 api_ping https || die 'Nginx did not serve a trusted HTTPS API response.'
    configure_site "https://$SITE" || die 'Could not set the canonical HTTPS site URL.'
    quiet_bench --site "$SITE" clear-cache
    install -d -m 0755 /etc/letsencrypt/renewal-hooks/deploy
    cat > /etc/letsencrypt/renewal-hooks/deploy/osduo-nginx <<'SH'
#!/bin/sh
/usr/sbin/nginx -t && /usr/bin/systemctl reload nginx
SH
    chmod 0755 /etc/letsencrypt/renewal-hooks/deploy/osduo-nginx
    host_cmd systemctl enable --now certbot.timer
    host_cmd certbot renew --cert-name "$SITE" --dry-run ||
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
    local port=$1 info protected
    redis_ready "$port" || return 1
    info=$(redis-cli -p "$port" --raw INFO server) || return 1
    protected=$(redis-cli -p "$port" --raw CONFIG GET protected-mode) || return 1
    [[ $info == *"redis_version:$REDIS_MAJOR."* && $protected == $'protected-mode\nyes' ]]
}
validate_supervisor() {
    local status
    status=$(supervisorctl status) || return 1
    awk -v expected="$((5 + 2*BACK_WORKERS))" '
        /^osduo-/ {n++; if ($2!="RUNNING") bad=1}
        END {exit (bad || n!=expected)}
    ' <<< "$status"
}
validate_scheduler() {
    app_at "$BENCH_DIR/sites" ../env/bin/python - "$SITE" "$TIMEZONE" "$DEVELOPER" "$1://$SITE" >/dev/null 2>&1 <<'PY'
import sys
import frappe
from frappe.utils.scheduler import is_scheduler_disabled
site, zone, dev, canonical = sys.argv[1:]
frappe.init(site)
try:
    frappe.connect()
    assert not is_scheduler_disabled() and not frappe.conf.pause_scheduler and not frappe.conf.maintenance_mode
    assert frappe.get_system_settings("time_zone") == zone
    assert frappe.conf.developer_mode == int(dev) and frappe.conf.host_name == canonical
finally:
    frappe.destroy()
PY
}
validate_private() {
    local scheme=$1 probe code internal
    probe=osduo-permission-check-$(openssl rand -hex 12).txt
    # shellcheck disable=SC2016
    app_at "$SITE_DIR" bash -c 'printf "%s\n" "installer permission check" > "private/files/$1"' bash "$probe" || return 1
    code=$(local_get "$scheme" "/private/files/$probe" -o /dev/null -w '%{http_code}' 2>/dev/null) || code=000
    internal=$(local_get "$scheme" "/protected/private/files/$probe" -o /dev/null -w '%{http_code}' 2>/dev/null) || internal=000
    app_at "$SITE_DIR" rm -- "private/files/$probe" || return 1
    [[ $code =~ ^(401|403|404)$ && $internal == 404 ]] &&
        ! runuser -u www-data -- test -r "$SITE_DIR/site_config.json" &&
        ! runuser -u www-data -- test -r "$BENCH_DIR/sites/common_site_config.json"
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
validate_pdf() {
    if [[ $PDF == wkhtmltopdf ]]; then
        [[ $(wkhtmltopdf --version) == *'with patched qt'* ]]
    else
        app_at "$BENCH_DIR/sites" ../env/bin/python -c \
            'from frappe.utils.print_utils import setup_chromium; assert setup_chromium() == "/usr/bin/google-chrome-stable"' \
            >/dev/null 2>&1 && app_at "$BENCH_DIR" google-chrome-stable --version >/dev/null 2>&1
    fi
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
        systemctl is-active --quiet fail2ban && systemctl is-enabled --quiet fail2ban &&
            fail2ban-client status sshd >/dev/null 2>&1 || return 1
    fi
}
validate_database() {
    local version
    version=$(db_root -e 'SELECT VERSION()') || return 1
    [[ $version == "$DB_SERIES."* ]]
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
    phase 'Consolidated installation validation'
    check 'Python, Node.js, Yarn, Bench and uv versions' validate_versions
    check 'Bench on PATH after a fresh login' host_cmd runuser -l "$APP_USER" -c 'command -v bench && bench --version'
    check 'Application revisions, refs and clean Git remotes' validate_revisions
    check 'Site permissions, MariaDB access and exact installed app list' site_check "${EXPECTED_APPS[@]}"
    check 'MariaDB socket root access and expected release series' validate_database
    check 'Redis cache version, protection and PING' validate_redis 13000
    check 'Redis queue version, protection and PING' validate_redis 11000
    check 'Supervisor processes running' retry 20 2 validate_supervisor
    check 'Nginx configuration' host_cmd nginx -t
    check 'Gunicorn direct API ping' direct_ping
    check "$scheme API ping" retry 10 2 api_ping "$scheme"
    if [[ $TLS == 2 ]]; then check 'HTTP redirects to canonical HTTPS' validate_redirect; fi
    check 'Static asset served by Nginx' local_get "$scheme" "$ASSET_PATH" --fail -o /dev/null
    check 'Anonymous private file denied and site config inaccessible to Nginx' validate_private "$scheme"
    check 'Socket.IO polling and WebSocket upgrade' retry 3 2 validate_socket "$scheme"
    check 'Cross-origin Socket.IO request rejected' validate_untrusted_origin "$scheme"
    check 'PDF runtime available' validate_pdf
    check 'Scheduler, timezone, developer mode and canonical URL' validate_scheduler "$scheme"
    check 'Service startup enabled and active' validate_services
    check 'Backend TCP listeners only on loopback' validate_bindings
    if [[ $FIREWALL == y ]]; then
        check 'UFW active' validate_firewall
        host_cmd ufw status verbose
    else
        warn 'Installer did not configure UFW; ensure equivalent network restrictions.'
    fi
    check 'Temporary credential artifacts and package service policy removed' temporary_clean
    say '      Actual listeners, filesystem and memory use:'
    for report in 'ss -lnt' 'getconf _NPROCESSORS_ONLN' 'uptime' 'df -h / /home /var' 'free -h' 'swapon --show'; do
        bash -c "$report" | tee -a "$LOG"
    done
    cpu_sample | tee -a "$LOG"
    say 'MANUAL  Browser login and authenticated realtime; PDF rendering; private attachment access as an authorized user.'
    say 'MANUAL  Reboot persistence, remote SSH/firewall reachability and browser trust from an external client.'
    say "Report: $FAILURES failed, $WARNINGS warning(s). Restricted log: $LOG"
    (( FAILURES == 0 )) || die 'One or more acceptance checks failed.'
    say "Installation checks passed. Open $scheme://$SITE; sign in as Administrator."
}
temporary_clean() {
    [[ -z $DB_ADMIN && ! -e $TMP/maria.cnf && ! -e $TMP/github.credential && ! -e $TMP/git-credential-osduo &&
        ! -e $TMP/bootstrap && ! ${ADMIN_PASSWORD+set} && ! ${GITHUB_PAT+set} &&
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
main() {
    local plan=no override='' confirmation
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
        (( EUID == 0 )) || die 'Run the installer with sudo on the target server.'
        [[ -t 0 && -t 1 && -t 2 ]] || die 'Installation requires an interactive terminal; do not pipe the script into Bash.'
        trap cleanup EXIT
        trap 'exit 130' INT
        trap 'exit 143' TERM
        trap 'exit 129' HUP
        trap 'say "FAIL  $STEP, near installer line $LINENO. See the restricted log if available."' ERR
    fi
    resources
    collect
    summary
    [[ $plan != yes ]] || return 0
    phase 'Read-only host preflight'
    preflight
    ask confirmation 'Type INSTALL to confirm this is a clean dedicated server, and you trust the selected app code'
    [[ $confirmation == INSTALL ]] || { say 'Cancelled; no installation changes made.'; return 0; }
    get_password ADMIN_PASSWORD 'Frappe Administrator password'
    exec 9>/run/osduo-frappe.lock
    flock -n 9 || die 'Another OSDuo installation is running.'
    preflight
    start_log
    phase 'Signed APT packages and release-specific compatibility'
    package_setup
    if [[ $TLS == 2 ]]; then
        phase 'Read-only public DNS check'
        validate_dns || die 'Set the expected public A record and remove any unreachable AAAA records before provisioning HTTPS.'
    fi
    phase 'Swap, timezone and Linux application account'
    prepare_swap
    host_cmd timedatectl set-timezone "$TIMEZONE"
    make_user
    phase 'Isolated verified Node.js, Yarn, uv and managed Python'
    install_runtimes
    phase 'GitHub refs, application identity and dependencies'
    prepare_app_repos
    phase 'MariaDB configuration and Frappe Bench initialization'
    configure_database
    init_bench
    phase 'Start Bench-managed Redis before site or app initialization'
    start_redis
    phase 'Create MariaDB database and bootstrap Frappe site'
    create_database
    bootstrap_site
    configure_site "http://$SITE" || die 'Could not set initial site configuration.'
    phase 'Install apps, build assets and migrate'
    install_apps
    phase 'Configure least-privilege Nginx permissions and Supervisor processes'
    configure_permissions
    start_application_services
    retry 30 2 direct_ping || die 'Gunicorn never returned a Frappe ping on loopback.'
    phase 'Firewall and SSH ban policy'
    configure_firewall
    phase 'Nginx HTTP virtual host'
    start_nginx
    retry 15 2 api_ping http || die 'HTTP did not return a Frappe ping through Nginx.'
    if [[ $TLS == 2 ]]; then
        phase 'Public DNS, Let'\''s Encrypt HTTPS and renewal'
        provision_https
    fi
    finish_validation
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
