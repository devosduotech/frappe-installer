# Troubleshooting

Review the failed step in the terminal and `/var/log/osduo-frappe/install.log` as root. Never publish an unreviewed log or a site configuration. Output from credential-bearing or site-changing Bench commands is deliberately not captured in the installer log; inspect the restricted Bench/app logs locally and rerun only a reviewed diagnostic command as the app user.

| Symptom | Check |
|---|---|
| Existing installation, package, path or port detected | Use another clean VM. Inspect `sudo ss -lntp`, `dpkg-query -l`, `/home` and existing database data. Do not remove an unknown service or database to make the installer pass. |
| Missing APT candidate or incompatible series | Confirm the server release, architecture, trusted mirrors and `universe`; inspect `apt-cache policy mariadb-server redis-server`. Do not mix Ubuntu codenames. |
| Patched Qt dependency check failed | Inspect the apt simulation and t64 dependencies. Do not install foreign libc packages or substitute unpatched Qt; use a supported VM target. |
| `Bench` not found on fresh login | Check `sudo -iu frappe`, `~/.local/bin/bench` and the PATH lines in `.profile` / `.bashrc`. Do not replace system Python or run Bench as root. |
| GitHub repo inaccessible | Verify the exact branch/tag, org SSO/approval, GitHub login and Contents read access. Private GitHub repos can return 404 for missing permissions. Do not disable TLS or use URL tokens. |
| Custom app dependency/identity failure | Check directory/package/distribution name, literal hooks and `tool.bench.frappe-dependencies`. Ensure mandatory apps are selected on the site. Fix or choose an appropriate ref; do not add arbitrary repositories to bypass the check. |
| MariaDB root access denied from Bench | OS root normally authenticates via Unix socket; use the [temporary admin restore procedure](DATABASE_RESTORATION.md) for Bench, not a root password or an authentication plugin change. |
| Bench reports success but app is missing | As app user, check `bench version` and `bench --site <site> list-apps`. Check app logs and migrations before restarting live services. |
| Redis or workers not ready | Use `redis-cli -p 11000 ping`, `redis-cli -p 13000 ping` and `sudo supervisorctl status`. Ensure the Ubuntu Redis service stays disabled and all four backend TCP listeners are loopback only. |
| Nginx fails or serves a wrong site | Check `sudo nginx -t`, certificate paths, log format include order and the `Host` header. The default HTTP vhost rejects unknown names. Inspect `sudo journalctl -u nginx` without publishing unreviewed output. |
| Frappe ping works but UI CSS is broken | Probe the actual CSS URL, inspect `sites/assets` links and use `namei -l` / `getfacl`. Reapply only [public asset ACLs](CUSTOM_APP_MANAGEMENT.md#refresh-public-asset-acls). |
| Socket.IO `403`, `502` or connection failure | Match the browser URL scheme and FQDN in the exact Origin map, check the Unix socket and Nginx `www-data` access, and verify HTTP/1.1 WebSocket upgrades at the edge. Do not make all origins trusted. |
| ACME failed | Check external TCP 80, exact public A/AAAA, CAA, NAT rules and `/var/log/letsencrypt/letsencrypt.log`. Check `certbot.timer` and renewal dry-run. No successful provisioning is claimed unless issuance, local trust and renewal test pass. |
| QEMU guest agent is not active | Enable the guest-agent channel at the hypervisor and start it when available; Frappe does not require it. |
| Lost SSH reachability | Use the hypervisor console, inspect `ss -lntp`, `ufw status numbered` and Fail2ban. Fix the actual SSH port or approved source network. Do not reset the firewall or alter SSH authentication as a shortcut. |

On failure the installer does **not** delete Bench, databases, package installs or partial service configuration. Prefer reverting a VM snapshot for a new test. If recovering in place, record affected services, inspect state and follow the relevant administration procedure; a second installer run is not a resume.

Ordinary errors, SIGINT, SIGTERM and SIGHUP trigger cleanup. SIGKILL, power loss and a database outage can prevent it. Inspect `/run/osduo-frappe.*` and any `osduoprov…` account reported by the installer, use socket root to drop only the confirmed temporary account, and delete only the confirmed installer credential scratch directory. If `/usr/sbin/policy-rc.d` remains after a hard interruption, remove it **only** if the installer marker identifies it as temporary. Do not delete the site's credentials, database account or data files. Revoke a PAT if you suspect exposure.
