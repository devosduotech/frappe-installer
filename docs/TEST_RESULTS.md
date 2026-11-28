# Test results and release acceptance

## T01 — Ubuntu 24.04.5 Minimal amd64, Frappe v15

**Attempt 1 (v1.0.0-rc.1): Failed.** Proxmox/KVM; 2 vCPU, 3915 MiB RAM, 3914 MiB active swap, 60 GB ext4. Configured for ERPNext, HRMS and India Compliance in development/testing mode, developer mode off, HTTP only, no UFW or Fail2ban, timezone `Asia/Kolkata`, two Gunicorn workers and one worker per background group. Dependency installation, Linux account, runtimes, and app dependency resolution completed. The run stopped at MariaDB runtime validation, before creating the site.

- **Blocking defect:** installer umask `077` left the MariaDB server drop-in at `root:root` `0600`. A root `mariadbd --print-defaults` could see the directives, but the server's `mysql` account could not read the file. MariaDB 10.11.14 reported `utf8mb4_general_ci` instead of `utf8mb4_unicode_ci`. The listener and charset were already correct. RC.2 installs the drop-in at `root:root` `0644`, tests readability as `mysql` before restarting, and reports all required runtime parameters individually without relaxing enforcement.
- **Non-blocking guest-agent defect:** `Installed: (none)` was incorrectly treated as a missing candidate even though `1:8.2.2+ds-0ubuntu1.18` was available and the VirtIO channel was present. RC.2 extracts only `Candidate`, checks installation separately, and verifies the packaged service and channel.
- **Swap and prompts:** 3914 MiB is within 5% of 4096 MiB and should be explicitly accepted. RC.2 preserves that swap and separates swap, timezone and Linux account setup. It reports both background group size and total worker count.

**Attempt 2 (v1.0.0-rc.2): Failed.** On a clean snapshot, the QEMU package installed and its service became active. Swap accepted 3914 MiB against 4096 MiB. The separate swap, timezone, and Linux account stages, Linux password explanation, and worker explanation/count passed. MariaDB configuration ownership/readability, version, localhost binding, port, charset, collation, disabled `local_infile`, socket availability, and absence of non-system schemas passed. The run did not reach Bench initialization.

The blocker was a false assumption that `@@external_user` must be `root`. A configuration with an active `unix_socket` alternative returned `NULL` for that field while `CURRENT_USER()` was `root@localhost`; a credential-free attempt as `nobody` was rejected by MariaDB (1698). RC.3 verifies the effective authentication list and both login outcomes without consulting `@@external_user` or modifying the account.

**Attempt 3 (v1.0.0-rc.3): Failed at Stage 10.** Preflight, dependencies, QEMU, swap, timezone, Linux account, runtimes, repository validation, MariaDB security (including both socket authentication probes), Bench initialization and both Redis instances passed. The site database/account, temporary administrator cleanup and `0600` site configuration were present. Only 13 initial tables existed and no add-on was installed. The v15 `_new_site` body executes `list(install_apps)` just after creating those tables; with the omitted parameter this raises `TypeError`. The original traceback was discarded, but executing the exact upstream function body with fixture storage reproduced the error. Bench 5.31.1 also attempted a premature `sudo supervisorctl restart` during init, before there was an app group.

**Attempt 4 (v1.0.0-rc.4): Pending.** Restore the clean OS snapshot and repeat the same selections. In addition to the earlier checks, require no unexpected sudo prompt, complete site bootstrap, all three requested apps, built assets, a healthy scheduler and HTTP services, correct public and private file behavior, and post-reboot smoke checks.

## Development checks

```bash
./tests/validate.sh
# Optional: test generated HTTP and HTTPS configurations with a local Nginx binary.
NGINX_TEST_BIN=/path/to/nginx ./tests/validate.sh
```

The test requires Bash, ShellCheck, Git and Python 3.11+. Optional Nginx configuration testing also uses OpenSSL to create a disposable certificate. It uses temporary fixtures, no `sudo`, no running services and no real credentials or deployment.

| Check | Result |
|---|---|
| Bash syntax and ShellCheck 0.11.0 | Passed |
| Embedded Python syntax | Passed |
| Host/version and input rejection, including invalid/injection-like values and v15 Business Connect | Passed |
| DAG ordering, missing/cyclic dependencies, Bench-only dependency rejection and ref ambiguity | Passed |
| Standalone, ERPNext + HRMS, Business Connect, multiple custom plans and duplicate prevention | Passed |
| Dummy PAT helper scope, ignored store/erase, `0600` file, no dummy PAT in output/logs | Passed |
| Successful/failed/interrupted cleanup with simulated database admin removal | Passed |
| Candidate available while not installed, unavailable candidate, and optional QEMU package/unit/device guards | Passed with APT and systemd fixtures |
| MariaDB config mode and ownership request, pre-restart readability gate, and expected/actual diagnostics for every database parameter | Passed with file and database fixtures |
| 3914/4096 swap acceptance, zero target, decline, ext4/disk/file/fstab safeguards, and successful/insufficient activation | Passed using a temporary fstab and simulated swap commands |
| Linux account password messaging, `sudo` group, and worker counts | Passed with account-command fixtures |
| Generated Nginx, Supervisor, Redis and realtime file modes and config symlink rejection | Passed on temporary files under umask `077` |
| MariaDB 10.11/11.8 socket-only and alternative authentication; missing/inactive socket plugin or method, usable password alternative, wrong identity, unprivileged success/rejection/transport failures | Covered with representative metadata and client fixtures; no database service used |
| Numbered prompts and execution stages, invalid-input retries, conditional fields, summaries, TTY colours, `NO_COLOR`, `TERM=dumb` and plain logs | Covered by plan, stubbed execution and PTY fixtures |
| v15/v16 bootstrap contract, positional SQL command builder, complete-schema/account/app/scheduler checks, safe error frames, secret non-disclosure, cleanup and pipeline propagation | Passed with fixture storage and subprocesses |
| Frappe and Bench source compatibility | Tested the actual `_new_site`, `get_command` and reload guard from Frappe v15 `fd94443a1c5f`, v16 `8b19f8c8e334` and Bench v5.31.1 with fixture storage; reproduced the RC.3 v15 `TypeError` |
| Nonstandard/socket-activated SSH port recognition and extra TCP/VPN-style listener rejection | Passed with mocked listeners |
| Nginx directive checks and `nginx -t` for HTTP and HTTPS with a disposable certificate | Passed using extracted Ubuntu 26.04 Nginx 1.28.3, not an installed or running service |
| Standalone file works without a checkout; no runtime reference or automation dependency | Passed |
| Vendor metadata / apt indexes checked; wkhtmltopdf `.deb` APT simulation on 26.04 | Passed, no packages installed |
| uv dependency resolution for all standard app manifests and each Frappe Python target | Passed for 3.12/v15 and 3.14/v16 using a temporary cache; no changes to system or application environments |

No test changed the development OS, firewall, database, installed services or runtime dependencies. Results do **not** confirm runtime or deployment behavior.

## RC.4 reference audit

Compared the generic installer with the v15 Bash sequence and the v16 dependency, Bench, site and production roles, related playbooks and deployment notes. The referenced deployments do not establish acceptance for the combined installer or every application combination.

| Area | Retained or intentional deviation | Verification / follow-up |
|---|---|---|
| Ubuntu and runtimes | Keep release-specific APT origins and series, isolated uv Python, checksum-verified Node/Yarn/uv and app-user login PATH. The unified installer uses current patch releases within selected series. | Runtime versions and login executable checked in containers; image-specific preflight, swap and systemd remain VM checks. |
| Bench and service lifecycle | Verified Framework revision, no backup schedule or early asset build. Bench 5.31.1 reloads on `init` even with `--skip-assets`; allow its image-build guard only during provisioning. `setup requirements` uses Bench's non-restarting path. Explicit root service activation remains separate. | Actual Bench init and reload source checked. Interactive `bench restart` is a separate post-install operation. |
| Redis and scheduling | Like both references, bring cache and queue up before site work. Keep one Supervisor lifecycle owner, loopback-only Redis, queue persistence and no duplicate system Redis. Leave scheduling inactive through initial bootstrap, enable after app/migrate checks. | Redis 7/8 and site bootstrap exercised; systemd/reboot persistence and job execution need VM checks. |
| MariaDB and database setup | v15 reference passed secrets to CLI options; v16 reference initialized an existing schema with Python stdin. RC.4 uses the latter pattern on both versions, but restricts the database account to `localhost`, uses the verified socket, and drops a short-lived schema-scoped administrator. SQL import does not place the site password in argv or env. | MariaDB 10.11/11.8 and both Frappe signatures exercised. Restore across versions remains an acceptance test. |
| Standard and custom apps | Keep ERPNext before HRMS/India Compliance, Helpdesk after Telephony, and CRM before Business Connect. ERPNext/HRMS/India Compliance release branches, CRM/Helpdesk main, Telephony develop and Insights version-3 are not interchangeable. Verify dependency declarations/versions, package registration, actual site app state, assets and migration. PAT helper is scoped to one GitHub URL, absent during app commands. | Fixtures/source checks and container runs below; CRM, Helpdesk, Insights, Business Connect and live private PAT remain untested in RC.4. |
| Supervisor, Gunicorn, Socket.IO, ACLs | Retain root-owned service fragments and log format; use localhost for Gunicorn and a group-restricted realtime socket for Nginx. Avoid broad home-directory chmod. Verify actual file opens and socket connects as the web user; ACL-only access can be misreported by `test -r` on overlayfs. | Container HTTP, static/public/private and realtime checks below; authenticated browser workflow and reboot still pending. |
| Web, firewall and certificates | Keep default virtual-host rejection and restricted forwarding, enable selected firewall before public ACME, and validate Nginx before reload. Certificate issue/renewal uses its own non-interactive bounded command. Do not edit SSH or DNS or reproduce inventory-specific proxy/CA settings. | Generated HTTP/TLS config checked; live public ACME, UFW/Fail2ban, remote firewall and edge proxy acceptance pending. |
| PDF engines | Keep the patched-Qt package on v15 and configured Chromium-based engine on v16. Do not fall back to an unpatched binary. | Runtime selection checked; actual PDF rendering on both versions and maintenance/security of legacy wkhtmltopdf remain acceptance concerns. |
| Failure behavior | Retain partial database and Bench for inspection. Stop on subprocess/validation failure, clean only temporary credential material, and record safe structured diagnostics instead of arbitrary output. | Fixture and real failed-bootstrap cleanup exercised; VM interruption/recovery checks still pending. |

## Running the bootstrap tests

`./tests/validate.sh` runs without a database. For direct upstream compatibility, point `OSDUO_UPSTREAM_DIR` at snapshots containing `15-installer.py`, `15-database.py`, `16-installer.py`, `16-database.py`, and optionally `bench-reload.py` (the upstream `frappe/installer.py`, `frappe/database/__init__.py`, and `bench/utils/bench.py` at the revisions listed above). The test executes the extracted function bodies over fixture storage; it does not equate that with a real database.

The optional `tests/integration-bootstrap.sh` is for a **disposable Ubuntu Docker container**, run as root with a read-only test checkout, no published ports, and no host service/config mounts. Install MariaDB server/client and development libraries, Redis, Supervisor, Nginx, ACL tools, sudo, Python 3, git, CA certificates, curl, OpenSSL, pkg-config, build tools, xz, gzip, file, tar, unzip and jq inside the container first. Create the `frappe` account with a home directory and login shell. Use `bash tests/integration-bootstrap.sh 15 5` on Noble for the T01 application set or `bash tests/integration-bootstrap.sh 16 1` on Resolute for standalone. `OSDUO_TEST_FULL=yes` adds app install/build/migrate and HTTP/access/service checks; `OSDUO_TEST_BOOTSTRAP_FAILURE=yes` injects a nonexistent database identity and verifies cleanup instead. These tests start packaged processes directly inside the container, not via systemd; they do not run the host installer or change the laptop's services.

Example T01 application integration from the repository root:

```bash
docker run --rm --cpus=2 --memory=5g \
  --mount "type=bind,source=$PWD,target=/checkout,readonly" \
  -e OSDUO_TEST_FULL=yes ubuntu:24.04 bash -ec '
    export DEBIAN_FRONTEND=noninteractive
    printf "#!/bin/sh\nexit 101\n" >/usr/sbin/policy-rc.d
    chmod 755 /usr/sbin/policy-rc.d
    apt-get update
    apt-get install -y --no-install-recommends \
      mariadb-server libmariadb-dev libmariadb-dev-compat redis-server \
      supervisor nginx acl sudo python3 git ca-certificates curl openssl \
      build-essential pkg-config xz-utils gzip file tar unzip jq
    useradd -m -U -s /bin/bash -G sudo frappe
    bash /checkout/tests/integration-bootstrap.sh 15 5
  '
```

### Container evidence

- **Ubuntu 24.04 / Frappe v15 / MariaDB 10.11.14 / Redis 7:** Real initialization reached a complete Framework schema, verified Administrator credentials and `frappe` registration without an early Supervisor restart. An earlier container run reproduced a stale Framework-only module map during ERPNext's setup hook: it resolved an ERPNext DocType under `frappe.core`. After separating package preparation from site installation and refreshing the cache, a fresh container installed ERPNext 15.127.0, HRMS 15.64.10 and India Compliance 15.33.2. It built assets, migrated the site, and passed the Supervisor, Gunicorn, Nginx, scheduler, public/private file and realtime probes. The final site had 877 tables and no temporary provisioning account or credential directory. RC.4 does not retry or overwrite a partial site.
- **Ubuntu 26.04 / Frappe v16 / MariaDB 11.8.6 / Redis 8:** Real standalone bootstrap, asset build, migration, scheduler, Supervisor child processes, direct Gunicorn, and Nginx passed in a disposable container. Actual web-user access checks passed for compiled assets, public files and the realtime socket, with HTTP private-file denial, protected credentials and cross-origin rejection. Forced fixture failure against a nonexistent identity produced a sanitized `CommandFailedError` trace, preserved partial state and left no temporary credentials or provisioning account.

Neither row is equivalent to an Ubuntu Server VM installation. Systemd activation and reboot were not exercised in Docker.

## Ubuntu VM acceptance matrix

Use a clean snapshot for each test. Capture image/version, OS updates, installed app commit IDs, installer revision, resource utilization, and a redacted report. Exercise both default development and production modes across the matrix.

| Ubuntu Server (amd64) | Frappe | Profile/smoke focus | Status |
|---|---|---|---|
| 24.04 Minimal | v15 | T01 ERPNext + HRMS + India Compliance, 2 vCPU/4 GB and patched Qt | Attempts 1–3 failed; Attempt 4 pending |
| 24.04 Minimal | v16 | Standalone, upstream MariaDB, Chromium | Pending |
| 24.04 Full | v15 | ERPNext + HRMS | Pending |
| 24.04 Full | v16 | ERPNext + HRMS | Pending |
| 26.04 Minimal | v15 | MariaDB 11.8/Redis 8, patched Qt and 2 vCPU/4 GB | Pending |
| 26.04 Minimal | v16 | Business Connect and CRM | Pending |
| 26.04 Full | v15 | Standard + multiple custom apps | Pending |
| 26.04 Full | v16 | Production with public HTTPS | Pending |

### Cross-cutting acceptance

| Scenario | Evidence required | Status |
|---|---|---|
| Standalone Frappe | Exact site app list contains only `frappe`; login and create a document | Pending |
| ERPNext + HRMS | Dependency order; successful migration; create and review a record in each app | Pending |
| Standard add-ons | Test India Compliance, CRM, Helpdesk + Telephony, and Insights on both versions; verify browser routes/assets | Pending |
| v16 Business Connect | CRM and supplied Business Connect app start and migrate; ERPNext/HRMS absent | Pending |
| Multiple custom apps | Public branch and tag checkouts, dependency order, one Bench-only selection, and a controlled unresolved-dependency rejection | Pending |
| Private GitHub PAT | Fine-grained and classic credential flow under app user; clean remotes; audit argv/logs/scratch paths and interrupt during clone | Pending |
| Database restoration | SQL integrity, non-root Bench restore, optional archives, preserved destination DB credentials, encryption and integrations isolation | Pending |
| PDF generation | Frappe v15 patched Qt and v16 Chromium render actual print formats with headers, fonts and an asset | Pending |
| File and realtime security | Anonymous/authorized private paths, no direct protected access, static asset load, rejected spoofed origin, authenticated browser WebSocket | Pending |
| Reboot persistence | All enabled units and Supervisor children return; check ping, Redis, workers, scheduler, firewall and swap | Pending |
| Public HTTPS | Real DNS and inbound validation, trusted browser certificate, HTTP redirect, renewal dry-run, canonical URL, and failed-issuance behavior | Pending |
| Network and failure safety | Nonstandard/socket-activated SSH port, preexisting UFW rules, Fail2ban, no guest-agent channel, insufficient storage, existing DB/port rejection and cleanup on fault | Pending |

Before changing any row to passed, record **actual VM evidence** for that row. Do not mark a deployment validated merely because preflight, static checks or the localhost ping passed.
