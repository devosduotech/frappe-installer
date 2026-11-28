"""Exercise shipped bootstrap code with fixture layers and optional upstream bodies."""

import ast
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import textwrap
from types import SimpleNamespace
from unittest.mock import patch
from urllib.parse import urljoin, urlsplit


installer, work = map(Path, sys.argv[1:3])
upstream = Path(sys.argv[3]) if len(sys.argv) == 4 else None
program = subprocess.check_output(
    ["bash", "-c", 'source "$1"; bootstrap_program', "fixture", str(installer)], text=True
)
password, administrator = "ab" * 32, "Fixture administrator password"
compile(program, "<installer-bootstrap>", "exec")
compile(subprocess.check_output(
    ["bash", "-c", 'source "$1"; pdf_probe_program', "fixture", str(installer)], text=True
), "<installer-pdf-probe>", "exec")


def function_body(path, name):
    tree = ast.parse(path.read_text())
    return ast.unparse(next(node for node in tree.body if isinstance(node, ast.FunctionDef) and node.name == name))


def fixture_installer(major):
    user_arg = ", db_user=None" if major == "16" else ""
    return textwrap.dedent(f"""\
        def _new_site(db_name, site, db_password, admin_password, db_type,
                      db_host, db_socket, setup_db{user_arg}, install_apps=None):
            make_site_dirs()
            install_db(db_name=db_name, setup=setup_db, db_password=db_password,
                       admin_password=admin_password, db_socket=db_socket,
                       db_type=db_type, db_host=db_host, db_user={'db_user' if user_arg else 'None'})
            for app in ["frappe"] + list(install_apps):
                install_app(app)
            scheduler.toggle_scheduler(False)
            frappe.db.commit()
        """)


def fixture_builder(major):
    args = ("host=None, port=None, user=None, password=None, db_name=None, extra=None, dump=False, socket=None"
            if major == "15" else
            "socket=None, host=None, port=None, user=None, password=None, db_name=None, extra=None, dump=False")
    return (f"def get_command({args}):\n"
            "    args = [f'--user={user}', f'--socket={socket}', db_name]\n"
            "    if password:\n"
            "        args.insert(0, f'--password={password}')\n"
            "    return '/usr/bin/mariadb', args, 'mariadb'\n")


fixture = '''
import contextlib, json, os, pathlib, sys, types
from unittest.mock import patch

major, scenario, before = sys.argv[3], os.environ["SCENARIO"], os.environ["BEFORE"] == "yes"
site, db, sock = sys.argv[1], sys.argv[2], sys.argv[5]
frappe = types.ModuleType("frappe")
frappe.__path__ = []
frappe.__version__ = major + ".0.0"
frappe.conf = types.SimpleNamespace(db_type="mariadb", get=lambda key: None)
frappe.flags = types.SimpleNamespace()
frappe.init = lambda site, new_site=False: None
frappe.connect = frappe.destroy = lambda: None
frappe.get_installed_apps = lambda: list(apps)
module = types.ModuleType("frappe.installer")
database = types.ModuleType("frappe.database")
frappe.database = database
utils = types.ModuleType("frappe.utils")
scheduler = types.SimpleNamespace(
    toggle_scheduler=lambda value: state.update(enabled=value),
    is_scheduler_disabled=lambda **kwargs: not state["enabled"])
utils.scheduler = scheduler
frappe.utils = utils
password_module = types.ModuleType("frappe.utils.password")
password_module.check_password = lambda user, password: user if password == state.get("admin") else None
sys.modules.update({"frappe": frappe, "frappe.installer": module, "frappe.database": database,
                    "frappe.utils": utils, "frappe.utils.password": password_module,
                    "frappe.utils.scheduler": scheduler})
apps = []
tables = set()
state = {"enabled": False}
frappe.db = types.SimpleNamespace(sql=lambda sql: [(db, db + "@localhost")], get_tables=lambda: list(tables),
    get_value=lambda *a: 0 if scenario == "missing-admin" else 1, commit=lambda: None)

def make_site_dirs():
    pathlib.Path(site).mkdir(mode=0o700)

def install_db(**options):
    if options["setup"] is not False or options.get("db_user") != (db if major == "16" else None):
        raise AssertionError("unexpected setup/user contract")
    if options.get("force") or options.get("reinstall"):
        raise AssertionError("destructive site setup")
    db_password = options["db_password"]
    args = dict(user=db, socket=sock, db_name=db, password=db_password)
    if scenario == "bad-wrapper":
        args["user"] = "root"
    if scenario == "positional":
        values = tuple((args.get(k) if k != "dump" else False)
                       for k in inspect.signature(original).parameters)
        binary, argv, _ = database.get_command(*values)
    else:
        binary, argv, _ = database.get_command(**args)
    if not argv[0].startswith("--defaults-file=") or db_password in repr(argv):
        raise AssertionError("credential in argv")
    client = pathlib.Path(argv[0].split("=", 1)[1])
    if (client.stat().st_mode & 0o777) != 0o600 or "password=" + db_password not in client.read_text():
        raise AssertionError("unsafe client defaults")
    state["admin"] = options["admin_password"]
    path = pathlib.Path(site) / "site_config.json"
    path.write_text(json.dumps(dict(db_name=db, db_user=db, db_host="localhost",
                                   db_socket=sock, db_password=db_password, db_type="mariadb")))
    tables.update({"tabDefaultValue", "tabDocType", "tabSingles", "__Auth", "__global_search", "__UserSettings"})
    if scenario == "failure":
        # Deliberately put credentials on descriptors, exception text, and locals.
        for fd in (1, 2):
            os.write(fd, (db_password + state["admin"] + " https://github.com/org/private-repo\\n").encode())
        raise TypeError(db_password + state["admin"])

def install_app(app, **kwargs):
    if scenario == "incomplete":
        return
    tables.update({"tabUser", "tabRole", "tabScheduled Job Type"})
    if scenario != "missing-app":
        apps.append(app)

def load(module, filename, source, extra):
    module.__dict__.update(extra)
    exec(compile(source, filename, "exec"), module.__dict__)

load(database, "database.py", DATA_SOURCE,
     {"which": lambda name: "/usr/bin/mariadb" if name == "mariadb" else None})
original = database.get_command
load(module, "installer.py", INSTALL_SOURCE, {
    "os": os, "sys": sys, "frappe": frappe, "install_db": install_db, "install_app": install_app,
    "_is_scheduler_enabled": lambda site: False, "make_site_dirs": make_site_dirs,
    "filelock": lambda *args, **kwargs: contextlib.nullcontext(),
    "clear_site_locks": lambda: None, "scheduler": scheduler,
})
if before:  # Reproduce the missing argument without creating a real database.
    original_site = module._new_site
    @__import__("functools").wraps(original_site)
    def omit(*args, **kwargs):
        del kwargs["install_apps"]
        return original_site(*args, **kwargs)
    module._new_site = omit
'''

for major in ("15", "16"):
    if upstream:
        install_source = function_body(upstream / f"{major}-installer.py", "_new_site")
        data_source = function_body(upstream / f"{major}-database.py", "get_command")
    else:
        install_source, data_source = fixture_installer(major), fixture_builder(major)
    test = program.replace("guarded(bootstrap)", (
        "import inspect\n"
        f"INSTALL_SOURCE = {install_source!r}\nDATA_SOURCE = {data_source!r}\n"
        + fixture + "\nguarded(bootstrap)\n"
    ))
    scenarios = {"success": None, "positional": None, "failure": "TypeError", "bad-wrapper": "unexpected_bootstrap_database_client_arguments",
                 "incomplete": "incomplete_frappe_schema", "missing-admin": "administrator_missing_or_disabled",
                 "missing-app": "unexpected_installed_apps"}
    if upstream and major == "15":
        scenarios["missing-install-apps"] = "TypeError"
    for name, expected in scenarios.items():
        with tempfile.TemporaryDirectory(dir=work) as directory:
            base = Path(directory)
            os.chmod(base, 0o700)
            (base / "private").mkdir(mode=0o700)
            (base / "common_site_config.json").touch(mode=0o600)
            invoked = subprocess.run(
                [sys.executable, "-c", test, "fixture.example.org", "fixturedb", major,
                 str(base / "private"), "/fixture/mariadb.sock"],
                input=password + "\n" + administrator + "\n", cwd=base, text=True,
                capture_output=True, env=dict(os.environ, SCENARIO=name, BEFORE="yes" if name == "missing-install-apps" else "no"),
                timeout=15,
            )
            text = invoked.stdout + invoked.stderr
            assert (invoked.returncode == 0) == (expected is None), (major, name, text)
            if expected:
                assert expected in text and "OSDUO frame " in text, (major, name, text)
            assert password not in text and administrator not in text and "private-repo" not in text
            assert not list((base / "private").iterdir()), (major, name)
            if name == "missing-install-apps":
                assert (base / "fixture.example.org/site_config.json").is_file()
print("PASS:", "upstream _new_site/get_command source compatibility (stubbed DB)" if upstream else
      "v15/v16 bootstrap fixtures, schema/account/app checks, credential isolation and failure diagnostics")

if upstream and (upstream / "bench-reload.py").is_file():
    def reject_command(*_args, **_kwargs):
        raise AssertionError("Bench attempted to contact Supervisor")

    common = dict(os=os, which=lambda name: "/usr/bin/" + name, get_cmd_output=reject_command)
    exec(function_body(upstream / "bench-reload.py", "restart_supervisor_processes"), common)
    with patch.dict(os.environ, {"FRAPPE_DOCKER_BUILD": "1"}):
        common["restart_supervisor_processes"]()
    print("PASS: Bench 5.31.1 upstream reload guard")

if upstream and all((upstream / f"{major}-url.py").is_file() for major in (15, 16)):
    for major in (15, 16):
        conf = SimpleNamespace(host_name=None, http_port=None, webserver_port=8000,
                               restart_supervisor_on_update=False, restart_systemd_on_update=False,
                               developer_mode=major == 16)
        frappe = SimpleNamespace(conf=conf, local=SimpleNamespace(conf=conf))
        ns = dict(frappe=frappe, urljoin=urljoin, url_contains_port=lambda url: urlsplit(url).port is not None)
        exec(function_body(upstream / f"{major}-url.py", "get_url"), ns)
        for scheme in ("http", "https"):
            canonical = f"{scheme}://fixture.example.org"
            conf.host_name = canonical
            conf.restart_supervisor_on_update = False
            assert ns["get_url"]() == canonical + ":8000", major
            conf.restart_supervisor_on_update = True
            assert ns["get_url"]() == canonical, major
            assert ns["get_url"]("/assets/print.css") == canonical + "/assets/print.css", major
    print("PASS: Upstream v15/v16 effective HTTP/HTTPS URL with and without Supervisor mode")
