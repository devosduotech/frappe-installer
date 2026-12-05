# OSDuo Frappe Installer

An interactive, standalone Bash installer for Frappe Framework v15 and v16 on **fresh, dedicated Ubuntu Server 24.04 or 26.04 LTS amd64 VMs**. It sets up one site with MariaDB, Bench-managed Redis, Supervisor and Nginx. ERPNext and other apps are optional.

**Current release candidate: `v1.0.0-rc.9`.** It waits for Fail2ban's SSH jail before configuring Nginx and retains RC.8's combined Python dependency resolution. RC.9 clean-VM acceptance is pending. **T01 passed on RC.5; T04 passed on RC.6.** See the [RC.8 live outcome and RC.9 retest plan](docs/TEST_RESULTS.md#rc-056--fail2ban-startup-readiness). Do not use the installer to upgrade, repair, or add a site to an existing server.

| Profile | What goes on the site |
|---|---|
| Standalone | Frappe only by default |
| ERPNext | Frappe + ERPNext |
| ERPNext with HRMS | Frappe + ERPNext + HRMS |
| OSDuo Business Connect | Frappe v16 + CRM + a Business Connect repository you supply |
| Custom selection | Select standard apps and add public or private GitHub apps |

## Try it on a clean VM

Copy `install.sh` to the VM or obtain it from the reviewed source checkout. Read the script and [installation guide](docs/INSTALLATION_GUIDE.md) before running it with `sudo`.

```bash
chmod +x install.sh
./install.sh --help
./install.sh --plan
sudo ./install.sh
```

`./install.sh --plan --target 26.04` previews that release even on an unsupported Linux development host. Plan mode does not request passwords, use the network, or change the host.

After installation, use the application user's login shell for Bench: `sudo -iu frappe` (substitute the selected username), then `cd ~/frappe-bench` and run `bench version`. Do not run Bench itself as root.

## Documentation

- [Installation guide](docs/INSTALLATION_GUIDE.md) · [Compatibility matrix](docs/COMPATIBILITY_MATRIX.md)
- [Administration](docs/ADMINISTRATION_MANUAL.md) · [Database restoration](docs/DATABASE_RESTORATION.md)
- [Custom apps and private repositories](docs/CUSTOM_APP_MANAGEMENT.md) · [Troubleshooting](docs/TROUBLESHOOTING.md)
- [Development results and VM acceptance matrix](docs/TEST_RESULTS.md) · [Changelog](CHANGELOG.md)

Restoring to an existing site? Follow the [Bench restore procedure for socket-authenticated MariaDB](docs/DATABASE_RESTORATION.md); do not rerun the installer.

Run `./tests/validate.sh` for non-destructive development checks (Bash, ShellCheck, Python 3.11+, Git, jq and uv). On success, the installer writes a root-only dependency inventory alongside the installation log. It records what was installed, not a lockfile. No installer checkout, automation platform, or extra files are needed at runtime. Licensed under [MIT](LICENSE).
