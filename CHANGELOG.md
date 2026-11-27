# Changelog

## 1.0.0 — release candidate, VM acceptance pending

- Single-file interactive installer for Frappe v15/v16 with five profiles, release-specific Ubuntu dependencies, custom GitHub branches/tags, and repository-scoped temporary PAT authentication.
- Dedicated application user and isolated runtimes; schema-scoped database provisioning with MariaDB root socket authentication retained.
- Supervisor-managed Redis, Gunicorn, Socket.IO, scheduler and workers; Nginx with restricted upstreams and file ACLs; optional UFW, Fail2ban and Let's Encrypt HTTP-01.
- Read-only planning, fresh-server preflight, secret-safe cleanup and a post-installation check report.
- Documented restoration, application maintenance and acceptance tests. No automatic backup schedule.
