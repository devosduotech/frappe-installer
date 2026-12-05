#!/usr/bin/env bash
# Exercises the installer's real uv invocation with offline, locally built fixtures.
# shellcheck disable=SC2030,SC2031,SC2034,SC1091
set -Eeuo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
uv_bin=${OSDUO_TEST_UV:-$(command -v uv)}
[[ -x $uv_bin ]] || { echo 'The dependency tests require uv (set OSDUO_TEST_UV to its absolute path).' >&2; exit 1; }
WORK=$1
mkdir -p "$WORK"
WORK=$(cd -- "$WORK" && pwd)
py=${OSDUO_TEST_PYTHON:-/usr/bin/python3}
series=$("$py" -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")')
python_range=">=$series,<3.$("$py" -c 'import sys; print(sys.version_info.minor + 1)')"
python3 "$ROOT/tests/dependency_fixture.py" "$WORK" "$python_range"

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
git -C "$WORK/git-source" init -q
git -C "$WORK/git-source" add .
git -C "$WORK/git-source" -c core.hooksPath=/dev/null -c user.name=Fixture \
    -c user.email=fixture@example.invalid commit -qm fixture

source "$ROOT/install.sh"
BENCH_DIR=$WORK/bench RUNTIME=$WORK/runtime LOG=$WORK/dependencies.log
INSTALLED_PYTHON=$("$py" -c 'import platform; print(platform.python_version())')
mkdir -p "$RUNTIME/bin"
ln -s "$uv_bin" "$RUNTIME/bin/uv"
export UV_NO_INDEX=1 UV_FIND_LINKS=$WORK/wheels UV_CACHE_DIR=$WORK/cache UV_OFFLINE=1
export GIT_ALLOW_PROTOCOL=file
provision_at() { (cd "$1"; shift 2; "$@"); }
"$uv_bin" venv --python "$py" "$BENCH_DIR/env"
declare -A ON_SITE=([erpnext]=yes [hrms]=yes [custom_reports]=yes [custom_connector]=no)
declare -A REV=()
ORDER=(erpnext hrms custom_reports custom_connector)
for app in frappe "${ORDER[@]}"; do REV[$app]=0123456789abcdef0123456789abcdef01234567; done
resolve_python_dependencies
dependency_check
validate_editable_sources
actual_uv=$("$uv_bin" --version)
actual_uv=${actual_uv#uv }
actual_uv=${actual_uv%% *}
inventory_apps record "$actual_uv" "$BENCH_VERSION" > "$WORK/inventory.json"
python3 - "$WORK/inventory.json" "$actual_uv" <<'PY'
import json, sys
record = json.load(open(sys.argv[1]))
rows = {p["name"]: p for p in record["packages"]}
assert record["installer"] == "1.0.0-rc.9" and record["uv"] == sys.argv[2]
assert rows["holidays"]["version"] == "0.109"
assert rows["python-dateutil"]["version"] == "2.9.0.post0"
assert rows["frappe"]["source"] == "local-editable"
assert rows["frappe-flow"]["source"] == "local-editable" and rows["frappe-flow"]["version"] == "1.0.0"
assert rows["fixture-git"]["source"] == "vcs" and len(rows["fixture-git"]["git_revision"]) == 40
assert "linux-only" in rows and "unavailable" not in rows
assert [(a["name"], a["scope"]) for a in record["applications"]] == [
    ("frappe", "site"), ("erpnext", "site"), ("hrms", "site"),
    ("custom_reports", "site"), ("custom_connector", "bench")]
assert "file:" not in str(record) and "://" not in str(record)
PY

# Inventory must never copy URLs, user info, paths, ref text or credential values.
git_direct=$(find "$BENCH_DIR/env" -path '*/fixture_git-*.dist-info/direct_url.json' -print -quit)
python3 - "$git_direct" <<'PY'
import json, pathlib, sys
p = pathlib.Path(sys.argv[1])
data = json.loads(p.read_text())
data["url"] = "https://testuser:ghp_DO_NOT_RETAIN@private.example.invalid/owner/repo"
data["vcs_info"]["requested_revision"] = "secret-branch"
p.write_text(json.dumps(data))
PY
inventory_apps record "$actual_uv" "$BENCH_VERSION" > "$WORK/inventory-after.json"
cmp "$WORK/inventory.json" "$WORK/inventory-after.json"

# A same-version wheel can pass a dependency check but violate the local source.
flow_direct=$(find "$BENCH_DIR/env" -path '*/frappe_flow-*.dist-info/direct_url.json' -print -quit)
mv "$flow_direct" "$WORK/flow-source.json"
dependency_check
if validate_editable_sources; then
    echo 'Editable-source validation accepted a substituted source.' >&2; exit 1
fi
mv "$WORK/flow-source.json" "$flow_direct"
validate_editable_sources

# Resolve negative cases without changing prior app selection.
if (ORDER+=(incompatible); resolve_python_dependencies); then
    echo 'Unsatisfiable combined dependency fixture unexpectedly succeeded.' >&2; exit 1
fi
grep -Fq 'Resolver found no compatible dependency set' "$LOG"
grep -Eq 'Dependency diagnostic: .*holidays.*(depends on|requires).*python-dateutil' "$LOG"
grep -Fq 'frappe==1.0.0 depends on python-dateutil<3.' "$LOG"
dependency_check
if (ORDER+=(wrong_python); resolve_python_dependencies); then
    echo 'A Python-version-incompatible app unexpectedly resolved.' >&2; exit 1
fi
grep -Fq "Python $INSTALLED_PYTHON does not satisfy Python>=99." "$LOG"
dependency_check

# Model later package drift even after registration and the initial successful check.
"$uv_bin" pip install --python "$BENCH_DIR/env/bin/python" 'holidays==0.110'
install_bench_command() { touch "$WORK/unexpected-site-hook"; }
if (install_apps); then
    echo 'Site install accepted an inconsistent environment.' >&2; exit 1
fi
[[ ! -e $WORK/unexpected-site-hook ]]
grep -Fq 'frappe requires python-dateutil<3; installed 4.0.0.' "$LOG"
grep -Fq 'botocore requires python-dateutil>=2.1,<3; installed 4.0.0.' "$LOG" ||
    grep -Fq 'botocore requires python-dateutil<3,>=2.1; installed 4.0.0.' "$LOG"

dependency_diagnostics > "$WORK/redaction" <<'UV'
  × No solution found when resolving dependencies:
  ╰─▶ Because holidays==0.110 depends on python-dateutil>=4,<5 and frappe depends on python-dateutil<3, the requirements are unsatisfiable.
The package `frappe` requires `python-dateutil~=2.9.0.post0`, but `4.0.0` is installed
The package `a` requires `b>=1`, but it's not installed
error: Failed to fetch https://login:ghp_DO_NOT_RETAIN@private.example.invalid/owner/repository
Because ghp_DO_NOT_RETAIN depends on python-dateutil>=4, this is a credential
Because private depends on https://user:pw@private.example.invalid/owner/repository
Traceback detail: path=/run/temporary-auth github_pat_DO_NOT_RETAIN SQLPassword=DEMO
UV
grep -Fq 'holidays==0.110 depends on python-dateutil>=4,<5' "$WORK/redaction"
grep -Fq 'frappe requires python-dateutil~=2.9.0.post0; installed 4.0.0.' "$WORK/redaction"
grep -Fq 'a requires b>=1; not installed.' "$WORK/redaction"
grep -Fq 'A source fetch failed' "$WORK/redaction"
if grep -Eq 'DO_NOT_RETAIN|private\.example|repository|SQLPassword|temporary-auth' "$WORK/redaction"; then
    echo 'A dependency diagnostic leaked a credential or private source.' >&2; exit 1
fi
app_line='OSDUO app erpnext requires frappe >=16.60.0,<17.0.0'
[[ $(app_constraint_diagnostics <<< "$app_line") == "$app_line" ]]
[[ -z $(safe_diagnostics <<< "$app_line") ]]
echo "PASS: Offline combined dependency resolution, Python $series, editables, Git, markers, drift, redaction and inventory"
