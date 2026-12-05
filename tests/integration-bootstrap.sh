#!/usr/bin/env bash
# Run only in a disposable, prepared Ubuntu container. No ports are published.
# Variables are read by the installer, which is linted separately.
# shellcheck disable=SC2034,SC1091
set -Eeuo pipefail
[[ -f /.dockerenv && $EUID == 0 ]] || { echo 'Run inside a disposable Docker container as root.' >&2; exit 2; }
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=install.sh
source "$ROOT/install.sh"
detect_host
VERSION=${1:-15}
PROFILE=${2:-1}
[[ $PROFILE == 1 || $PROFILE == 3 || $PROFILE == 5 ]] || exit 2
supported_host "$OS_ID" "$OS_VERSION" "$ARCH"
set_versions "$VERSION" "$OS_VERSION"
APP_USER=frappe APP_HOME=/home/frappe BENCH_DIR=/home/frappe/frappe-bench
APP_PATH="$APP_HOME/.local/bin:$RUNTIME/bin:/usr/local/bin:/usr/bin:/bin"
SITE=frappe.example.org WEB_WORKERS=2 BACK_WORKERS=1 TIMEZONE=Etc/UTC DEVELOPER=0 TLS=1
[[ ! -e $BENCH_DIR && ! -e $RUNTIME && ! -e /var/log/osduo-frappe ]] || exit 2
TARGET=$OS_VERSION
trap cleanup EXIT
trap 'exit 143' TERM
start_log
cat >> "$APP_HOME/.profile" <<'SH'
export PATH="$HOME/.local/bin:/opt/osduo-frappe/bin:$PATH"
SH
chmod 0700 "$APP_HOME"
stage 6
if [[ ${OSDUO_TEST_DEPENDENCIES_ONLY:-no} != yes ]]; then validate_pdf_runtime; fi
install_runtimes
stage 7
standard_matrix
case $PROFILE in
    3) add_standard hrms ;;
    5) add_standard hrms; add_standard india_compliance ;;
esac
prepare_app_repos
if [[ ${OSDUO_TEST_DEPENDENCIES_ONLY:-no} == yes ]]; then
    stage 9
    init_bench
    validate_revisions
    write_dependency_record
    [[ $(stat -c '%U:%G:%a' "${LOG%/*}/python-dependencies.json") == root:root:600 ]]
    jq '{python, uv, bench, applications, packages: (.packages | length)}' "${LOG%/*}/python-dependencies.json"
    pass 'Bench and combined dependencies verified before site/database provisioning.'
    exit 0
fi

# Containers have no systemd. Run the packaged services directly, inside this
# container only, and retain the installer's normal DB and Redis checks.
stage 8
write_mariadb_config
readable_by mysql "$DB_CONFIG"
install -d -m 0755 -o mysql -g mysql /run/mysqld
/usr/sbin/mariadbd --user=mysql >>"$LOG" 2>&1 &
/usr/bin/supervisord -c /etc/supervisor/supervisord.conf
retry 20 1 db_root -e 'SELECT 1'
validate_database before-site
stage 9
init_bench
stage 10
start_redis
create_database
ADMIN_PASSWORD=$(openssl rand -hex 24)
fixture_password=$SITE_DB_PASSWORD fixture_admin=$ADMIN_PASSWORD
fixture_logs_clean() {
    printf '%s\n%s\n' "$fixture_password" "$fixture_admin" |
        /usr/bin/python3 -c '
import pathlib, sys
values = sys.stdin.read().splitlines()
logs = [pathlib.Path(sys.argv[1]), *pathlib.Path(sys.argv[2]).glob("*.log*")]
sys.exit(any(value in log.read_text(errors="replace") for log in logs for value in values))
' "$LOG" "$BENCH_DIR/logs"
}
if [[ ${OSDUO_TEST_BOOTSTRAP_FAILURE:-no} == yes ]]; then
    # Make the app connection fail against a nonexistent test identity.
    # No existing database or site is changed. Only the temporary client is removed.
    rc=0
    (DB_NAME=osduo_nonexistent_fixture; bootstrap_site) || rc=$?
    [[ $rc == 1 && ! -e $TMP/bootstrap && ! -e $TMP/bootstrap.diagnostic ]]
    grep -Eq '^OSDUO (exception|frame) ' "$LOG"
    [[ $(db_root -e "SELECT COUNT(*) FROM mysql.global_priv WHERE User LIKE 'osduoprov%'") == 0 ]]
    fixture_logs_clean
    unset SITE_DB_PASSWORD ADMIN_PASSWORD fixture_password fixture_admin
    temporary_clean
    pass 'Real bootstrap fault yielded diagnostics and removed temporary credentials.'
    exit 0
fi
bootstrap_site
fixture_logs_clean
unset fixture_password fixture_admin
site_check frappe
no_bench_service_commands() {
    if grep -Eq '(^|[[:space:]])(sudo[[:space:]]+)?(/usr/bin/)?(supervisorctl|systemctl)[[:space:]]+(start|stop|restart|reload)([[:space:]]|$)' \
        "$BENCH_DIR/logs/bench.log"; then
        die 'Bench attempted a privileged service operation during provisioning.'
    fi
}
no_bench_service_commands
configure_site "http://$SITE"
if [[ ${OSDUO_TEST_FULL:-no} == yes ]]; then
    stage 11
    install_apps
    no_bench_service_commands
    stage 12
    configure_permissions
    start_application_services
    retry 30 2 direct_ping || die 'Integration: Gunicorn did not respond.'
    enable_supervisor_mode
    retry 15 2 validate_supervisor || die 'Integration: Supervisor process set did not become ready.'
    # Use the real generated fragments; activate Nginx directly instead of systemd.
    stage 13
    TLS=1
    write_nginx_log_config /etc/nginx/conf.d/00-osduo-log-format.conf
    write_nginx_site_config http /etc/nginx/conf.d/10-osduo-frappe.conf
    rm -f /etc/nginx/sites-enabled/default
    nginx -t
    nginx
    retry 15 2 api_ping http || die 'Integration: Nginx did not serve the site.'
    local_get http "$ASSET_PATH" --fail -o /dev/null
    validate_public_file http
    validate_private http
    validate_socket_permissions
    validate_socket http
    validate_untrusted_origin http
    validate_scheduler http
    validate_pdf_runtime
    validate_service_path
    validate_pdf_render http
    validate_backup_privacy http
    validate_bindings
    [[ -z $(find "$SITE_DIR/public/files" -maxdepth 1 -name 'osduo-pdf-*.css' -print -quit) ]]
    pass 'Native PDF, canonical resources, runtime PATH and backup protection verified.'
    if [[ $PROFILE != 1 ]]; then
        diagnostic_cmd 'ERPNext standard document PDF' provision_at "$BENCH_DIR/sites" 3m \
            ../env/bin/python - "$SITE" <<'PY'
import sys
from io import BytesIO
import frappe
from pypdf import PdfReader

frappe.init(sys.argv[1])
try:
    frappe.connect()
    frappe.set_user("Administrator")
    marker = "OSDuo Fixture Item Group"
    # An unsaved document avoids depending on company setup or leaving test records.
    doc = frappe.get_doc({"doctype": "Item Group", "name": marker, "item_group_name": marker, "is_group": 1})
    content = frappe.get_print(doc.doctype, doc.name, doc=doc, print_format="Standard", as_pdf=True)
    assert content.startswith(b"%PDF-")
    pages = PdfReader(BytesIO(content)).pages
    assert pages and marker in " ".join(" ".join((p.extract_text() or "").split()) for p in pages)
finally:
    frappe.destroy()
PY
        pass 'ERPNext standard document PDF verified.'
    fi
    if [[ ${OSDUO_TEST_ADMIN:-no} == yes ]]; then
        python3 "$ROOT/tests/integration-admin.py" "$BENCH_DIR" "$SITE"
        retry 15 2 api_ping http
    fi
fi
temporary_clean
pass 'Disposable container integration completed.'
