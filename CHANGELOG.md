# Changelog

## v1.0.0-rc.5 — T01 Attempt 5 pending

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
