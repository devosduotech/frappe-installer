# Database restoration

This procedure **overwrites the destination database** and can replace site files. Rehearse it on an isolated, disposable destination with a snapshot and a tested rollback plan. Run Bench as the application user from its Bench directory, not as OS root. Use `sudo` only for the MariaDB and Supervisor administration steps.

The installer preserves MariaDB root authentication via the Unix socket. A non-root application user running `bench restore` without an explicit database administrator can therefore receive `(1698, "Access denied for user 'root'@'localhost'")`. That is expected, not an installer defect. Creating the temporary account is not enough: **pass `--db-root-username frappe_restore` explicitly**.

## Upstream credential limitation

Bench/Frappe restore can pass the **site database password** to the SQL client in process arguments. A hidden prompt for the temporary administrator does not prevent that. Use an isolated maintenance window without untrusted local users or process collectors. If your policy forbids any process-argument exposure, use a separately verified DBA recovery procedure instead.

## 1. Prepare and isolate the destination

1. Confirm the destination site exists and has all required applications at compatible revisions. Inspect `bench version` and `bench --site "$SITE" list-apps` from the destination Bench after setting `SITE` as below. Compare them with the source manifest. Use a matching Frappe major, and do not restore a newer database into an older unsupported application version or bypass downgrade checks with `--force`.
2. Before importing production data into development, restrict inbound access to authorized testers and block outbound email, webhooks and external integrations at the network level. Keep those controls in place through restore, migration and testing: migration hooks, web requests and queued jobs can run independently of the scheduler.
3. Use a private staging directory (`0700`) and `0600` backup files, including any site configuration backup. Verify the source, backup date and trusted checksum manifest if available. Never import untrusted SQL or archives. Use absolute paths without spaces or shell metacharacters. Review archive listings for unexpected entries, absolute paths, `..`, symlinks or hardlinks.

```bash
umask 077
command -v file gzip tar sha256sum mariadb
cd ~/restore-staging
sha256sum -c SHA256SUMS    # Only if a trusted manifest was supplied
gzip -t database.sql.gz
tar -tf files.tar          # If supplied
tar -tf private-files.tar  # If supplied
```

For encrypted backups, verify and decrypt them in protected staging using the backup encryption key and a method supported by your Frappe release. The backup encryption key can differ from the source site's `encryption_key`. Never place either key in command arguments, shell history or shared logs.

As the app user, enable maintenance mode and disable scheduling:

```bash
cd ~/frappe-bench
SITE=destination.example.com
bench --site "$SITE" set-maintenance-mode on
bench --site "$SITE" disable-scheduler
```

As an authorized OS administrator, stop the Supervisor workers group (which includes the scheduler on RC.5 and later) and verify it is stopped. Leave MariaDB and Redis running. If group names differ on an older deployment, inspect `supervisorctl status` and stop the corresponding scheduler and workers.

```bash
sudo supervisorctl stop 'frappe-bench-workers:*'
sudo supervisorctl status
```

If the destination has existing data, take a snapshot and a standard backup as the app user (`bench --site "$SITE" backup --with-files`), verify it, and protect a recovery copy outside the web tree before importing. Save a separate `0600` copy of the destination `site_config.json` in private staging even if the site is empty.

## 2. Create a temporary MariaDB administrator

Use `sudo mariadb` from the server to authenticate as MariaDB root via the Unix socket. To disable MariaDB client history for the credential-bearing session, use:

```bash
sudo env MYSQL_HISTFILE=/dev/null mariadb
```

Use a private, unrecorded terminal. Verify that the server's logging and audit policy protects credential-bearing statements; do not put real passwords in scripts, command-line arguments, shell history or shared logs. Check that the example account name is unused (`SELECT User, Host FROM mysql.user WHERE User='frappe_restore';`). If it is already in use, choose another unused name and substitute it consistently below. Do not reuse or drop an unrelated account.

At the MariaDB prompt, replace the password placeholder with a strong, unique temporary password from a password manager. Use a value that does not require SQL quoting escapes, such as a long randomly generated hex value.

```sql
CREATE USER 'frappe_restore'@'localhost'
IDENTIFIED BY 'REPLACE_WITH_STRONG_TEMPORARY_PASSWORD';

GRANT ALL PRIVILEGES ON *.*
TO 'frappe_restore'@'localhost'
WITH GRANT OPTION;

FLUSH PRIVILEGES;

EXIT;
```

**This account has broad database privileges, including the ability to grant privileges.** It is not a least-privilege configuration, and least-privilege restoration has not been validated. Use it only for a controlled restoration and remove it immediately afterward. If any statement fails after creation, go directly to [step 6](#6-remove-the-temporary-administrator-immediately) and clean up the account you created. Do not change root authentication, enable remote root access or create a permanent restore administrator.

## 3. Verify authentication

From the application user's session, use the local socket and enter the temporary password at the prompt:

```bash
mariadb --protocol=socket -u frappe_restore -p -e "SELECT CURRENT_USER();"
```

Expected identity: `frappe_restore@localhost`. If authentication fails, do not start the restore. Correct the issue promptly or remove the account if abandoning the operation.

## 4. Restore the database only

From `~/frappe-bench` as the application user, run this command **or** the alternative in step 5, not both:

```bash
bench --site destination.example.com restore \
    /path/to/database.sql.gz \
    --db-root-username frappe_restore
```

**`--db-root-username frappe_restore` is mandatory for this method.** When Bench prompts for the MySQL root password, enter the temporary restore account password, not a MariaDB root password. Do not pass `--db-root-password` on the command line.

## 5. Alternative: restore the database with attachments

```bash
bench --site destination.example.com restore \
    /path/to/database.sql.gz \
    --with-public-files /path/to/files.tar \
    --with-private-files /path/to/private-files.tar \
    --db-root-username frappe_restore
```

Omit an attachment option only if that archive is not being restored. The username and both attachment options were checked against the Frappe [v15 restore command](https://github.com/frappe/frappe/blob/fd94443a1c5ffe6f1ef0fc02436d62d9ceaa9917/frappe/commands/site.py) and [v16 restore command](https://github.com/frappe/frappe/blob/8b19f8c8e334b48e14ecee7231a1a98774c2ebd5/frappe/commands/site.py). On other revisions, confirm the options with `bench --site "$SITE" restore --help`.

## 6. Remove the temporary administrator immediately

As an authorized OS administrator, do this **whether Bench succeeds or fails**, including after an interrupted restore once the restore process has exited. Use the exact name of the account you created:

```bash
sudo mariadb -e \
    "DROP USER IF EXISTS 'frappe_restore'@'localhost';"
sudo mariadb -NBe \
    "SELECT COUNT(*) FROM mysql.user WHERE User='frappe_restore';"
```

Expected result: `0`. If the check fails or reports a nonzero count, investigate immediately; cleanup is not complete. Discard the temporary password. If restoration failed, keep maintenance mode on and the scheduler and workers stopped. Do not migrate or reopen a partially restored site; review the restricted diagnostics or roll back to the verified snapshot.

## 7. Verify destination configuration and encryption

Compare the destination configuration with the protected pre-restore copy without printing credentials. Preserve the destination `db_name`, `db_user` if set, `db_password`, database socket and host, canonical hostname and other deployment settings. **Never replace the entire destination `site_config.json` with the source file.** Reconfirm application version compatibility before migration.

If restored fields were encrypted with a different source `encryption_key`, transfer that key through a secure channel and merge **only** that setting into the destination's existing file. The example below reads it through a hidden terminal prompt and replaces the file atomically with mode `0600`. Run it as the application user from Bench with `SITE` set as above:

```bash
env/bin/python - "$SITE" <<'PY'
import getpass, json, os, pathlib, sys, tempfile
os.umask(0o077)
p = pathlib.Path("sites") / sys.argv[1] / "site_config.json"
assert p.is_file() and not p.is_symlink()
data = json.loads(p.read_text())
with open("/dev/tty"):
    key = getpass.getpass("Source site encryption key: ")
assert key and not any(c.isspace() for c in key)
data["encryption_key"] = key
with tempfile.NamedTemporaryFile(mode="w", dir=p.parent, delete=False) as out:
    json.dump(data, out, indent=2)
    out.write("\n")
pathlib.Path(out.name).replace(p)
PY
```

## 8. Migrate, restart and validate

Keep the site isolated and workers stopped for migration. Reassert maintenance mode and disable the scheduler because restored database settings may differ. Run these commands as the application user; stop on the first failure:

```bash
bench --site "$SITE" set-maintenance-mode on &&
bench --site "$SITE" disable-scheduler &&
bench --site "$SITE" migrate &&
bench --site "$SITE" clear-cache &&
bench --site "$SITE" clear-website-cache &&
bench --site "$SITE" list-apps
```

If migration fails, leave maintenance mode enabled and workers and scheduler off. Review the error and application revisions; resolve the incompatibility or roll back. Do not use force flags to bypass compatibility checks.

Before starting workers, review pending Redis jobs, mail queues, scheduled tasks, webhooks, OAuth credentials and external service endpoints. Quarantine unsafe work before allowing any worker to consume jobs. Keep development egress controls in place even if the scheduler is off. If files were replaced, verify the upload ACLs and preserve private-file access restrictions; do not recursively open the app home or backups to Nginx.

After those checks, start workers, restart Bench services and check worker availability. The scheduler process belongs to the Supervisor group, but site scheduling stays disabled until you explicitly enable it.

```bash
sudo supervisorctl start 'frappe-bench-workers:*'
bench restart
sudo supervisorctl status
bench doctor
```

Keep public access blocked and take maintenance mode off for authorized verification only:

```bash
bench --site "$SITE" set-maintenance-mode off
curl --fail --silent --show-error "https://$SITE/api/method/ping"
```

Use the actual deployed scheme (`http` only on a trusted isolated network). Expect `{"message":"pong"}`. Verify browser login, installed apps and representative workflows, a document PDF, and public/private attachments where restored. Confirm authorized private downloads work and anonymous private access is denied. If validation fails, put the site back in maintenance mode and stop workers before investigating.

For production data restored into development, keep scheduling disabled until outbound email, webhooks, scheduled jobs and integrations are safe. Only if scheduling is intended and approved, run `bench --site "$SITE" enable-scheduler`, then `bench doctor` and `sudo supervisorctl status` to check scheduler state and workers. Do not re-enable production integrations or open public access just to complete a rehearsal.

## Acceptance evidence

| Environment | What was verified |
|---|---|
| T01 Attempt 5 — RC.5, Frappe v15, Ubuntu 24.04 Minimal | Same-site database and file restoration, temporary account removal, migration, cache clearing, service restart and post-restore browser access. |
| T04 Attempt 2 — RC.6, Frappe v16, Ubuntu 26.04 Minimal | Tester-confirmed same-site restoration; full restore command output and restoration of non-empty attachment archives were not independently supplied. |
| Additional development environment — Ubuntu 24.04, MariaDB 10.11.14 | Database restoration succeeded after explicitly specifying the temporary administrator with `--db-root-username`. Migration, attachment restoration and complete installation acceptance were not confirmed. |

These results cover the temporary administrator method, not least-privilege grants, fresh-server disaster recovery or restoration with a changed database identity. RC.4 Attempt 4's manual restore remains separate from its failed automated installation. See [MariaDB error 1698 troubleshooting](TROUBLESHOOTING.md#mariadb-error-1698-during-bench-restore).
