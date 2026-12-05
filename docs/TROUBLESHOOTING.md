# Troubleshooting

If native PDF validation fails, check the executable path/version reported as the app user, the effective `frappe.utils.get_url()` result in `bench --site <fqdn> console`, and reachability of a print asset from the application server using the canonical URL and normal certificate verification. A local Nginx ping alone does not verify DNS, edge routing or TLS trust. Do not append port `8000`, expose Gunicorn, edit hosts files, or reinstall a healthy PDF package to fix URL or PATH configuration.

Review the failed stage, operation, exit status and sanitized diagnostic in `/var/log/osduo-frappe/install.log` as root. Never publish an unreviewed log or a site configuration. RC.4 retains exception types, selected traceback frames and SQL error codes; raw credential-bearing output, exception text, source lines and locals are not retained. A timeout generally exits `124` (`137` if killed after the grace period). The log may report that no structured diagnostic was available, for example if a subprocess was killed before reporting. Inspect app/Bench logs locally; they are separate from the installer log.

| Symptom | Check |
|---|---|
| Existing installation, package, path or port detected | Use another clean VM. Inspect `sudo ss -lntp`, `dpkg-query -l`, `/home` and existing database data. Do not remove an unknown service or database to make the installer pass. |
| Missing APT candidate or incompatible series | Confirm the server release, architecture, trusted mirrors and `universe`; inspect `apt-cache policy mariadb-server redis-server`. Do not mix Ubuntu codenames. |
| Patched Qt dependency check failed | Inspect the apt simulation and t64 dependencies. Do not install foreign libc packages or substitute unpatched Qt; use a supported VM target. |
| `bench: command not found` | Use `sudo -iu frappe` (substitute the selected application user), then `cd ~/frappe-bench` and `bench version`. Check `command -v bench`, `~/.local/bin/bench` and the PATH lines in `.profile` / `.bashrc` as that user. Do not use `sudo -E` to run Bench as root. |
| GitHub repo inaccessible | Verify the exact branch/tag, org SSO/approval, GitHub login and Contents read access. Private GitHub repos can return 404 for missing permissions. Do not disable TLS or use URL tokens. |
| Custom app dependency/identity failure | Check directory/package/distribution name, literal hooks and `tool.bench.frappe-dependencies`. Ensure mandatory apps are selected on the site. Fix or choose an appropriate ref; do not add arbitrary repositories to bypass the check. |
| MariaDB error 1698 during Bench restore | See [MariaDB error 1698 during Bench restore](#mariadb-error-1698-during-bench-restore). |
| RC.2 reported socket authentication failure despite a successful login | `@@external_user` can be `NULL` for a valid `root@localhost` session. A primary `mysql_native_password` entry in `mysql.user` does not rule out an alternative `unix_socket` method. Retest RC.3 on a clean snapshot; do not change the root account to satisfy RC.2. |
| RC.3 unprivileged probe did not reach an authentication rejection | Confirm the socket is live and reachable by `nobody`; a filesystem error, missing executable/unit, or timeout is not proof that MariaDB rejected a login. Inspect the MariaDB journal. Do not widen socket permissions blindly, set a root password, or publish authentication metadata. |
| MariaDB reports a different collation or settings | Check `stat -c '%U:%G %a' /etc/mysql/mariadb.conf.d/99-osduo-frappe.cnf` and `sudo -u mysql test -r /etc/mysql/mariadb.conf.d/99-osduo-frappe.cnf`. A root-side `mariadbd --print-defaults` can read files the service user cannot. Expect `root:root 644` and `utf8mb4_unicode_ci`; do not change the expected collation. Review the installer’s expected/actual report before restarting services. |
| Bench reports success but app is missing | As app user, check `bench version` and `bench --site <site> list-apps`. Check app logs and migrations before restarting live services. |
| ERPNext installation reports an ERPNext DocType under `frappe.core` | A Framework-only module map can survive registration in Redis. RC.4 clears the site cache after registering packages and before any site app hook. If a failed hook already wrote schema or app records, do not treat `list-apps` alone as proof of a complete install. |
| Stage 10 stops during bootstrap | An initial set of tables is not a working site. Look for `OSDUO exception`, `OSDUO frame`, `OSDUO reason`, the SQL diagnostic code and subprocess status. Do not use `new-site --force` or manually mark Framework installed. Retest on a clean snapshot. |
| Stage 09 reports Python dependency resolution or consistency failure (RC.8+) | Review `OSDUO app`, `Dependency diagnostic` and the exit status in the root-only log. Check compatible app refs, Python constraints, source access and the resolver's conflict chain. No Frappe site database was created at this point. |
| Stage 11 Python dependency check fails | RC.8 rechecks after bootstrap and before site app hooks. RC.7 checked after separate Python installs and could discard uv's diagnostic output. Use the read-only check below. Do not bypass validation or rerun the installer on this host. |
| Bench asks for sudo during installation | RC.4 should not prompt for a service restart during provisioning. Check the installer and Bench versions and the failed operation. Normal administrative `bench restart` after installation is different and still requires normal sudo authentication. |
| Redis or workers not ready | Use `redis-cli -p 11000 ping`, `redis-cli -p 13000 ping` and `sudo supervisorctl status`. Ensure the Ubuntu Redis service stays disabled and all four backend TCP listeners are loopback only. |
| Stage 13 stops waiting for Fail2ban | Check the restricted log for attempts, elapsed time, the last probe outcomes and classified journal entries. An active unit alone is not readiness. Use the [read-only checks below](#fail2ban-startup-diagnostics). Nginx is not configured if this gate fails. |
| Nginx fails or serves a wrong site | Check `sudo nginx -t`, certificate paths, log format include order and the `Host` header. The default HTTP vhost rejects unknown names. Inspect `sudo journalctl -u nginx` without publishing unreviewed output. |
| Frappe ping works but UI CSS is broken | Probe the actual CSS URL, inspect `sites/assets` links and use `namei -l` / `getfacl`. Reapply only [public asset ACLs](CUSTOM_APP_MANAGEMENT.md#refresh-public-asset-acls). |
| Socket.IO `403`, `502` or connection failure | Match the browser URL scheme and FQDN in the exact Origin map, check the Unix socket and Nginx `www-data` access, and verify HTTP/1.1 WebSocket upgrades at the edge. Do not make all origins trusted. |
| ACME failed | Check external TCP 80, exact public A/AAAA, CAA, NAT rules and `/var/log/letsencrypt/letsencrypt.log`. Check `certbot.timer` and renewal dry-run. No successful provisioning is claimed unless issuance, local trust and renewal test pass. |
| QEMU guest agent is not active | Check the `Candidate` field of `apt-cache policy qemu-guest-agent` separately from `Installed`. Confirm the package, the `/dev/virtio-ports/org.qemu.guest_agent.0` character device, and the packaged unit’s `LoadState`. Inspect `journalctl -u qemu-guest-agent.service` if the loaded service fails to start. Keep the vendor’s device activation; Frappe does not require the guest agent. |
| No supplemental swap was created | At most a 5% shortfall is accepted; a target of zero leaves allocation unchanged. Larger deficits require approval, ext4 and enough disk. Inspect `swapon --show` and `/etc/fstab`; do not remove existing swap or add duplicate entries. |
| Lost SSH reachability | Use the hypervisor console, inspect `ss -lntp`, `ufw status numbered` and Fail2ban. Fix the actual SSH port or approved source network. Do not reset the firewall or alter SSH authentication as a shortcut. |

On failure the installer does **not** delete Bench, databases, package installs or partial service configuration. Prefer reverting a VM snapshot for a new test. If recovering in place, record affected services, inspect state and follow the relevant administration procedure; a second installer run is not a resume.

Ordinary errors, SIGINT, SIGTERM and SIGHUP trigger cleanup. SIGKILL, power loss and a database outage can prevent it. Inspect `/run/osduo-frappe.*` and any `osduoprov…` account reported by the installer, use socket root to drop only the confirmed temporary account, and delete only the confirmed installer credential scratch directory. If `/usr/sbin/policy-rc.d` remains after a hard interruption, remove it **only** if the installer marker identifies it as temporary. Do not delete the site's credentials, database account or data files. Revoke a PAT if you suspect exposure.

## Fail2ban startup diagnostics

```bash
sudo systemctl status --no-pager fail2ban
sudo journalctl -u fail2ban.service -n 25 --no-pager
sudo timeout 3s fail2ban-client ping
sudo timeout 3s fail2ban-client status sshd
```

Keep raw status and journal output local; they can include addresses or configuration details. A missing endpoint suggests the server has not bound its configured socket or failed to start. A `pong` without `sshd` status means the server is reachable but the jail is not ready. Check the service and configuration before restarting anything; do not disable Fail2ban or loosen SSH policy to pass the installer. On RC.8 a jail that became ready after the failure did **not** resume the installation or run Nginx and Stage 14 automatically.

## Python environment diagnostics

From the Bench directory as the application user (not root):

```bash
/opt/osduo-frappe/bin/uv --offline --no-cache pip check --python "$PWD/env/bin/python"
/opt/osduo-frappe/bin/uv --offline --no-cache pip tree \
    --python "$PWD/env/bin/python" --invert --package python-dateutil --show-version-specifiers
```

The second command traces the distribution involved in RC-055; replace it when investigating another conflict. RC.7 with ERPNext could install `holidays 0.110`, which requires `python-dateutil>=4,<5`, conflicting with Frappe and botocore below 3. Downgrading only `python-dateutil` would leave `holidays` broken. The proposed two-package repair was tested only as a dry-run on the partial VM. Prefer RC.9 from a clean snapshot. Distinguish `bench version` (apps in Bench) from `bench --site <fqdn> list-apps` (apps on a site). Never publish an unreviewed freeze, tree or installer log.

## MariaDB error 1698 during Bench restore

`(1698, "Access denied for user 'root'@'localhost'")` from a non-root Bench session is expected when Bench attempts to use MariaDB's socket-authenticated root account. Follow the [temporary administrator restoration procedure](DATABASE_RESTORATION.md).

| Scenario | What to do |
|---|---|
| Tried a password for MariaDB root | A password does not make the app user an OS-root socket client. Use `sudo mariadb` for account administration and the temporary database identity for Bench. |
| Created the temporary account but Bench still names `root@localhost` | Include `--db-root-username frappe_restore` explicitly, substituting your actual temporary username. Simply creating the account does not select it. |
| Access denied for the temporary account | Verify its username, local socket and password using the [authentication check](DATABASE_RESTORATION.md#3-verify-authentication). Use that same password at Bench's MySQL root password prompt. Do not pass it in command arguments. |
| The temporary account was already removed | Authentication failure is expected. If a new restore is necessary, repeat the procedure with a fresh temporary password and remove the account again immediately afterward. |
| Restore or migration failed | Remove any temporary restore administrator immediately and verify it is absent. Keep maintenance mode on, workers stopped and scheduling disabled. Review restricted logs and source/destination app versions, then resolve the issue or roll back to the verified snapshot before resuming. |

Do not change MariaDB root authentication, enable remote root access or keep a permanent privileged restore account.
