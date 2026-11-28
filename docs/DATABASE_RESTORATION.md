# Database restoration

Restore to an **isolated, disposable destination** first. This procedure overwrites the selected destination database. Use a matching Frappe major, app versions compatible with the backup, all required apps in Bench, a snapshot and a tested rollback plan. Never restore untrusted SQL or archives. Block outbound email, webhooks and integrations at the network level before importing production data.

## 1. Verify utilities and backup integrity

As the application user, from the destination Bench:

```bash
umask 077
command -v file gzip tar sha256sum mariadb
cd ~/restore-staging
sha256sum -c SHA256SUMS       # When a trusted manifest was supplied
file database.sql.gz public-files.tar private-files.tar
gzip -t database.sql.gz
tar -tf public-files.tar
tar -tf private-files.tar
```

Use mode `0700` on the staging directory and `0600` on each exported file, including the site config backup. Use the actual filenames; omit optional archives if absent. Review the listings for unexpected entries, absolute paths, `..`, symlinks or hardlinks before handing archives to Bench. Verify the source site, app list, backup date and SQL format using a protected location. Use simple absolute paths without spaces or shell metacharacters. If this is an encrypted Frappe backup, verify/decrypt it in protected staging according to your release and use the **backup encryption key**; it may differ from the source site's `encryption_key`. Do not put either key in command arguments or shell history.

## 2. Isolate the destination

In Bench as the application user:

```bash
cd ~/frappe-bench
SITE=restore.example.org
bench --site "$SITE" set-maintenance-mode on
bench --site "$SITE" disable-scheduler
```

As an administrator, stop scheduler and workers. Leave MariaDB and both Redis instances running. Keep the restore target inaccessible to public clients and do not start workers with old jobs pending.

```bash
sudo supervisorctl stop 'frappe-bench-workers:*'
sudo supervisorctl status
```

## 3. Create a temporary MariaDB administrator

`Access denied for user 'root'@'localhost'` from Bench usually means MariaDB `root` authenticates with the Unix socket and Bench is running as the non-root app user. Do **not** change root authentication, set a root DB password, run Bench as OS root or enable remote root. Use `sudo mariadb --protocol=socket` to create a short-lived local restore admin. Use a unique account name per run, a fresh random hex password from a password manager, and the **destination** database name (read only `db_name` from the protected site config).

The following root Bash session validates these identifiers and reads the password without echoing it. Avoid shell tracing, terminal recording and MariaDB statement or audit logging for the credential-bearing commands.

```bash
sudo bash
set +x
set +o history
read -rp 'Destination db_name: ' dest_db
read -rp 'Unique restore username (letters/digits only): ' restore_user
read -rsp 'Temporary hex password (32–64 chars): ' restore_pwd; printf '\n'
if [[ $dest_db =~ ^[a-zA-Z0-9]+$ && $restore_user =~ ^osduorestore[a-z0-9]+$ &&
      $restore_pwd =~ ^[a-f0-9]{32,64}$ ]]; then
  mariadb --no-defaults --protocol=socket <<SQL
CREATE USER '$restore_user'@'localhost' IDENTIFIED BY '$restore_pwd';
GRANT CREATE USER, RELOAD ON *.* TO '$restore_user'@'localhost';
GRANT ALL PRIVILEGES ON \`$dest_db\`.* TO '$restore_user'@'localhost' WITH GRANT OPTION;
SQL
else
  printf '%s\n' 'Invalid input; no SQL sent.'
fi
unset restore_pwd
exit
```

The installer-generated database name is alphanumeric. For other destination naming schemes, have an administrator correctly quote the schema identifier **and escape schema grant wildcard characters**; do not broaden access to all databases. The stock restore can recreate the destination database, regrant the site's privileges (`WITH GRANT OPTION` for that schema only), create or alter the site DB account (`CREATE USER`), and flush privileges (`RELOAD`). The latter two are global powers; keep the account socket-local, short-lived and under the administrator's control. Confirm the specific upstream version and account host scope before granting access, especially with v16's separate `db_user`. If any grant fails, remove the partially created account before proceeding.

## 4. Restore SQL and optional file archives

In a separate app-user session from the Bench directory:

```bash
SITE=restore.example.org
RESTORE_USER=osduorestorereplace
bench --site "$SITE" restore /home/frappe/restore-staging/database.sql.gz \
  --db-root-username "$RESTORE_USER" \
  --with-public-files /home/frappe/restore-staging/public-files.tar \
  --with-private-files /home/frappe/restore-staging/private-files.tar
```

Omit `--with-public-files` or `--with-private-files` if not needed. Enter the temporary MariaDB password at Bench's hidden prompt; omit `--db-root-password`, `--verbose` and `--force`. **Upstream limitation:** reviewed restore code can still pass the *site DB* credential to the SQL client in its process arguments. A hidden prompt does not prevent that. Do not use this procedure where no process-argument exposure is permitted; use a separately verified DBA recovery procedure in that case. Keep the maintenance host isolated from untrusted local users and process collectors. Drop the temporary restore credential immediately after Bench returns, regardless of exit status (next step).

## 5. Immediately remove the temporary account, even if restoration fails

Use a socket-root session and the exact account from step 3:

```sql
DROP USER IF EXISTS 'osduorestorereplace'@'localhost';
SELECT COUNT(*) FROM mysql.user WHERE User='osduorestorereplace' AND Host='localhost';
```

The count must be `0`. Destroy temporary password material securely. If the restore failed, keep scheduler/workers off and investigate or restore the VM snapshot.

## 6. Restore the source site's encryption key only (cross-server)

Use the source `encryption_key` to decrypt restored password fields. Before a restore, save a `0600` copy of the **destination** site config outside the web tree. After the import, independently compare destination `db_name`, `db_user`, `db_password`, socket and host to that copy without printing any credentials. Do **not** copy the original source `site_config.json` over the destination. From Bench, as the app user:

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

## 7. Migrate, review and validate

```bash
bench --site "$SITE" migrate
bench --site "$SITE" clear-cache
bench --site "$SITE" clear-website-cache
bench --site "$SITE" list-apps
```

Restore upload ACLs if files or directories were replaced. Validate data counts, representative documents, login, PDF output and public/private attachments. Restore your desired destination canonical URL and environment-specific settings. Before enabling workers or scheduler, inspect Redis queues and pending email, webhooks, scheduled jobs, integrations, OAuth credentials and service endpoints. Disable or reconfigure outbound actions and only then lift network isolation where appropriate.

```bash
sudo supervisorctl start 'frappe-bench-workers:*'
bench restart
bench --site "$SITE" enable-scheduler
bench --site "$SITE" set-maintenance-mode off
bench doctor
```

Confirm the restored site returns API `pong`, protected URLs are denied anonymously, scheduler/workers are healthy and an approved test notification behaves as expected. Do not enable real integration traffic on a rehearsal VM.

T01 Attempt 5 on RC.5 verified **same-site** v15 database and file restoration, temporary restore account removal, migration, cache clearing, service restart and post-restoration browser access. RC.4 Attempt 4's manual restore remains separate from its failed automated installation. The T04 Attempt 2 tester confirmed same-site v16 restoration on RC.6; full restore command output and restoration of non-empty attachment archives were not independently supplied. Neither acceptance case establishes fresh-server disaster recovery or restoration with a changed database identity. The upstream SQL-client credential exposure described above still applies.
