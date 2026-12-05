# Installation guide

`1.0.0-rc.9` is the current release candidate. Confirm `./install.sh --version` before starting a [clean-VM acceptance run](TEST_RESULTS.md#rc-056--fail2ban-startup-readiness). RC.9 clean-VM acceptance is pending.

## Prepare a clean VM

- Ubuntu Server **24.04 or 26.04 LTS, amd64**, Minimal or Full, booted with systemd. These are target configurations; see [test status](TEST_RESULTS.md).
- Start with at least **2 vCPU, 4 GiB allocated RAM and 20 GiB of free disk**. Use more for several apps, data growth or busy production workloads. Preflight requires **3072 MiB (3 GiB) OS-visible RAM**, 12 GiB free on `/` and 8 GiB free on each filesystem containing `/home` and `/var`. Swap does not count toward the RAM minimum; any supplemental swap allocation also preserves 12 GiB free on `/`. A reported crash kernel reservation is informational; the installer does not change kdump or boot settings.
- Provide trusted, up-to-date Ubuntu repositories including `universe`. Allow HTTPS downloads from upstream registries and GitHub. If using SSH, keep a second session and hypervisor console available; record the actual SSH listening port. If you need other inbound administrative services, review and activate their firewall policy from the console before using installer-managed UFW.
- The common APT dependencies include `nano` for administration on both Full and Minimal images. The installer does not set a default editor. Ubuntu's `nano` package registers itself with the system editor alternatives and may become the default if the editor is in automatic mode.
- Take a VM snapshot. Do not use a host with an existing Bench, web/database stack, conflicting listeners or a customized package service policy. This installer does not import data or resume a partial run.
- Choose an FQDN resolvable both by clients and by the application server. Native PDF validation needs a working connection from the server to its own canonical HTTP(S) endpoint. For public Let's Encrypt, configure one public A record for the prompted IPv4, forward inbound TCP 80 and 443 to the VM if using NAT, and allow public DNS lookups to `1.1.1.1` and `8.8.8.8`. Publish AAAA only for reachable global IPv6 addresses assigned to the VM. Avoid proxying the name through a CDN for this workflow. Check your CAA records if applicable. The installer does not edit DNS.
- Review all application repositories. Build steps and hooks execute third-party code as the Bench user, which can access site data.

## Run

Copy the standalone file from a reviewed checkout to the VM:

```bash
# From a workstation with the reviewed worktree; replace the destination.
scp install.sh vmadmin@frappe-vm.example.org:~/install.sh
# At the VM console or after SSH login:
chmod +x ~/install.sh
~/install.sh --help
~/install.sh --plan
sudo ~/install.sh
```

On a VM with a reviewed published release, you can instead download the single file from that release. Verify it against the reviewed copy before running it. Use an interactive terminal, not `curl | sudo bash`.

The installer groups configuration into nine numbered sections and installation into 14 numbered stages. Defaults are in brackets; press Enter to accept the offered value. Invalid values repeat the relevant prompt. `--plan` uses the same questions and summary without requesting credentials or changing the host. An explicit planning target is shown separately from the detected host. Custom GitHub URLs are visible during entry and omitted from the plan and final report. PATs and passwords remain hidden.

1. Select v15 or v16 and a profile. Standalone does not include ERPNext unless you choose a profile that adds it. Business Connect is v16-only, uses CRM and the repository/ref you supply, and does not accept additional applications.
2. For custom apps enter clean `https://github.com/OWNER/REPO` URLs, a short branch or release tag, and the Frappe package name or `auto`. Choose public or private, and whether to install on the site or prepare the app in Bench only. Repeat as needed.
3. Enter the FQDN, a **new** Linux user (default `frappe`), timezone, deployment mode, firewall and TLS preferences. Production disables developer mode and defaults to UFW and Fail2ban. Both modes use the same Supervisor/Nginx architecture.
4. On a 2-vCPU/4-GiB VM, start with two Gunicorn workers. Background workers handle scheduled jobs, emails, reports, imports and similar tasks. A starting point is **1 worker per group** around 4 GiB RAM, **2** around 8 GiB, or **3** around 16 GiB or more for heavier workloads. These are suggestions, not requirements. The two queue groups (short/default and long/default/short) create twice the selected number of worker processes; the scheduler is separate.
5. Review the plan and preflight, then type `INSTALL`. Use a password manager to supply the hidden Frappe Administrator password. The later Linux account stage runs `passwd` for the displayed application username, with interactive entry and confirmation. That separate password is for Linux login and authorized sudo, not Frappe or MariaDB. Private GitHub credentials are prompted during Git preflight, before Bench or the site is created.
6. After expected input (including optional supplemental swap approval and private Git credentials), provisioning commands do not take input or ask for sudo. Keep the session open and consult the root-only `/var/log/osduo-frappe/install.log` if a stage fails. The log records sanitized failure details rather than dumping command output that may contain credentials. Progress labels and `NO_COLOR=1` work as before. If HTTPS was selected, issuance, a trusted local TLS ping and a staging renewal dry-run must all pass. While initial issuance is pending, the HTTP app is available only on loopback; the public ACME path remains reachable.

From RC.8, Stage 07 verifies all app checkouts, including Framework. Stage 09 initializes the Bench environment, resolves all selected Python apps together, registers them and prepares JavaScript dependencies. A failed dependency check stops before the site database is created at Stage 10; MariaDB itself and the partially prepared Bench can already exist. Stage 10 still starts Bench Redis before bootstrapping the site. Stage 11 rechecks Python dependencies, installs site-selected apps, then builds assets and migrates.

When Fail2ban is selected and an SSH listener is found, Stage 13 tests its configuration before enabling or restarting it. The installer then allows up to 60 seconds for the active service to answer `ping` and report the `sshd` jail. It does not restart Fail2ban again during the wait. Nginx is configured only after the check passes. On timeout, inspect the restricted log; do not rerun the installer against the partial deployment.

## Swap behavior

The default target is 4096 MiB. Active swap at target or up to 5% below it is accepted without warning or extra allocation. For example, 3914 MiB is accepted for a 4096 MiB target. With a larger deficit, the installer offers to add **only the deficit** (plus page rounding and swap metadata) as a `0600` file. The default answer is no. Allocation requires ext4, no collision/symlink or competing entry for the supplemental path, and at least 12 GiB free afterward. Existing files, partitions, and their `fstab` entries are preserved. The installer verifies active capacity and adds one persistent entry when successful. A target of zero leaves swap allocation unchanged; the swap stage still configures `vm.swappiness=10`. Plan mode only describes these decisions.

## After a successful run

Use the application account to work in Bench. The final screen prints the exact username and Bench directory. With the defaults, run:

```bash
sudo -iu frappe
cd ~/frappe-bench
bench version
```

If you are already logged in as the application user, just change to the Bench directory and run the command. Do not use `sudo bench` or `sudo -E env PATH="$PATH" bench`; Bench itself does not need to run as root.

Sign in at the reported URL as `Administrator`. Verify a second SSH session, browser login, document PDF generation, authorized/unauthorized private attachments and realtime behavior. Reboot a test VM and repeat basic checks. If you chose HTTP only, **do not send credentials over an untrusted network**; use an isolated network or a [trusted HTTPS edge](ADMINISTRATION_MANUAL.md#using-an-existing-reverse-proxy).

Successful validation writes `/var/log/osduo-frappe/python-dependencies.json` (`root:root`, mode `0600` in a `0700` directory). It records the interpreter, uv and Bench versions, app scope and verified commits, and installed Python distributions. It contains no source URLs, local source paths or site identifiers. Keep the inventory with the installation evidence; it does not pin branches, registry contents, build inputs or future upgrades.

If a required check fails, keep the log and snapshot. See [troubleshooting](TROUBLESHOOTING.md) before making changes. The installer leaves partial installations in place for diagnosis and will refuse to overwrite them.

To import a backup into a provisioned site, follow the [database restoration guide](DATABASE_RESTORATION.md) instead of rerunning the installer. Bench must explicitly select the temporary database administrator; the installer leaves MariaDB root on Unix-socket authentication.
