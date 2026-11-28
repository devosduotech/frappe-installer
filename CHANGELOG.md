# Changelog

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
