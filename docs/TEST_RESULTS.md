# Test results and release acceptance

## T01 — Ubuntu 24.04.5 Minimal amd64, Frappe v15

**Attempt 1 (v1.0.0-rc.1): Failed.** Proxmox/KVM; 2 vCPU, 3915 MiB RAM, 3914 MiB active swap, 60 GB ext4. Configured for ERPNext, HRMS and India Compliance in development/testing mode, developer mode off, HTTP only, no UFW or Fail2ban, timezone `Asia/Kolkata`, two Gunicorn workers and one worker per background group. Dependency installation, Linux account, runtimes, and app dependency resolution completed. The run stopped at MariaDB runtime validation, before creating the site.

- **Blocking defect:** installer umask `077` left the MariaDB server drop-in at `root:root` `0600`. A root `mariadbd --print-defaults` could see the directives, but the server's `mysql` account could not read the file. MariaDB 10.11.14 reported `utf8mb4_general_ci` instead of `utf8mb4_unicode_ci`. The listener and charset were already correct. RC.2 installs the drop-in at `root:root` `0644`, tests readability as `mysql` before restarting, and reports all required runtime parameters individually without relaxing enforcement.
- **Non-blocking guest-agent defect:** `Installed: (none)` was incorrectly treated as a missing candidate even though `1:8.2.2+ds-0ubuntu1.18` was available and the VirtIO channel was present. RC.2 extracts only `Candidate`, checks installation separately, and verifies the packaged service and channel.
- **Swap and prompts:** 3914 MiB is within 5% of 4096 MiB and should be explicitly accepted. RC.2 preserves that swap and separates swap, timezone and Linux account setup. It reports both background group size and total worker count.

**Attempt 2 (v1.0.0-rc.2): Failed.** On a clean snapshot, the QEMU package installed and its service became active. Swap accepted 3914 MiB against 4096 MiB. The separate swap, timezone, and Linux account stages, Linux password explanation, and worker explanation/count passed. MariaDB configuration ownership/readability, version, localhost binding, port, charset, collation, disabled `local_infile`, socket availability, and absence of non-system schemas passed. The run did not reach Bench initialization.

The blocker was a false assumption that `@@external_user` must be `root`. A configuration with an active `unix_socket` alternative returned `NULL` for that field while `CURRENT_USER()` was `root@localhost`; a credential-free attempt as `nobody` was rejected by MariaDB (1698). RC.3 verifies the effective authentication list and both login outcomes without consulting `@@external_user` or modifying the account.

**Attempt 3 (v1.0.0-rc.3): Pending.** Restore the clean OS snapshot and repeat the same selections. Confirm the positive and negative authentication checks at stage 08, Bench initialization at stage 09, successful installation through stage 14, and the functional smoke checks below. Do not mark T01 passed on development checks alone.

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
| Nonstandard/socket-activated SSH port recognition and extra TCP/VPN-style listener rejection | Passed with mocked listeners |
| Nginx directive checks and `nginx -t` for HTTP and HTTPS with a disposable certificate | Passed using extracted Ubuntu 26.04 Nginx 1.28.3, not an installed or running service |
| Standalone file works without a checkout; no runtime reference or automation dependency | Passed |
| Vendor metadata / apt indexes checked; wkhtmltopdf `.deb` APT simulation on 26.04 | Passed, no packages installed |
| uv dependency resolution for all standard app manifests and each Frappe Python target | Passed for 3.12/v15 and 3.14/v16 using a temporary cache; no changes to system or application environments |

No test changed the development OS, firewall, database, installed services or runtime dependencies. Results do **not** confirm runtime or deployment behavior.

## Ubuntu VM acceptance matrix

Use a clean snapshot for each test. Capture image/version, OS updates, installed app commit IDs, installer revision, resource utilization, and a redacted report. Exercise both default development and production modes across the matrix.

| Ubuntu Server (amd64) | Frappe | Profile/smoke focus | Status |
|---|---|---|---|
| 24.04 Minimal | v15 | T01 ERPNext + HRMS + India Compliance, 2 vCPU/4 GB and patched Qt | Attempts 1 and 2 failed; Attempt 3 pending |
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
