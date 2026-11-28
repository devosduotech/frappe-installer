# OSDuo Frappe Installer

An interactive, standalone Bash installer for Frappe Framework v15 and v16 on **fresh, dedicated Ubuntu Server 24.04 or 26.04 LTS amd64 VMs**. It sets up one site with MariaDB, Bench-managed Redis, Supervisor and Nginx. ERPNext and other apps are optional.

**Current review candidate:** v1.0.0-rc.6. It fixes the resource preflight rejection seen in T04 Attempt 1 and makes GitHub repository URL entry visible without exposing PATs or passwords. **T01 remains closed and passed on RC.5**; RC.6 has not repeated T01 VM acceptance. Next: T04 Attempt 2 on Ubuntu 26.04.1 with Frappe v16 and Business Connect. See [test results](docs/TEST_RESULTS.md) for the acceptance record. Do not use the installer to upgrade, repair, or add a site to an existing server.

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

Run `./tests/validate.sh` for non-destructive development checks (Bash, ShellCheck, Python 3.11+, Git and jq). No installer checkout, automation platform, or extra files are needed at runtime. Licensed under [MIT](LICENSE).
