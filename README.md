# OSDuo Frappe Installer

An interactive, standalone Bash installer for Frappe Framework v15 and v16 on **fresh, dedicated Ubuntu Server 24.04 or 26.04 LTS amd64 VMs**. It sets up one site with MariaDB, Bench-managed Redis, Supervisor and Nginx. ERPNext and other apps are optional.

**Current release candidate:** v1.0.0-rc.4. T01 Attempt 3 passed MariaDB socket authentication and Bench initialization but failed during Frappe site bootstrap. RC.4 fixes the bootstrap invocation, prevents premature Bench service restarts, and records sanitized failure diagnostics. **T01 Attempt 4 on a clean VM is pending.** Do not use the installer to upgrade, repair, or add a site to an existing server.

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

## Documentation

- [Installation guide](docs/INSTALLATION_GUIDE.md) · [Compatibility matrix](docs/COMPATIBILITY_MATRIX.md)
- [Administration](docs/ADMINISTRATION_MANUAL.md) · [Database restoration](docs/DATABASE_RESTORATION.md)
- [Custom apps and private repositories](docs/CUSTOM_APP_MANAGEMENT.md) · [Troubleshooting](docs/TROUBLESHOOTING.md)
- [Development results and VM acceptance matrix](docs/TEST_RESULTS.md) · [Changelog](CHANGELOG.md)

Run `./tests/validate.sh` for non-destructive development checks (Bash, ShellCheck, Python 3.11+ and Git). No installer checkout, automation platform, or extra files are needed at runtime. Licensed under [MIT](LICENSE).
