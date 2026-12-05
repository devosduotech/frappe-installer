# Compatibility matrix

These are the installer's target selections, not a blanket VM acceptance claim. [T01 Attempt 5](TEST_RESULTS.md#attempt-5--closed--passed) passed on RC.5 with Ubuntu 24.04 Minimal amd64, Frappe v15, ERPNext, HRMS and India Compliance. [T04 Attempt 2](TEST_RESULTS.md#attempt-2--closed--passed) passed on RC.6 with Ubuntu 26.04.1 Minimal amd64, Frappe v16, CRM and Business Connect. Both used HTTP-only development/testing deployments. See the [VM acceptance matrix](TEST_RESULTS.md#ubuntu-vm-acceptance-matrix) for other configurations. Candidate package checks use signed APT metadata and a dependency simulation before installation. Repository and application versions can change after this snapshot.

| Ubuntu Server (amd64, Minimal/Full) | Frappe | Python | Node.js | MariaDB | Redis | PDF |
|---|---|---|---|---|---|---|
| 24.04 (`noble`) | v15 | uv 3.12 | 22 | Ubuntu 10.11 | Ubuntu 7 | Patched Qt wkhtmltopdf |
| 24.04 (`noble`) | v16 | uv 3.14 | 24 | MariaDB upstream 11.8 (Noble repo) | Ubuntu 7 | Chromium via Google Chrome Stable |
| 26.04 (`resolute`) | v15 | uv 3.12 | 22 | Ubuntu 11.8 | Ubuntu 8 | Patched Qt wkhtmltopdf |
| 26.04 (`resolute`) | v16 | uv 3.14 | 24 | Ubuntu 11.8 | Ubuntu 8 | Chromium via Google Chrome Stable |

Yarn Classic 1.22.22, uv 0.13.10, Bench 5.31.1, Supervisor and Nginx are common to all targets. RC.7 also installs the distribution's `nano` package on all targets. Node selects the latest patch within the chosen major and verifies upstream SHA-256. Yarn, uv and the patched Qt package have pinned archive hashes. uv checks the managed Python distribution against its build metadata; Ubuntu's system Python is not replaced.

RC.9's readiness probe uses the standard Fail2ban client and the configured endpoint rather than assuming a socket path. Fail2ban 1.0.2 on Ubuntu 24.04 and 1.1.0 on Ubuntu 26.04 passed delayed-start client/server tests with the systemd journal backend in containers. Those tests did not run systemd as PID 1 or validate ban enforcement. See the [readiness review](TEST_RESULTS.md#rc-056--fail2ban-startup-readiness).

Chrome Stable 158 blocked Frappe's v16 HTTP print navigation before Frappe could intercept it. For an explicitly selected HTTP-only v16 site, the installer writes a root-managed Chrome `HttpAllowlist` for **only that exact hostname**. This does not bypass certificate validation or weaken other origins. Native HTTPS does not need the policy. Do not copy it to the HTTPS Ansible deployment without reproducing the need.

The site adapter follows the upstream `new-site --no-setup-db` path but calls `_new_site` in-process so secrets travel on stdin and no rollback prompt is installed. It supplies `install_apps=[]`, `setup_db=False`, `db_socket` and `db_host=localhost`; only v16 accepts `db_user`. The SQL import adapter binds the actual `get_command` signature (the socket argument is ordered differently in v15 and v16), removes the password from argv and places `--defaults-file` first. Unsupported signatures or unexpected commands fail closed. Check this contract before updating Frappe or Bench. [Frappe v15 source](https://github.com/frappe/frappe/tree/fd94443a1c5ffe6f1ef0fc02436d62d9ceaa9917), [Frappe v16 source](https://github.com/frappe/frappe/tree/8b19f8c8e334b48e14ecee7231a1a98774c2ebd5) and [Bench 5.31.1 reload code](https://github.com/frappe/bench/blob/v5.31.1/bench/utils/bench.py) were used for the compatibility checks. Bench's `FRAPPE_DOCKER_BUILD` reload guard is scoped to provisioning; it is not exported for login sessions.

The reviewed v15 URL function falls back to `webserver_port` regardless of developer mode when the service-manager flags are false. The reviewed v16 function only falls back to `webserver_port` in developer mode (and still honors explicitly configured `http_port`). RC.5 enables Supervisor mode for either deployment profile once services are ready and checks the effective URL on both versions. The v16 native Chrome print generator is selected in site Print Settings; older print formats with an explicit engine override still need their own verification.

- [Frappe installation requirements](https://docs.frappe.io/framework/user/en/installation), [v15 Python/Node manifests](https://github.com/frappe/frappe/tree/version-15), [v16 manifests](https://github.com/frappe/frappe/tree/version-16): v15 permits Python 3.12 and Node 22; v16 requires Python 3.14 and Node ≥24. Upstream documentation lists MariaDB ≥10.6.6 for v15, 11.8 for v16, and Redis ≥6. The v15 source emits a generic warning for MariaDB ≥10.9; this includes both the 24.04 baseline and the 26.04 11.8 target. Test SQL behavior and restores on both.
- [Noble](https://archive.ubuntu.com/ubuntu/dists/noble/) and [Resolute](https://archive.ubuntu.com/ubuntu/dists/resolute/) `main`/`universe` amd64 package indexes: Noble base MariaDB 10.11.7 and Redis 7.0.15; Resolute base MariaDB 11.8.6 and Redis 8.0.5. Security revisions differ. Resolute does not use a Noble APT entry or attempt to downgrade to MariaDB 10.11/Redis 7. The [signed upstream 11.8 Noble index](https://dlm.mariadb.com/repo/mariadb-server/11.8/repo/ubuntu/dists/noble/InRelease) is used only on Noble/v16.
- [wkhtmltopdf packaging 0.12.6.1-3](https://github.com/wkhtmltopdf/packaging/releases/tag/0.12.6.1-3): there is no native Noble/Resolute patched-Qt release; the official Jammy amd64 `.deb` is used after checksum verification and local APT simulation. Both release indexes provide the needed `libssl3`/`libpng16-16` names through t64 packages. Runtime rendering, fonts and local dependencies still need acceptance testing; keep this legacy engine for trusted documents.
- [Frappe v16 print setup](https://github.com/frappe/frappe/blob/version-16/frappe/utils/print_utils.py) honors `chromium_path`. Use the [signed Google Chrome package repository](https://www.google.com/linuxrepositories/) for a maintained Chromium-based browser instead of an unverified direct browser archive or the Ubuntu Chromium transitional Snap package. Validate **the actual Frappe print flow**, not just the installed binary.
- Runtime sources: [Node.js distributions](https://nodejs.org/dist/), [Yarn npm package](https://www.npmjs.com/package/yarn/v/1.22.22), [uv releases](https://github.com/astral-sh/uv/releases/tag/0.13.10), [uv Python version management](https://docs.astral.sh/uv/concepts/python-versions/), [Bench v5.31.1](https://github.com/frappe/bench/tree/v5.31.1).

## Standard app refs

| App | Upstream repository | Frappe v15 ref | Frappe v16 ref | Mandatory extras |
|---|---|---|---|---|
| ERPNext | [frappe/erpnext](https://github.com/frappe/erpnext) | `version-15` | `version-16` | — |
| HRMS | [frappe/hrms](https://github.com/frappe/hrms) | `version-15` | `version-16` | ERPNext |
| India Compliance | [resilient-tech/india-compliance](https://github.com/resilient-tech/india-compliance) | `version-15` | `version-16` | ERPNext |
| CRM | [frappe/crm](https://github.com/frappe/crm/tree/main) | `main` | `main` | — |
| Helpdesk | [frappe/helpdesk](https://github.com/frappe/helpdesk/tree/main) | `main` | `main` | Telephony |
| Telephony (automatic) | [frappe/telephony](https://github.com/frappe/telephony/tree/develop) | `develop` | `develop` | — |
| Insights | [frappe/insights](https://github.com/frappe/insights/tree/version-3) | `version-3` | `version-3` | — |

Refs and dependencies were checked against upstream READMEs, package metadata and hooks. For example, CRM `main` targets v15/v16 while `develop` targets a newer major; Helpdesk `main` requires Telephony; Insights `version-3` declares Frappe ≥15 and <18. Declared minimum patch versions can advance on independently moving branches. The installer verifies remote refs, resolves the dependency graph and rejects incompatible declared versions before app installation; this is not evidence that every combination works.

RC.8 additionally resolves Python dependencies across Framework plus **all** selected apps on the target interpreter. Frappe v16's declared editable `frappe-flow` source is verified against the Framework checkout when that declaration is present. Branch heads, Python/Node patch releases and package indexes can change; a successful installation inventory is evidence of one result, not a supported lockfile or a guarantee about later installations.

Business Connect is v16 + CRM + the supplied private or public app; ERPNext/HRMS are not included. That custom app must declare dependencies compatible with this profile. Custom code and packages are not certified by this matrix.

## Deployment decisions

The Bash and role baselines informed the ordering (Redis before site hooks, then apps, assets and migration), early version checks, protected site config, root-owned Supervisor/Nginx files, Nginx log format, Socket.IO Unix socket, trusted-origin policy and local health probes. OSDuo uses an isolated uv runtime on both releases, an explicit one-site virtual host, a socket-authenticated root with a schema-scoped temporary provisioning account, and a real ACME webroot instead of internal CA or inventory-specific network settings. No part of the earlier deployment tooling is loaded at runtime.
T01 Attempt 4 reported Frappe v15's non-fatal MariaDB warning: Ubuntu 24.04's MariaDB 10.11 is newer than the historically tested 10.8 threshold. The warning was also expected in the successful RC.5 Attempt 5 on MariaDB 10.11.14. It is not suppressed, and the VM pass is not an upstream compatibility certification.
