# Test results and release acceptance

## T01 — Ubuntu 24.04.5 Minimal amd64, Frappe v15

**Attempt 1 (v1.0.0-rc.1): Failed.** Proxmox/KVM; 2 vCPU, 3915 MiB RAM, 3914 MiB active swap, 60 GB ext4. Configured for ERPNext, HRMS and India Compliance in development/testing mode, developer mode off, HTTP only, no UFW or Fail2ban, timezone `Asia/Kolkata`, two Gunicorn workers and one worker per background group. Dependency installation, Linux account, runtimes, and app dependency resolution completed. The run stopped at MariaDB runtime validation, before creating the site.

- **Blocking defect:** installer umask `077` left the MariaDB server drop-in at `root:root` `0600`. A root `mariadbd --print-defaults` could see the directives, but the server's `mysql` account could not read the file. MariaDB 10.11.14 reported `utf8mb4_general_ci` instead of `utf8mb4_unicode_ci`. The listener and charset were already correct. RC.2 installs the drop-in at `root:root` `0644`, tests readability as `mysql` before restarting, and reports all required runtime parameters individually without relaxing enforcement.
- **Non-blocking guest-agent defect:** `Installed: (none)` was incorrectly treated as a missing candidate even though `1:8.2.2+ds-0ubuntu1.18` was available and the VirtIO channel was present. RC.2 extracts only `Candidate`, checks installation separately, and verifies the packaged service and channel.
- **Swap and prompts:** 3914 MiB is within 5% of 4096 MiB and should be explicitly accepted. RC.2 preserves that swap and separates swap, timezone and Linux account setup. It reports both background group size and total worker count.

**Attempt 2 (v1.0.0-rc.2): Failed.** On a clean snapshot, the QEMU package installed and its service became active. Swap accepted 3914 MiB against 4096 MiB. The separate swap, timezone, and Linux account stages, Linux password explanation, and worker explanation/count passed. MariaDB configuration ownership/readability, version, localhost binding, port, charset, collation, disabled `local_infile`, socket availability, and absence of non-system schemas passed. The run did not reach Bench initialization.

The blocker was a false assumption that `@@external_user` must be `root`. A configuration with an active `unix_socket` alternative returned `NULL` for that field while `CURRENT_USER()` was `root@localhost`; a credential-free attempt as `nobody` was rejected by MariaDB (1698). RC.3 verifies the effective authentication list and both login outcomes without consulting `@@external_user` or modifying the account.

**Attempt 3 (v1.0.0-rc.3): Failed at Stage 10.** Preflight, dependencies, QEMU, swap, timezone, Linux account, runtimes, repository validation, MariaDB security (including both socket authentication probes), Bench initialization and both Redis instances passed. The site database/account, temporary administrator cleanup and `0600` site configuration were present. Only 13 initial tables existed and no add-on was installed. The v15 `_new_site` body executes `list(install_apps)` just after creating those tables; with the omitted parameter this raises `TypeError`. The original traceback was discarded, but executing the exact upstream function body with fixture storage reproduced the error. Bench 5.31.1 also attempted a premature `sudo supervisorctl restart` during init, before there was an app group.

**Attempt 4 (v1.0.0-rc.4): Failed Stage 14.** Stages 1–13 passed with ERPNext, HRMS and India Compliance. The final check could not resolve the already-installed patched-Qt executable under the restricted root PATH. Frappe's `get_url()` also appended the loopback Gunicorn port although the stored host name was correct. The VM operator subsequently verified Administrator login, workspaces, document creation, public/private attachments, authenticated realtime, background jobs, native document PDF after correcting the Supervisor flag, backup and same-site restoration, Supervisor recovery and reboot persistence. These are manual results after a failed automated installation, not a pass for RC.4.

### Attempt 5 — CLOSED — PASSED

| Field | Accepted configuration |
|---|---|
| Date | 28 November 2026 |
| Release and installer commit | `v1.0.0-rc.5`, `12e8844` |
| VM | Fresh Ubuntu 24.04 LTS Minimal amd64; 2 vCPU, 4 GB RAM, 60 GB storage, approximately 4 GB swap |
| Deployment | Development/testing; developer mode disabled; HTTP only; UFW and Fail2ban not selected |
| Applications | Frappe 15.128.0, ERPNext 15.127.0, HRMS 15.64.10, India Compliance 15.33.2 |
| Runtime | Python 3.12.16, Node.js 22.23.5, MariaDB 10.11.14, Redis 7.0.15, Yarn 1.22.22, uv 0.13.10, Bench 5.31.1, wkhtmltopdf 0.12.6.1 with patched Qt |

**Automated installation:** All 14 stages passed with zero failed validation checks, no unexpected provisioning sudo prompts and no manual installer corrections. The two expected warnings were the MariaDB historical compatibility threshold and UFW not being configured.

**Functional acceptance:**

- Administrator login, application workspaces, public and private attachments, and authenticated realtime notifications passed.
- Native PDF rendering and browser document PDF generation passed. The effective canonical URL did not include Gunicorn’s internal port.
- Standard `bench restart` and `bench restart --web` passed. PID evidence confirmed that `--web` restarted only Gunicorn and Socket.IO. Jobs submitted to the short and long background queues completed; scheduler-triggered execution was not independently tested.
- Standard Bench backup with files produced all four artifacts: the compressed database dump, public and private file archives, and site configuration backup. Database archive integrity was verified, and public and private attachments appeared in their respective archives. The installer set the backup directory to `0700` with application-user ownership; Nginx could not read the site configuration backup.
- Same-site database and file restoration passed. The temporary restoration administrator was removed and verified absent. Migration, cache clearing, service restart and post-restoration browser verification passed.
- Services recovered automatically after reboot. Fresh-login Bench availability, installed application consistency, worker availability, canonical URL, HTTP API, browser login and PDF generation passed again. Backend services remained bound to loopback, and swap, swappiness and backup directory permissions persisted.

**Scope:** This closes T01 for the configuration above, not all RC.5 deployments. Production capacity, live private repository authentication, public HTTPS, live reverse-proxy and firewall acceptance, and fresh-server disaster recovery remain unverified. The [upstream Bench restore credential limitation](DATABASE_RESTORATION.md#upstream-credential-limitation) still applies. `bench update` was not independently tested.

**Final-release T01 regression:** Pending. This acceptance applies to RC.5 only.

## T04 — Ubuntu 26.04.1 LTS, Frappe v16, Business Connect

**Attempt 1 (`v1.0.0-rc.5`): CLOSED — FAILED at Stage 01, host preflight.** No installation or system configuration changes occurred. The VM had 4 cores, 4096 MiB allocated RAM, 3479528 KiB OS-visible RAM, 4003836 KiB active swap and 50478 MiB free on `/`. `kdump-tools` was enabled and active, with 536870912 bytes (512 MiB) reserved for the crash kernel. RC.5 compared `MemTotal` to a 3600000 KiB floor, which the nominal 4 GiB VM did not meet. The combined message did not identify RAM as the failed condition.

### Attempt 2 — CLOSED — PASSED

| Field | Accepted configuration or result |
|---|---|
| Date | 28 November 2026 |
| Installer | `v1.0.0-rc.6`, commit `815ec5c371b44263bed016cd1016bf996bb7b95c` (published tag target) |
| VM | Ubuntu 26.04.1 LTS Minimal amd64, 4 vCPU, 60 GB virtual storage |
| Profile and access | OSDuo Business Connect with Frappe CRM; public GitHub repository access |
| Deployment | Development / Testing, HTTP; UFW and Fail2ban intentionally not configured |
| Automated installation | All 14 stages passed; zero failed checks; one warning: UFW not configured |
| Acceptance counts | Initial browser 11/11; post-reboot browser 8/8; overall milestones 12/12 |
| Runtime | Python 3.14.10, Node.js 24.22.3, Ubuntu MariaDB 11.8.6, Redis 8.0.5, Yarn 1.22.22, uv 0.13.10, Bench CLI 5.31.1, Google Chrome 158.0.8127.88 for PDFs |

| Application | Version | Branch | Revision |
|---|---|---|---|
| Frappe | 16.61.0 | `version-16` | `8b19f8c8e334` |
| Frappe CRM | 1.92.0 | `main` | `638bf3db23e7` |
| OSDuo Business Connect | 1.4.13 | `main` | `69bb8758ab9e` |

**Resources:** 4096 MiB allocated RAM, 3479528 KiB OS-visible RAM (approximately 3398 MiB), and approximately 3909 MiB existing swap retained with swappiness 10. The 512 MiB crash kernel reservation was reported and retained; kdump was unchanged. The revised threshold accommodated this VM through installation, asset compilation and basic application use. It does not establish production capacity or live installation at exactly 3072 MiB. The allocation was two Gunicorn workers, one background worker per group (two total), and one scheduler process. Bench used approximately 4.1 GiB and root filesystem utilization after installation was approximately 17 GiB. After reboot, RAM utilization was 896 MiB, with approximately 2.4 GiB available and no swap in use.

**Functional acceptance:**

- RC-050–RC-053 verified: visible repository URL entry with hidden credentials, independent CPU/RAM/filesystem results, the revised OS-visible RAM floor, and crash kernel reservation reporting. Public repository access did not exercise live private PAT authentication.
- Administrator login, Frappe Desk, CRM and Business Connect passed. A business card profile was created and its public digital card displayed. Native Frappe PDF preview and download, public/private attachments and authenticated realtime notifications passed.
- `bench restart` and `bench restart --web` selected the expected Supervisor process groups; neither restarted Redis. Jobs on both the short and long queues completed.
- After reboot, all seven Supervisor processes started automatically, both background workers were online, and Bench was available on a fresh login. The canonical URL and HTTP API response were correct, backend TCP listeners stayed on loopback, and the Socket.IO Unix socket was available. The temporary restore database account was absent. Application, PDF and realtime browser checks passed again.

**Backup and restore:** Standard Bench backup with files produced a roughly 389 KiB database archive, 495-byte site configuration backup, roughly 1.3 MiB public archive and 10 KiB private archive. Database archive integrity passed. The backup directory was owner-only (`0700`); Nginx could not read the site configuration backup. Test attachments had intentionally been deleted before backup: the public archive held generated website theme files and the private archive held only the directory. This was not a backup defect. The tester confirmed same-site restoration; full restore command output and restoration of non-empty attachment archives were not independently supplied for T04. The [upstream Bench restore credential limitation](DATABASE_RESTORATION.md#upstream-credential-limitation) remains.

**Unverified:** Live private GitHub PAT authentication, scheduler-triggered jobs, `bench update`, fresh-server disaster recovery, production/concurrent-user capacity, public HTTPS/ACME, installer-managed firewall, live installation at the exact RAM floor, and restoration of non-empty attachment archives in T04. Frappe Flow execution and persistence were not established: its socket was observed before reboot but not in the immediate post-reboot listener output.

**Next planned deployment — T02:** Use `v1.0.0-rc.9` on Ubuntu 24.04 Minimal amd64 with Frappe v16, ERPNext and HRMS in a development environment. Verify `nano` is available after installation. No T02 result is recorded yet. This is separate from the Ubuntu 26.04 Production failures below.

**Environment lifecycle:** The T01 and T04 acceptance VMs were reported decommissioned. Deletion has not been confirmed. Their historical acceptance results still stand.

| Defect | RC.6 correction and development evidence |
|---|---|
| RC-050 | Use visible terminal input for the repository URL. PTY coverage exercises actual repository and credential prompts: URL visible, PAT/password hidden, sensitive values absent from the installer log. Plan fixtures reject malformed, embedded-credential and duplicate URLs. |
| RC-051 | Report CPU, OS-visible RAM and the filesystems containing `/`, `/home` and `/var` independently, including detected and minimum values. Regression fixtures verify individual and simultaneous failures before proceeding. |
| RC-052 | Require 3072 MiB OS-visible RAM; recommend 4 GiB allocated. The resource fixtures for T01 and the reported T04 values pass; 3072 MiB passes and one KiB below fails. The fixture models `/home` and `/var` on the root filesystem. Swap advice accounts for active swap and the selected target without adding swap to physical RAM. Worker defaults are unchanged. |
| RC-053 | Read the crash kernel reservation without changing it. Fixtures verify 512 MiB and graceful handling of missing, zero, unreadable and invalid values. |

**RC.6 development checks:** Full regression, Bash syntax, ShellCheck, embedded Python, extracted upstream-source checks and generated HTTP/HTTPS Nginx configuration checks passed. Read-only, network-disabled Ubuntu 24.04 and 26.04 containers passed real resource-reader and Business Connect plan smoke tests and correctly rejected the non-systemd install preflight. Those container runs did not install packages or applications; the T04 VM results are listed separately above. T01 remains passed on RC.5 only.

**RC-054 (`v1.0.0-rc.7`): Implemented and development-validated — live VM installation verification pending.** `nano` was unavailable during administration of the T04 Minimal VM. This was a low-priority, non-blocking usability enhancement, deferred from RC.6 without affecting its acceptance. RC.7 includes `nano` in the common APT package list; there is no separate installer step, prompt, or default-editor configuration.

**RC.7 development evidence:** The full regression suite passed, including Bash syntax, ShellCheck, embedded Python, resource checks, upstream-source compatibility and generated Nginx configurations. Package setup fixtures verified that `nano` goes through candidate lookup, APT simulation, installation and installed-state verification for both Ubuntu releases and Frappe versions, including both v15 PDF package paths. A fixture also confirmed setup fails if APT leaves `nano` uninstalled. Separate disposable amd64 Ubuntu containers passed real APT candidate lookup, simulation, installation and `/usr/bin/nano --version`: Ubuntu 24.04 installed `7.2-2ubuntu0.2`; Ubuntu 26.04 installed `8.7.1-1ubuntu0.1`. These were package tests, not full installer runs. Ubuntu's package itself registered the editor alternative in auto mode on both fresh containers.

## RC-055 — RC.7 failure and RC.8 verification

**RC.7 clean VM — FAILED at Stage 11:** Ubuntu 26.04.1 LTS Minimal amd64, Frappe v16, ERPNext + HRMS, Production, HTTP, UFW and Fail2ban selected and no custom apps. The VM had 2 vCPU, nominal 4 GiB RAM (about 3398 MiB visible) and an existing nominal 4 GiB swap allocation. Managed Python 3.14.10, Node 24.23.0, MariaDB 11.8.6, Bench 5.31.1 and installer uv 0.13.10 were in use. Stages 01–10 passed. Stage 11 stopped after preparing ERPNext and HRMS in Bench but before installing either on the site or building assets. No OOM was recorded.

Both `uv pip check` and `pip check` rejected `python-dateutil 4.0.0`: Frappe required `~=2.9.0.post0` and botocore `1.44.19` required `>=2.1,<3.0.0`. ERPNext's `holidays~=0.87` allowed `holidays 0.110`, which required `python-dateutil>=4,<5`. The RC.7 filter discarded normal uv diagnostics. A dry-run proposed `holidays 0.109` and `python-dateutil 2.9.0.post0`; **no repair was applied and no manual recovery passed**.

**Actual upstream resolution with uv 0.13.10:** The exact v16 revisions below resolved 226 application/transitive packages together on Python 3.14.10. No `holidays` or `python-dateutil` pin was added. uv chose `holidays 0.109`, `python-dateutil 2.9.0.post0`, `botocore 1.44.19`, and editable Frappe Flow `0.1.28` from `flow/harness` in the Framework checkout. The result retained the Framework's direct Git requirements for PyPika (`7ef6e40215d46cd531e8c4e58650b84c11abbd04`) and Gunicorn (`54b59ca884c79dcf04d4882658a32bbaf17e999f`). The v15 set resolved 159 packages on Python 3.12.16 and also chose `holidays 0.109` and `python-dateutil 2.9.0.post0`. These are observed selections, not installer pins.

| Set | Framework | ERPNext | HRMS |
|---|---|---|---|
| RC-055 v16 exact inputs | 16.63.1 [`042b58972f7c`](https://github.com/frappe/frappe/commit/042b58972f7c9292cbf629e4fbac336d29391195) | 16.62.0 [`76df2a3f0770`](https://github.com/frappe/erpnext/commit/76df2a3f07707d8741862b28f2dfa18078763580) | 16.60.2 [`81ab63c79fcb`](https://github.com/frappe/hrms/commit/81ab63c79fcbc8e0129dd24b9d25c75d9302bafd) |
| v15 compatibility snapshot | 15.130.0 [`1b762edbf261`](https://github.com/frappe/frappe/commit/1b762edbf2615ab628a2ddd3d1ebe0a434b5fccb) | 15.128.0 [`377d04a36ce3`](https://github.com/frappe/erpnext/commit/377d04a36ce3e5f779d32641b709ebefe7a4ddc0) | 15.64.11 [`befd764cb614`](https://github.com/frappe/hrms/commit/befd764cb6145432af47124164cce2ee0b71ff2a) |

**Regression evidence:** Offline uv fixtures with Python 3.12 and 3.14 exercise resolver backtracking, truly incompatible requirements, Python metadata, environment markers, multiple custom/Bench-only apps, direct Git and local editable sources, and drift after resolution. They verify that dependency failures stop site hooks, diagnostics retain the dependency chain without credentials, and the JSON inventory omits source URLs, paths and ref text. Stubbed stage execution asserts a Stage 09 dependency failure never reaches Redis or site database creation. Actual upstream source checks cover Bench 5.31.1 and the v15/v16 bootstrap and URL contracts. These assertions do not by themselves establish a running deployment.

**Upstream behavior:** Bench 5.31.1's `init` calls `get-app`, and its environment setup also installs Framework if the checkout is already present. RC.8 calls the pinned Bench setup methods before moving the verified checkouts into `apps/`. `Bench.apps.sync()` registers apps without running a Python install. JavaScript preparation retains `yarn install --check-files`, as used by Bench for these majors. The tested `_new_site` implementations select Framework plus explicitly configured/requested site apps; simply registering a package in Bench does not put it on the site.

**Container plan and web configuration checks:** Network-disabled Ubuntu 24.04 and 26.04 containers passed Production/ERPNext + HRMS plan smoke tests for both Frappe majors with a read-only timezone database. The full regression suite also ran in a disposable Ubuntu 26.04 container with Nginx 1.28.3. `nginx -t` passed for both generated HTTP and HTTPS configurations using a temporary certificate. These were not public TLS or systemd tests.

**Ubuntu 24.04 targeted runtime — PASSED:** The v15 compatibility set above completed real Bench initialization, combined Python installation, registration and Yarn preparation with Node 22.23.5, Python 3.12.16, uv 0.13.10 and Bench 5.31.1. Both dependency checks passed. The `root:root`/`0600` inventory recorded `holidays 0.109`, `python-dateutil 2.9.0.post0`, and `botocore 1.34.162` alongside the verified Git revisions. This was a pre-site container test; no MariaDB site, assets, deployment services or reboot acceptance was tested.

**Ubuntu 26.04 targeted runtime — Python passed; full preparation incomplete:** With the exact RC-055 app revisions, Node 24.23.0, Python 3.14.10, uv 0.13.10 and Bench 5.31.1, RC.8 initialized Bench, installed the combined Python environment and registered the apps. Both `uv pip check` (227 installed distributions including seeded pip) and `pip check` passed in the running container. Installed metadata confirmed `holidays 0.109`, `python-dateutil 2.9.0.post0`, `botocore 1.44.19` and Frappe Flow `0.1.28` editable from the Framework checkout. The outer 15-minute container limit expired during JavaScript preparation, before the end-of-stage checks or inventory write. This is evidence for the actual Python correction, not a pass for all of Stage 09, all of Stage 11, or clean-VM acceptance.

**RC.8 live result for RC-055:** The original v16 ERPNext + HRMS dependency conflict did not recur in the live production-profile retest. That run completed dependency preparation, site application installation and Supervisor setup, but did not complete installation. See RC-056 below.

## RC-056 — Fail2ban startup readiness

**RC.8 live result: Automated installation failed at Stage 13; manually recovered with infrastructure and browser access validated.** The clean host was Ubuntu Server 26.04 LTS Minimal amd64 under KVM, with 2 vCPU, 4 GiB installed RAM (~3.3 GiB visible), 60 GB disk, and ~4 GiB swap. The profile was Frappe v16 with ERPNext and HRMS, Production over HTTP, with UFW and Fail2ban selected, two Gunicorn workers and one background worker per group. Versions: Frappe 16.63.1, ERPNext 16.62.0, HRMS 16.60.2, Python 3.14.10, Bench 5.31.1, Node 24.23.0, Yarn 1.22.22 and MariaDB 11.8.6. The installer resolved `holidays 0.109` and `python-dateutil 2.9.0.post0`, installed Python and JavaScript dependencies, created the site, installed its apps, and configured Supervisor. RC-055 passed for this combination.

The `Type=simple` Fail2ban unit reported active before its control endpoint and SSH jail were ready. The immediate jail check failed; automated Nginx configuration and Stage 14 never ran. Fail2ban subsequently answered `pong` and reported the active `sshd` jail using the systemd journal backend without a configuration change or reinstall.

**Manual recovery:** The operator used the original RC.8 Nginx renderer. An immediate request after a manual reload hit the previous default virtual host and returned 404. A controlled restart and bounded API check with the same generated config succeeded. Direct and proxied API pings, Socket.IO polling handshake, untrusted-origin 403, backup and protected-private route 404s, denied web-account access to site configuration, active services, seven running Supervisor processes, and basic browser access were verified. No Nginx errors were observed at validation time. Standard `bench restart` and `bench restart --web` passed; database backup and restoration were operator-confirmed. The later recovered environment had six site apps and 234 compatible Python packages; additional apps were **not** installed by the original unattended run. This is not evidence of complete browser workflows, native PDF, attachment restoration, a WebSocket upgrade, reboot persistence, or other skipped Stage 14 checks.

| Service | RC.9 readiness review |
|---|---|
| MariaDB | Reviewed Ubuntu units use `Type=notify`; the installer also validates SQL over the local socket, runtime parameters and root authentication. No new startup workaround. |
| Supervisor and Redis | Supervisor's unit does not wait for XML-RPC readiness. Stage 10 now checks for a valid daemon PID through its control interface before the first `supervisorctl update`: at most 15 attempts, 1-second pauses, 2-second command limits with up to 1 second of kill grace. Existing Redis cache/queue `PING` and Supervisor process-group retries remain. |
| Gunicorn and Socket.IO | Existing direct Gunicorn `pong` retries after startup and restart remain. Final validation retains separate Socket.IO permissions, polling handshake and WebSocket upgrade probes with retries. |
| Nginx | Keeps config syntax validation, `enable --now`, graceful reload, and the bounded canonical API `pong` checks for HTTP and HTTPS. An HTTP success response containing the wrong body is not readiness. No global reload-to-restart change. |
| Fail2ban and final validation | After one restart, poll about once a second for active systemd state, client `pong`, and successful `sshd` status. A single 60-second monotonic deadline includes command execution and waits; each probe is capped at 3 seconds or the remaining budget, whichever is shorter. Timeout allows up to 5 more seconds for a classified diagnostic snapshot. Stage 14 reuses the readiness check and verifies enablement. No socket path is hardcoded, and no raw journal or client output enters the readiness diagnostics. |

**RC.9 development validation:** The complete suite passed, including Bash syntax, ShellCheck, embedded Python, upstream Bench and Frappe compatibility, resource and RC.8 resolver fixtures, secret redaction, generated HTTP/HTTPS `nginx -t`, and `git diff --check`. Service fixtures cover immediate and delayed readiness, activating/inactive/failed units, dead or hanging clients, missing jail, unexpected successful responses, invalid config, optional and no-SSH skips, single/multiple nonstandard ports, SSH exemption, Stage 13 failure gating, Stage 14 readiness, a delayed Supervisor RPC endpoint, and Nginx returning a transient old-vhost 404 before valid `pong`.

**Real daemon/client container tests:** Ubuntu 24.04's Fail2ban 1.0.2 and Ubuntu 26.04's 1.1.0 passed `fail2ban-client -t`, delayed server launch, `pong` and `sshd` status with `backend=systemd` configured and a non-default control endpoint. Packaged Supervisor RPC PID probes passed on both. These containers used real Fail2ban and Supervisor processes with a synthetic systemd activation signal for Fail2ban; they did not attest PID 1 service activation, real SSH journal traffic, nftables enforcement, or reboot behavior. `tests/integration-fail2ban.sh` reproduces the Fail2ban portion in a disposable container.

**RC.9 clean-VM acceptance — PENDING.** Retest the Ubuntu 26.04 Minimal/v16/ERPNext + HRMS/Production/HTTP case from a clean snapshot with UFW and Fail2ban selected, then run T02 on Ubuntu 24.04 Minimal. Confirm all 14 stages including readiness and Nginx activation, both dependency checks, inventory ownership/mode, exact site apps, asset build and migration, SSH/firewall behavior, browser workflows, native PDF, authorized attachments, WebSocket upgrade, and reboot persistence. Test v15 and the other HTTPS/custom/private profiles separately. Do not publish real hostnames, addresses, customer data or credential material.

## Development checks

```bash
./tests/validate.sh
# Optional: test generated HTTP and HTTPS configurations with a local Nginx binary.
NGINX_TEST_BIN=/path/to/nginx ./tests/validate.sh
```

The test requires Bash, ShellCheck, Git, jq, Python 3.11+ and uv. `OSDUO_TEST_UV` selects an absolute uv path and `OSDUO_TEST_PYTHON` selects the fixture interpreter. Optional Nginx configuration testing also uses OpenSSL to create a disposable certificate. It uses temporary fixtures, no `sudo`, no running services and no real credentials or deployment.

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

Compared the generic installer with the v15 Bash sequence and the v16 dependency, Bench, site and production roles, related playbooks and deployment notes. The follow-ups below reflect the RC.4 audit; see the Attempt 5 record for later VM evidence. The referenced deployments do not establish acceptance for the combined installer or every application combination.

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

`./tests/validate.sh` runs without a database. For direct upstream compatibility, point `OSDUO_UPSTREAM_DIR` at snapshots containing `15-installer.py`, `15-database.py`, `16-installer.py`, `16-database.py`, and optionally `bench-reload.py`, `15-url.py` and `16-url.py` (upstream `frappe/installer.py`, `frappe/database/__init__.py`, `bench/utils/bench.py` and `frappe/utils/data.py` at the revisions in the compatibility matrix). The source tests use fixture storage/configuration; they do not equate that with a real database or live HTTPS.

The optional `tests/integration-bootstrap.sh` is for a **disposable Ubuntu Docker container**, run as root with a read-only checkout, no published ports, and no host service/config mounts. Use matching APT packages and the correct PDF runtime. Create the `frappe` account with a home directory and login shell. Use `bash tests/integration-bootstrap.sh 15 5` on Noble for the T01 application set or `bash tests/integration-bootstrap.sh 16 1` on Resolute for standalone. Profile `3` selects ERPNext + HRMS. `OSDUO_TEST_DEPENDENCIES_ONLY=yes` verifies Bench, the jointly resolved environment and the protected inventory without starting MariaDB or creating a site. `OSDUO_TEST_FULL=yes` adds app install/build/migrate, HTTP/access/service checks and native PDF. `OSDUO_TEST_ADMIN=yes` adds password-authenticated Bench restarts and standard backup verification. `OSDUO_TEST_BOOTSTRAP_FAILURE=yes` injects a nonexistent database identity and verifies cleanup instead. The address mapping below is a container-only fixture, not an installer or deployment workaround.

Example T01 application integration from the repository root:

```bash
docker run --rm --cpus=2 --memory=5g \
  --mount "type=bind,source=$PWD,target=/checkout,readonly" \
  --add-host frappe.example.org:127.0.0.1 \
  -e OSDUO_TEST_FULL=yes -e OSDUO_TEST_ADMIN=yes ubuntu:24.04 bash -ec '
    export DEBIAN_FRONTEND=noninteractive
    apt-get update
    apt-get install -y --no-install-recommends curl ca-certificates gpg python3-apt
    (
      source /checkout/install.sh
      systemctl() { return 0; }  # Container only: no systemd
      systemd-detect-virt() { echo none; }
      detect_host
      VERSION=15 TARGET=$OS_VERSION SITE=frappe.example.org TLS=1 FIREWALL=n BAN=n
      set_versions "$VERSION" "$TARGET"
      trap cleanup EXIT
      start_log
      package_setup
      mv "$LOG" /tmp/osduo-packages.log
      rmdir /var/log/osduo-frappe
      LOG=
    )
    useradd -m -U -s /bin/bash -G sudo frappe
    bash /checkout/tests/integration-bootstrap.sh 15 5
  '
```

### RC.4 container evidence

- **Ubuntu 24.04 / Frappe v15 / MariaDB 10.11.14 / Redis 7:** Real initialization reached a complete Framework schema, verified Administrator credentials and `frappe` registration without an early Supervisor restart. An earlier container run reproduced a stale Framework-only module map during ERPNext's setup hook: it resolved an ERPNext DocType under `frappe.core`. After separating package preparation from site installation and refreshing the cache, a fresh container installed ERPNext 15.127.0, HRMS 15.64.10 and India Compliance 15.33.2. It built assets, migrated the site, and passed the Supervisor, Gunicorn, Nginx, scheduler, public/private file and realtime probes. The final site had 877 tables and no temporary provisioning account or credential directory. RC.4 does not retry or overwrite a partial site.
- **Ubuntu 26.04 / Frappe v16 / MariaDB 11.8.6 / Redis 8:** Real standalone bootstrap, asset build, migration, scheduler, Supervisor child processes, direct Gunicorn, and Nginx passed in a disposable container. Actual web-user access checks passed for compiled assets, public files and the realtime socket, with HTTP private-file denial, protected credentials and cross-origin rejection. Forced fixture failure against a nonexistent identity produced a sanitized `CommandFailedError` trace, preserved partial state and left no temporary credentials or provisioning account.

Neither row is equivalent to an Ubuntu Server VM installation. Systemd activation and reboot were not exercised in Docker.

## Ubuntu VM acceptance matrix

Use a clean snapshot for each test. Capture image/version, OS updates, installed app commit IDs, installer revision, resource utilization, and a redacted report. Exercise both default development and production modes across the matrix.

| Ubuntu Server (amd64) | Frappe | Profile/smoke focus | Status |
|---|---|---|---|
| 24.04 Minimal | v15 | T01 ERPNext + HRMS + India Compliance, 2 vCPU/4 GiB and patched Qt | **CLOSED — PASSED** on RC.5 Attempt 5; Attempts 1–4 failed; final-release regression pending |
| 24.04 Minimal | v16 | T02 ERPNext + HRMS | RC.9 pending |
| 24.04 Minimal | v16 | Standalone, upstream MariaDB, Chromium | Pending |
| 24.04 Full | v15 | ERPNext + HRMS | Pending |
| 24.04 Full | v16 | ERPNext + HRMS | Pending |
| 26.04 Minimal | v15 | MariaDB 11.8/Redis 8, patched Qt and 2 vCPU/4 GB | Pending |
| 26.04.1 LTS Minimal | v16 | T04 Business Connect and CRM | Attempt 1 **CLOSED — FAILED** on RC.5; Attempt 2 **CLOSED — PASSED** on RC.6 |
| 26.04 LTS Minimal | v16 | ERPNext + HRMS, Production/HTTP, UFW and Fail2ban | RC.7 **FAILED** at Stage 11 (RC-055); RC.8 **FAILED** at Stage 13, manually recovered (RC-056); RC.9 pending |
| 26.04 Full | v15 | Standard + multiple custom apps | Pending |
| 26.04 Full | v16 | Production with public HTTPS | Pending |

### Cross-cutting acceptance

| Scenario | Evidence required | Status |
|---|---|---|
| Standalone Frappe | Exact site app list contains only `frappe`; login and create a document | Pending |
| ERPNext + HRMS | Dependency order; successful migration; create and review a record in each app | Pending |
| Standard add-ons | Test India Compliance, CRM, Helpdesk + Telephony, and Insights on both versions; verify browser routes/assets | India Compliance passed as part of the T01 v15 stack; broader coverage pending |
| v16 Business Connect | CRM and supplied Business Connect app start and migrate; ERPNext/HRMS absent | Passed for T04 on RC.6 |
| Multiple custom apps | Public branch and tag checkouts, dependency order, one Bench-only selection, and a controlled unresolved-dependency rejection | Pending |
| Private GitHub PAT | Fine-grained and classic credential flow under app user; clean remotes; audit argv/logs/scratch paths and interrupt during clone | Pending |
| Database restoration | SQL integrity, non-root Bench restore, optional archives, preserved destination DB credentials, encryption and integrations isolation | T01 same-site database and file restore passed; T04 same-site restore tester-confirmed, non-empty attachment restore not established; fresh-server recovery pending |
| PDF generation | Frappe v15 patched Qt and v16 Chromium render actual print formats with headers, fonts and an asset | Native and browser PDF passed over HTTP in T01 and T04; public HTTPS VM checks pending |
| File and realtime security | Anonymous/authorized private paths, no direct protected access, static asset load, rejected spoofed origin, authenticated browser WebSocket | T01 and T04 public/private attachments and authenticated realtime passed; broader scenario coverage pending |
| Reboot persistence | All enabled units and Supervisor children return; check ping, Redis, workers, scheduler, firewall and swap | T01 and T04 HTTP deployments recovered; firewall, scheduler-triggered execution and Frappe Flow persistence not established |
| Public HTTPS | Real DNS and inbound validation, trusted browser certificate, HTTP redirect, renewal dry-run, canonical URL, and failed-issuance behavior | Pending |
| Network and failure safety | Nonstandard/socket-activated SSH port, preexisting UFW rules, Fail2ban, no guest-agent channel, insufficient storage, existing DB/port rejection and cleanup on fault | Pending |

Before changing any row to passed, record **actual VM evidence** for that row. Do not mark a deployment validated merely because preflight, static checks or the localhost ping passed.
## RC.5 architecture and defect register

The v15 Bash reference uses `bench setup supervisor` and adjusts the result. Bench 5.31.1's template names groups using the Bench directory basename; its restart implementation selects web or web plus workers and deliberately leaves Redis alone. RC.5 adopts those **group** names and removes the custom `supervisor_restart_cmd` override. It retains the root-owned split fragments because Redis must start before bootstrap and the upstream defaults do not supply the exact loopback, Unix-socket ownership, runtime environment, logging and worker-count policy. Do not symlink application-writable generated configurations into `/etc`.

| Area | RC.5 decision |
|---|---|
| Bench and applications | Use stock `init`, `get-app`, `install-app`, `clear-cache`, `build` and `migrate`. Retain verified refs, dependency order, cache refresh, scoped PAT helper and detached `FRAPPE_DOCKER_BUILD` provisioning: the Bench init reload can run before production flags exist. |
| Site and database | Retain the in-process bootstrap adapter: it passes secrets on stdin, protects the SQL client password, validates schema and avoids interactive rollback. Socket-root policy and scoped grants remain unchanged. |
| Redis and Supervisor | Keep loopback-only protected cache/queue configs, early activation, root-controlled fragments and two worker groups. Replace the custom restart override with the stock `frappe-bench-{web,workers,redis}` contract. Apply Supervisor mode only after app configuration and direct readiness. |
| Nginx and Socket.IO | Keep explicit Host and Origin checks, trusted headers, private X-Accel mapping, backup denial, exact service-user ACL probes, Unix socket and certificate/renewal workflow. Stock `bench setup production` is not a safe drop-in replacement. |
| Runtime and validation | Keep version-specific APT/Python/Node/Yarn setup; privileged host commands use system paths, application commands use the controlled app PATH and the service definitions use the same PATH. Keep active readiness and exposure probes; PDF now uses native engines with an HTTP(S) dependency and parsed content. Queue execution, interactive sessions and reboot are extended acceptance tests. |
| Administration | Stock Bench build/get-app/migrate/backup/restore commands are not wrapped. `bench update` uses the same reload code; review refs/dependencies and take verified backups before updating. Updating production apps was not used as a test. Stock restore has a SQL-client process-argument limitation; see the restoration guide. |

| ID | RC.5 change or acceptance requirement |
|---|---|
| RC-029 | Resolve each known executable in the app environment; never extend root PATH. |
| RC-030 | Compare live Gunicorn PATH to the controlled application PATH. |
| RC-031 | Probe runtime as an unprivileged account after APT and as the app user before Bench. |
| RC-032 | Report PDF executable path and version. |
| RC-033 | Parse native PDF output and verify pages and expected text. |
| RC-034 | Test restricted PATH with rejected shadow/unpatched binaries. |
| RC-035 | Reviewed root/system versus app runtime command resolution; no binary symlinks added for PDF. |
| RC-036 | Container harness calls the installer validation functions; see actual evidence below. |
| RC-037 | Require a real canonical stylesheet retrieval and PDF content that depends on it. |
| RC-038 | Separate the canonical URL from loopback Gunicorn. |
| RC-039 | Exercise an ERPNext standard Item Group PDF in the application-profile integration case; repeat document download in the browser. |
| RC-040 | Document trusted-edge settings and PDF route checks; live edge acceptance still required. |
| RC-041 | Set typed Supervisor mode after service readiness, keeping systemd mode disabled. |
| RC-042 | Use standard Bench restart groups; optional container test checks changed PIDs under password-protected sudo. |
| RC-043 | Require the real `get_url()` and exercise upstream HTTP/HTTPS URL functions with fixture configuration. |
| RC-044 | Remove restart override; retain only justified custom security and deployment behavior described above. |
| RC-045 | Owner-only backup directory, blocked HTTP route and explicit export precautions. |
| RC-046 | Restore guide covers integrity, isolation, minimum scoped grants, immediate cleanup and upstream limitations. |
| RC-047 | Separate reference-only change-impact assessment; no deployment changes. |
| RC-048 | Verify effective settings, service PATH, actual render and backup privacy, not configuration presence alone. |

Additional integration findings: Frappe's typed `set-config` parses Python literals, so the production flag must be `True`; `true` failed with `ValueError`. Container root without `CAP_SYS_PTRACE` could not read the app UID's `/proc/<pid>/environ`; the validator now reads it as the exact process owner. Chrome's package wrapper writes MIME setup files even for `--version`; the pre-account probe supplies an isolated temporary home.

### RC.5 development and container evidence

**RC-049 — Chrome HTTP print navigation:** Chrome 158 returned `ERR_BLOCKED_BY_CLIENT` before the expected DevTools event, surfacing upstream as `CancelledError`. HTTPS rendered without an exception. Explicit HTTP-only v16 installs now use a root-owned, exact-host `HttpAllowlist`; no global downgrade, TLS bypass, browser flag override, source patch or old browser pin is used.

- **Static, fixture and extracted upstream code:** Bash syntax, ShellCheck 0.11.0, embedded Python, whitespace, generated HTTP/HTTPS Nginx syntax and the existing regression suite passed. Added restricted PDF PATH and typed production-flag regressions. The actual v15/v16 `get_url()` bodies were exercised with HTTP and HTTPS configuration, and the Bench 5.31.1 provisioning reload guard was tested using upstream source.
- **Ubuntu 24.04 / v15 T01 app stack:** Real Frappe, ERPNext, HRMS and India Compliance installation and migration passed. A targeted retest after correcting typed flags and the process-owner PATH check passed HTTP, native patched-Qt PDF with canonical resources, standard ERPNext Item Group printing using an in-memory document, backend listener restrictions, realtime and file access probes. Both stock Bench restart modes with normal sudo authentication changed exactly the expected process PIDs. Stock backup produced readable database/file archives; Nginx could neither open nor serve the actual site config backup.
- **Ubuntu 26.04 / v15 standalone:** After reusing the isolated runtime setup and retesting the corrected Stage 12/validation functions, real native PDF over HTTP and locally trusted HTTPS passed. An additional test switched to a fixture TLS edge proxy forwarding to the backend's HTTP listener and verified the HTTPS canonical PDF and realtime. Both stock Bench restart variants and protected backup passed. The trusted fixture certificate and hostname mapping existed only in the disposable test environment.
- **Ubuntu 24.04 and 26.04 / v16 standalone:** Real Frappe `8b19f8c8e334` bootstrap, assets and migration passed with MariaDB 11.8 and Redis 7/8 respectively. Corrected Stage 12 and subsequent functions passed canonical HTTP, native Chrome PDF, live Gunicorn PATH, file access, realtime, anonymous backup denial and loopback checks. Both Bench restart variants and stock backup passed. The 26.04 container also passed locally trusted HTTPS and fixture TLS edge-to-HTTP PDF and realtime without the Chrome HTTP exception.

The container runs exercised real installer functions but did not constitute uninterrupted fresh runs of the final source or systemd-backed installations. The initial container APT provisioning attempts were repeated with a no-systemd shim. Browser, same-site restore and reboot results for RC.5 are recorded separately in the T01 VM record above; RC.4 manual recovery remains historical evidence only.
