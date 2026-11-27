# Installation guide

## Prepare a clean VM

- Ubuntu Server **24.04 or 26.04 LTS, amd64**, Minimal or Full, booted with systemd. These are target configurations; see [test status](TEST_RESULTS.md).
- Start with at least **2 vCPU, 4 GB RAM and 20 GiB of free disk**. Use more for several apps, data growth or busy production workloads. The preflight enforces 12 GiB free on `/` and 8 GiB on the filesystems containing `/home` and `/var`; swap allocation also reserves 12 GiB on `/`.
- Provide trusted, up-to-date Ubuntu repositories including `universe`. Allow HTTPS downloads from upstream registries and GitHub. If using SSH, keep a second session and hypervisor console available; record the actual SSH listening port. If you need other inbound administrative services, review and activate their firewall policy from the console before using installer-managed UFW.
- Take a VM snapshot. Do not use a host with an existing Bench, web/database stack, conflicting listeners or a customized package service policy. This installer does not import data or resume a partial run.
- Choose an FQDN and make it resolvable by clients. For public Let's Encrypt, configure one public A record for the prompted IPv4, forward inbound TCP 80 and 443 to the VM if using NAT, and allow public DNS lookups to `1.1.1.1` and `8.8.8.8`. Publish AAAA only for reachable global IPv6 addresses assigned to the VM. Avoid proxying the name through a CDN for this workflow. Check your CAA records if applicable. The installer does not edit DNS.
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

1. Select v15 or v16 and a profile. Standalone does not include ERPNext unless you choose a profile that adds it. Business Connect is v16-only, uses CRM and the repository/ref you supply, and does not accept additional applications.
2. For custom apps enter clean `https://github.com/OWNER/REPO` URLs, a short branch or release tag, and the Frappe package name or `auto`. Choose public or private, and whether to install on the site or prepare the app in Bench only. Repeat as needed.
3. Enter the FQDN, a **new** Linux user (default `frappe`), timezone, deployment mode, firewall and TLS preferences. Production disables developer mode and defaults to UFW and Fail2ban. Both modes use the same Supervisor/Nginx architecture.
4. On a 2-vCPU/4-GB VM, start with two Gunicorn workers and one worker in each of the two queue groups (short/default and long/default/short). Swap defaults to 4 GiB and swappiness to 10. Existing configured swap is preserved; the installer only creates a swap file on ext4 with sufficient space.
5. Review the plan and preflight, then type `INSTALL`. Use a password manager to supply the hidden Frappe Administrator password and a separate Linux password at `passwd`. Private GitHub credentials are prompted during Git preflight, before Bench or the site is created.
6. Read the terminal report and root-only `/var/log/osduo-frappe/install.log`. If HTTPS was selected, issuance, a trusted local TLS ping and a staging renewal dry-run must all pass. While initial issuance is pending, the HTTP app is available only on loopback; the public ACME path remains reachable.

## After a successful run

Sign in at the reported URL as `Administrator`. Verify a second SSH session, browser login, document PDF generation, authorized/unauthorized private attachments and realtime behavior. Reboot a test VM and repeat basic checks. If you chose HTTP only, **do not send credentials over an untrusted network**; use an isolated network or a [trusted HTTPS edge](ADMINISTRATION_MANUAL.md#using-an-existing-reverse-proxy).

If a required check fails, keep the log and snapshot. See [troubleshooting](TROUBLESHOOTING.md) before making changes. The installer leaves partial installations in place for diagnosis and will refuse to overwrite them.
