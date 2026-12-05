#!/usr/bin/python3
"""Deterministic systemctl, fail2ban-client and journalctl fixture."""
import os
from pathlib import Path
import sys

name = Path(sys.argv[0]).name
args = " ".join(sys.argv[1:])
scenario = os.environ["SERVICE_CASE"]
calls = Path(os.environ["SERVICE_CALLS"])
history = calls.read_text().splitlines() if calls.exists() else []
with calls.open("a") as trace:
    print(name, args, file=trace)
attempt = history.count("systemctl is-active --quiet fail2ban")
secret = "192.0.2.41 https://user:fixture_pat_DO_NOT_LOG@example.invalid/temporary-auth"

if name == "supervisorctl":
    if args == "pid" and scenario == "supervisor_delay":
        previous = history.count("supervisorctl pid")
        if previous == 1:
            print("not a PID")
        elif previous >= 2:
            print("123")
        else:
            sys.exit(1)
        sys.exit(0)
    sys.exit(0 if args == "update" else 1)
if name == "systemctl":
    if args == "is-active --quiet fail2ban":
        sys.exit(3 if scenario in ("inactive", "failed") or (scenario == "activating" and attempt < 2) else 0)
    if args.startswith("show fail2ban "):
        state = {"failed": ("failed", "failed", "exit-code", 255),
                 "inactive": ("inactive", "dead", "success", 0)}
        fields = state.get(scenario, ("active", "running", "success", 0))
        for key, value in zip(("ActiveState", "SubState", "Result", "ExecMainStatus"), fields):
            print(f"{key}={value}")
        print("Description=" + secret)
        sys.exit(0)
    if args in (f"{verb} --quiet {unit}" for verb in ("is-active", "is-enabled")
                for unit in ("mariadb", "supervisor", "nginx", "certbot.timer")):
        sys.exit(0)
    sys.exit(0 if args in ("enable fail2ban", "restart fail2ban", "is-enabled --quiet fail2ban") else 99)
if name == "journalctl":
    print("ERROR failed during configuration: " + secret)
    print("ERROR arbitrary diagnostic: " + secret)
    sys.exit(0)
if args == "-t":
    if scenario == "invalid":
        print("ERROR invalid config: " + secret)
        sys.exit(1)
    sys.exit(0)
if args == "ping":
    if scenario == "hang":
        os.execv("/usr/bin/sleep", ["sleep", "30"])
    if scenario == "socket" or (scenario == "socket_delay" and attempt < 3):
        print("ERROR Failed to access socket path: " + secret)
        sys.exit(1)
    print("Server replied: wrong" if scenario == "wrong_ping" else "Server replied: pong")
    sys.exit(0)
if args == "status sshd":
    if scenario == "jail" or (scenario == "jail_delay" and attempt < 3):
        print("ERROR Sorry but the jail 'sshd' does not exist: " + secret)
        sys.exit(1)
    print("Status for the jail: not-sshd" if scenario == "wrong_jail" else "Status for the jail: sshd")
    sys.exit(0)
sys.exit(99)
