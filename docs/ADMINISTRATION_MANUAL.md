# Administration manual

Examples use the default application user (`frappe`). Change it and the example FQDN to match your server.

| Component | Location |
|---|---|
| Application, Bench and site | `/home/frappe/frappe-bench`, `apps/`, `sites/<fqdn>/` |
| Managed runtime | `/opt/osduo-frappe`; app-user managed Python and Bench under `~/.local` |
| MariaDB config | `/etc/mysql/mariadb.conf.d/99-osduo-frappe.cnf` |
| Supervisor | `/etc/supervisor/conf.d/osduo-{redis,app}.conf` |
| Nginx | `/etc/nginx/conf.d/{00-osduo-log-format,10-osduo-frappe}.conf` |
| Socket.IO | `/var/lib/osduo-frappe/realtime/socketio.sock` |
| Logs | `/var/log/osduo-frappe/` (root only), Nginx and the service journal |

```bash
sudo -iu frappe
cd ~/frappe-bench
bench --version
bench version
bench --site frappe.example.org list-apps
bench doctor
exit
sudo supervisorctl status
sudo nginx -t
sudo systemctl status mariadb supervisor nginx
sudo ss -lntp
```

MariaDB (`3306`), Gunicorn (`8000`), Redis queue (`11000`) and Redis cache (`13000`) should bind **only** to `127.0.0.1`; the site uses MariaDB's Unix socket. Socket.IO runs on a Unix socket accessible to Nginx. Do not enable the separate system Redis service or expose backend ports. As the app user, `bench restart` uses the configured Supervisor command for the OSDuo application processes and may request normal sudo authentication. For a targeted restart, use `sudo supervisorctl restart 'osduo-web:*'`, and recheck the API. Do not replace the installed Supervisor/Nginx config with `bench setup production`. The installer does not use the administrative restart command during provisioning.

The MariaDB drop-in is `root:root` `0644` and must be readable by `mysql`. RC.3 verifies `root@localhost` with a credential-free client, an active `unix_socket` plugin, and an effective socket authentication method in `mysql.global_priv`. The only accepted password alternative is the distribution's `mysql_native_password` method with its disabled sentinel. A credential-free attempt from `nobody` must receive a MariaDB authentication denial. The installer neither changes the root methods nor logs authentication metadata.

Nginx configuration is `root:root` `0644`; the root-managed Supervisor and Fail2ban fragments are `0640`. Bench Redis configs are application-user-owned `0600`; the installer log is root-only. No custom systemd unit or drop-in replaces the vendor units. On KVM/QEMU, check `systemctl is-active qemu-guest-agent.service` if the optional package is installed and the VirtIO channel is present. The packaged device activation is retained.

Site and common config should be app-user-owned `0600`; treat them and database backups as secrets. Nginx has traverse-only ACLs on parent directories and read ACLs on specific assets and upload trees. Never `chmod -R 755` the user's home. If an app replaces a static tree during an update, [restore only that tree's ACLs](CUSTOM_APP_MANAGEMENT.md#refresh-public-asset-acls).

The Nginx account must be able to read public files and the narrow private attachment tree for authorized internal delivery, but cannot enter private backup directories or read site configuration. The final checks verify public HTTP file delivery, anonymous/private denial, restricted configuration permissions, and realtime socket ownership.

The app user belongs to `sudo` but the installer does not grant passwordless sudo or edit SSH configuration. Inspect `sudo ufw status numbered` and `sudo fail2ban-client status sshd` after provisioning. Active UFW policies and SSH rules are retained; review preexisting rule precedence separately. If an SSH exemption was set for the installer connection, review whether to retain it. Do not enable an inactive firewall with custom rules from your only remote session.

For Let's Encrypt, keep public TCP 80 and the ACME path reachable and verify renewal:

```bash
sudo systemctl list-timers certbot.timer
sudo certbot renew --dry-run
sudo nginx -t
```

Update the OS packages and app-user runtimes through planned maintenance; refresh browser and OS dependencies promptly. Take and verify a manual backup before changes. The installer configures **no automatic backup schedule**.

## Using an existing reverse proxy

1. Install in **HTTP only** mode. Terminate HTTPS at the edge, use the configured FQDN as both browser hostname and upstream `Host`, and forward HTTP/1.1 WebSocket upgrades. Permit the backend HTTP listener only from the edge at the firewall and/or bind it to a dedicated private interface. For local health checks retain a loopback listener. Do not add a public backend bypass. Use TLS on the upstream leg if the backend network cannot be trusted.
2. The generated Nginx config ignores client-supplied `Forwarded` and replaces `X-Forwarded-*`. Leave that behavior as the default. If client IPs are needed, have the edge overwrite `X-Real-IP` with the actual client IP. Set `set_real_ip_from` to **only** the edge's actual `/32` or `/128` (not an entire client network), `real_ip_header X-Real-IP;` and `real_ip_recursive off;` on the backend virtual host. Keep passing the sanitized `$remote_addr` to Gunicorn and Socket.IO.
3. On a dedicated, edge-only HTTP listener carrying exclusively TLS-terminated traffic, change `X-Forwarded-Proto` and `X-Forwarded-Scheme` to literal `https` and `X-Forwarded-Port` to `443` in **both** proxied locations; never copy arbitrary incoming forwarded scheme or port. Adjust the exact Origin and same-origin polling Referer maps to the public `https://<fqdn>` (keep the deny default). If mixing direct and proxied traffic is unavoidable, use distinct listeners or map the **original socket peer** (`$realip_remote_addr`) to explicitly approved values.
4. Set the site canonical URL with `bench --site frappe.example.org set-config host_name https://frappe.example.org`, then clear cache. Test Nginx with `sudo nginx -t` before reload. From a client, verify correct HTTPS links, secure cookies, logged client IP, WebSocket upgrade, authenticated realtime events and rejection of an unrelated Origin. Keep redirects at the edge.
