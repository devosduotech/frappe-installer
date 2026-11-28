# OSDuo Frappe Installer

An interactive, standalone Bash installer for Frappe Framework v15 and v16 on **fresh, dedicated Ubuntu Server 24.04 or 26.04 LTS amd64 VMs**. It sets up one site with MariaDB, Bench-managed Redis, Supervisor and Nginx. ERPNext and other apps are optional.

**Current development candidate:** v1.0.0-rc.5. T01 Attempt 4 (RC.4) failed automated PDF validation; later manual verification did not change that result. RC.5 validates both the effective public URL and native PDF rendering, and uses standard Bench restart groups. See [test results](docs/TEST_RESULTS.md) for evidence and remaining acceptance gates. Do not use the installer to upgrade, repair, or add a site to an existing server.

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
