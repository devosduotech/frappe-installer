# Changelog

## v1.0.0-rc.9 — RC-056 service readiness; clean-VM acceptance pending

- Wait for Fail2ban to be active, answer `ping` with `pong`, and report the `sshd` jail before configuring Nginx. The 60-second readiness budget includes probe execution and sleep, with no extra restarts. On failure, append classified service, client and journal diagnostics to the restricted log and stop.
- Check the Supervisor RPC endpoint before the first Redis configuration update. Keep existing Redis, Gunicorn, Socket.IO and Nginx application probes and the Nginx reload architecture.
- Print Bench login and directory commands for the selected application user. Do not run Bench as root to work around `sudo`'s PATH.
- The [RC.8 live test](docs/TEST_RESULTS.md#rc-056--fail2ban-startup-readiness) passed RC-055 for the tested stack but failed automation at Stage 13. Later manual recovery did not execute Stage 14. The dependency resolver and protected inventory from RC.8 are unchanged.

## v1.0.0-rc.8 — RC-055 dependency resolution

- **Fixed:** RC.7 failed at Stage 11 on Ubuntu 26.04 Minimal, Frappe v16, ERPNext + HRMS, Production. Resolving apps separately let `holidays 0.110` select `python-dateutil 4.0.0`, outside the constraints imposed by Frappe and botocore. The proposed repair was dry-run only.
- **Changed:** Verify and stage Framework and the selected apps, create an empty Bench environment, then jointly resolve and install all editable apps (including Bench-only apps). Use Bench registration and the same Yarn command without a subsequent per-app Python install. Check dependencies before creating the site, before site app hooks, and during final validation. There is no hardcoded `holidays` or `python-dateutil` pin.
- **Added:** Sanitized UV diagnostics and a root-only JSON inventory with runtime versions, app versions and verified commits, and installed packages and source types. It omits source URLs and is not a reproducibility guarantee.
- **Validation:** The [RC.8 retest](docs/TEST_RESULTS.md#rc-056--fail2ban-startup-readiness) passed RC-055 for the tested stack but stopped at Stage 13 and was manually recovered. T01 and T04 retain their historical acceptance scope.

## v1.0.0-rc.7 — RC-054 development-validated; live VM acceptance pending

- Include `nano` in the common APT dependencies on both supported Ubuntu releases, with no extra installation stage, prompt or installer-managed editor selection.
- Recommended for development and testing provisioning, subject to live VM acceptance. RC.7 is the baseline for T02.

## v1.0.0-rc.6 — T04 Attempt 2 CLOSED — PASSED

- RC-050: Show GitHub repository URLs during interactive entry, but omit them from summaries and installer logs. Keep PATs and passwords hidden; continue rejecting malformed, credential-bearing and duplicate repository URLs.
- RC-051–RC-053: Report independent CPU, OS-visible RAM, root, `/home` and `/var` resource checks. Require 3072 MiB of OS-visible RAM and recommend at least 4 GiB allocated, with swap guidance and read-only crash kernel diagnostics. No changes to worker defaults, kdump or kernel settings.
- T04 Attempt 2 passed all 14 stages on Ubuntu 26.04.1 Minimal with Frappe v16, CRM and Business Connect. The [acceptance record](docs/TEST_RESULTS.md#attempt-2--closed--passed) applies to the published RC.6 installer; T01 remains accepted on RC.5 only.

## v1.0.0-rc.5 — T01 CLOSED — PASSED

On 28 November 2026, T01 Attempt 5 passed all 14 automated stages with zero failed checks on a fresh Ubuntu 24.04 Minimal amd64 VM (installer commit `12e8844`). See the [acceptance record](docs/TEST_RESULTS.md#attempt-5--closed--passed) for the scope and follow-up tests.

- Resolve and execute the PDF runtime as the application user without widening root's PATH. Report its version and verify readable native PDF output whose content depends on a resource fetched through the real site URL.
- For v16 HTTP-only installations, allow exactly the selected hostname in Chrome's managed HTTP policy so native print navigation works. Other sites and HTTPS certificate verification are unaffected.
- Enable Supervisor mode only after app groups are ready. Verify `frappe.utils.get_url()` and use Bench's native restart group selection, including `--web`.
- Restrict backup traversal to the application user and block the web backup route. Clarify backup export and restoration precautions.

## v1.0.0-rc.4 — T01 Attempt 4 failed final validation

- Pass an explicit empty `install_apps` list to Frappe bootstrap, and validate the completed schema, site database identity, Administrator credential, registered app and scheduler state.
- Keep SQL import passwords in a short-lived `0600` MariaDB defaults file. Check both v15/v16 signatures and positional/keyword bindings; leave MariaDB root authentication unchanged.
- Suppress premature Bench reloads with its provisioning environment. Detach installation commands from the terminal, block privilege elevation for app provisioning, and bound commands that could otherwise wait for input.
- Record safe exception types, traceback frames, SQL error codes, operation names, and exit statuses without preserving raw credential-bearing output. Extend Nginx/public/private file and realtime socket checks.
- Refresh Frappe's cached module map after registering Bench packages and before running ERPNext or other app installation hooks. Test web-user ACL access by opening the file, not by querying the mode.
- Add fixture, upstream-source and disposable container tests; retain the T01 VM acceptance requirement.

## v1.0.0-rc.3 — T01 Attempt 3 failed at bootstrap

- Replace the `@@external_user` requirement with credential-free Unix socket login, effective identity, plugin and `mysql.global_priv` checks, plus a timed unprivileged rejection probe. Accept the distribution's disabled native-password fallback without changing the root account.
- Add nine configuration sections, vertically listed choices, field-specific retries, aligned summaries, 14 execution stages and TTY-only status colours. Plans and logs do not echo secrets or private GitHub repository URLs.
- Show progress through runtime downloads and checksums, installed runtime versions, verified repositories, Bench, individual applications, assets and services.
- Record T01 Attempt 2 as failed at the root authentication check, with the RC.2 fixes that passed on the VM.

## v1.0.0-rc.2 — development checks passed; VM retest pending

- Fix the T01 MariaDB startup blocker: write the server drop-in as `root:root` `0644`, verify readability as `mysql`, and report each required runtime parameter separately. Keep `utf8mb4_unicode_ci`, localhost binding, `local_infile=OFF`, and Unix socket root authentication mandatory.
- Parse APT's candidate separately from the installed state. Treat the QEMU agent as optional and verify the package, VirtIO channel, systemd unit and active status without overriding device-based activation.
- Accept existing active swap within 5% of target; offer a persistent supplement only for a larger deficit. Report the Linux login password purpose, split the setup stages, and show web, background and scheduler process counts.
- Set explicit ownership and modes for generated configs; verify service-account access where needed. Add regression tests for these corrections.

## v1.0.0-rc.1 — first release candidate

- Single-file interactive installer for Frappe v15/v16 with five profiles, release-specific Ubuntu dependencies, custom GitHub branches/tags, and repository-scoped temporary PAT authentication.
- Dedicated application user and isolated runtimes; schema-scoped database provisioning with MariaDB root socket authentication retained.
- Supervisor-managed Redis, Gunicorn, Socket.IO, scheduler and workers; Nginx with restricted upstreams and file ACLs; optional UFW, Fail2ban and Let's Encrypt HTTP-01.
- Read-only planning, fresh-server preflight, secret-safe cleanup and a post-installation check report.
- Documented restoration, application maintenance and acceptance tests. No automatic backup schedule.
