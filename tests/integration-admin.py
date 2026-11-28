"""Exercise stock Bench with password-authenticated sudo on a disposable site."""
import errno
import os
from pathlib import Path
import pty
import re
import secrets
import select
import signal
import subprocess
import sys
import time

assert os.geteuid() == 0 and os.path.isfile("/.dockerenv")
bench, site = sys.argv[1:]
assert bench == "/home/frappe/frappe-bench" and site == "frappe.example.org"
password = secrets.token_hex(24).encode()
subprocess.run(["chpasswd"], input=b"frappe:" + password + b"\n", check=True)


def service_pids():
    output = subprocess.check_output(["supervisorctl", "status"], text=True)
    return dict(re.findall(r"^(frappe-bench-\S+)\s+RUNNING\s+pid (\d+),", output, re.M))


def restart(web_only):
    child, fd = pty.fork()
    if child == 0:
        os.execvp("runuser", [
            "runuser", "--pty", "-l", "frappe", "-c",
            'cd "$HOME/frappe-bench" && sudo -k && sudo -p "OSDuo test password: " -v && bench restart'
            + (" --web" if web_only else ""),
        ])
    try:
        prompt = b"OSDuo test password: "
        transcript = b""
        replied = False
        deadline = time.monotonic() + 150
        while time.monotonic() < deadline:
            if not select.select([fd], [], [], 1)[0]:
                continue
            try:
                block = os.read(fd, 4096)
            except OSError as exc:
                if exc.errno != errno.EIO:
                    raise
                break
            if not block:
                break
            transcript += block
            if not replied and prompt in transcript:
                os.write(fd, password + b"\n")
                replied = True
        else:
            os.kill(child, signal.SIGKILL)
            raise TimeoutError("Bench restart did not finish")
        _, status = os.waitpid(child, 0)
        if not replied or status != 0:
            detail = transcript.replace(password, b"[redacted]").decode(errors="replace")
            raise RuntimeError(f"Bench restart or sudo authentication failed (status {status}): {detail}")
    finally:
        os.close(fd)


try:
    before = service_pids()
    assert len(before) == 7
    for web_only in (True, False):
        restart(web_only)
        after = service_pids()
        assert after.keys() == before.keys()
        for name in before:
            expected = "-web:" in name or (not web_only and "-workers:" in name)
            assert (before[name] != after[name]) == expected, name
        before = after
    print("Stock bench restart and --web changed exactly the expected process groups.")
finally:
    subprocess.run(["passwd", "-l", "frappe"], check=True, stdout=subprocess.DEVNULL)

subprocess.run(["runuser", "-l", "frappe", "-c",
                'cd "$HOME/frappe-bench" && umask 077 && bench --site frappe.example.org backup --with-files'],
               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=180, check=True)
backup = Path(bench, "sites", site, "private", "backups")
database, = backup.glob("*-database.sql.gz")
config, = backup.glob("*-site_config_backup.json")
subprocess.run(["gzip", "-t", database], check=True)
archives = list(backup.glob("*-files.tar*"))
assert any("-private-files." in archive.name for archive in archives)
assert any("-private-files." not in archive.name for archive in archives)
for archive in archives:
    subprocess.run(["tar", "-tf", archive], check=True, stdout=subprocess.DEVNULL)
assert subprocess.run(["runuser", "-u", "www-data", "--", "head", "-c", "1", config],
                      stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode != 0
status = subprocess.check_output(["curl", "-q", "--noproxy", "*", "--max-time", "10",
                                  "--resolve", site + ":80:127.0.0.1", "-s", "-o", "/dev/null",
                                  "-w", "%{http_code}", f"http://{site}/backups/{config.name}"])
assert status == b"404"
print("Stock Bench backup archives are readable by the operator and the config backup is private.")
