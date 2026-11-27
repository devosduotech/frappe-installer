# Test results and release acceptance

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
| 24.04 Minimal | v15 | Standalone, 2 vCPU/4 GB and patched Qt | Pending |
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
