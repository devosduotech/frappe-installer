# Custom application management

## Selecting apps

Use `https://github.com/OWNER/REPOSITORY` or its `.git` form, without credentials, for each app. Choose a short Git branch or release tag (not a SHA, a URL fragment or a full `refs/...` path). The installer rejects duplicate repositories, name collisions, ambiguous branches/tags and moving refs during verification. It makes a shallow checkout of the verified commit. Tags leave a detached `HEAD`.

Choose `auto` for a single identifiable top-level Python package with `hooks.py`, or give the Frappe package name explicitly. Use lowercase letters, digits and underscores (a leading letter is required). Confirm that Bench's Python distribution name equals the app package name. Custom app dependencies must be statically declared with literal `required_apps` entries and/or `[tool.bench.frappe-dependencies]`. Select missing dependencies explicitly and choose to install required apps on the site. The installer will refuse unresolved dependencies, incompatible declared version constraints and cycles rather than guessing another repo or branch. It does not initialize Git submodules.

Bench-only selection registers the app and prepares its Python/JS dependencies and assets; it does not call `install-app` for that site. Review package build code and hooks even for Bench-only apps. Apps share the same application account and environment; only install code you would trust with the site's database and credentials.

From RC.8, **every** selected app participates in the same Python resolution, including Bench-only apps. Normal runtime metadata, markers, direct references and applicable uv source declarations are passed to uv from the individual editable projects. Dev groups/extras are not added automatically. If the set is unsatisfiable, use compatible reviewed application refs or fix the conflicting upstream requirements; selecting Bench-only does not isolate a package.

## Private GitHub repositories

- Prefer a short-lived fine-grained PAT with **Contents: Read-only** on the selected repositories (Metadata read access is implicit). A classic PAT for private repositories generally requires the `repo` scope. Organization approval or SAML SSO authorization may also be required.
- The repository URL is visible while you type it, but is omitted from the installer summary and logs. The PAT prompt remains hidden. Do not put a token in the URL or supply it on the command line. Avoid recording or sharing terminal transcripts that show private repository names.
- On installation, the helper only answers HTTPS `github.com` for the selected repository path and ignores store/erase requests. Git's normal TLS verification is kept and redirects are disabled for these operations. The temporary credential is provided to Git running as the application user and removed immediately after cloning, before Bench prepares app packages. The remote stays clean. No PAT is retained for subsequent updates.
- The helper is **not** forwarded to Python or JavaScript installers, including to a transitive private Git dependency. Do not embed credentials in dependency URLs or package metadata. Declare an approved accessible source, or arrange a separately reviewed deployment procedure for authenticated dependency registries.

## Add or update after installation

Stage changes and verify backup/rollback before touching a live site. Use the app user's login (`sudo -iu frappe`) and its Bench. For public additions, for example:

Bench's post-install administrative commands are unchanged. `bench get-app`, `bench setup requirements` and `bench update` may resolve packages separately; the installer's combined-resolution checks do not automatically apply to those commands. Rehearse a compatible set on a clone and run `uv pip check --python "$PWD/env/bin/python"` after dependency preparation and **before** any site application install or migration.

```bash
cd ~/frappe-bench
bench get-app --branch main https://github.com/example-org/example-app.git
uv pip check --python "$PWD/env/bin/python"
bench --site frappe.example.org install-app example_app
bench build --force
bench --site frappe.example.org migrate
bench --site frappe.example.org clear-cache
```

For a private addition, run Git directly in the app-user session before running the Bench commands. Use the actual package name for the checkout directory and review dependencies first:

```bash
cd ~/frappe-bench
GIT_TERMINAL_PROMPT=1 git -c credential.helper= -c credential.useHttpPath=true \
  -c http.followRedirects=false -c http.sslVerify=true clone --origin upstream \
  --branch main https://github.com/example-org/example-app.git apps/example_app
bench setup requirements example_app
uv pip check --python "$PWD/env/bin/python"
bench --site frappe.example.org install-app example_app
```

For an update, inspect the branch/tag and remote in the application checkout. Use a scoped Git command in an interactive terminal, supplying the username and the PAT at Git's username/password prompts. Do not use `GIT_TRACE*`, `GIT_CURL_VERBOSE`, permanent helpers, or a PAT in the remote URL. Disable or clear any existing AskPass setup in the administrative session before entering credentials.

```bash
cd ~/frappe-bench/apps/example_app
GIT_TERMINAL_PROMPT=1 git -c credential.helper= -c credential.useHttpPath=true \
  -c http.followRedirects=false -c http.sslVerify=true fetch upstream main
git log --oneline HEAD..FETCH_HEAD
git merge --ff-only FETCH_HEAD
cd ~/frappe-bench
bench setup requirements example_app
uv pip check --python "$PWD/env/bin/python"
bench build --force
bench --site frappe.example.org migrate
bench --site frappe.example.org clear-cache
bench --site frappe.example.org clear-website-cache
```

For tagged releases, verify the named tag/commit and deliberately move to the approved release, not a branch head. Use maintenance mode, stop scheduler and workers for incompatible schema changes, refresh ACLs, and restart affected Supervisor groups before bringing traffic back (see [administration](ADMINISTRATION_MANUAL.md)). Verify app versions, API, static assets and browser login. For multiple apps, stage a compatible set and process dependencies first. Avoid blanket `bench update --reset`, which can discard work or move unrelated apps.

RC.5 uses Bench's standard Supervisor group discovery. `bench restart` leaves Redis running; `bench restart --web` leaves workers running as well. `bench update` may invoke the same restart machinery and upgrade several repositories, so first rehearse approved refs and dependencies on a clone with a verified backup. Do not export the install-time Bench reload guard into normal administration.

## Refresh public asset ACLs

Snapshot first. As the Bench owner, inspect new/replaced asset directories. Use `realpath` to verify symlink targets before reapplying ACLs. For one app, with its reviewed public asset root:

```bash
cd ~/frappe-bench
setfacl -m u:www-data:--x apps/example_app apps/example_app/example_app
find -P apps/example_app/example_app/public -type d -exec setfacl -m u:www-data:r-x -- {} +
find -P apps/example_app/example_app/public -type f -exec setfacl -m u:www-data:r-- -- {} +
```

Apply the same read rule to rebuilt `sites/assets` files and new upload trees only as required. For an upload tree, use a default named `www-data:r-x` ACL on its directories; keep traverse-only ACLs on parents. Never give Nginx read access to `site_config.json`, application source trees, `.git`, or private backups.
