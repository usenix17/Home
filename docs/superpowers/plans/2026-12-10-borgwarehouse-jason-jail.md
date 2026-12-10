# BorgWarehouse jail for Jason -- Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Run a native-FreeBSD BorgWarehouse 3.8.1 for Jason in a Bastille jail on mimir, repos on `Vault`, UI at `https://jason.borg.starnix.net` behind Authentik, and move his two repos onto it.

**Architecture:** A new `Home` role `bastille_borgwarehouse` builds a VNET jail on mimir, nullfs-mounts two `Vault` datasets (repos, app state), installs a Linux-built Next.js standalone artifact plus a FreeBSD-rebuilt `better-sqlite3`, and runs the app and sshd as rc.d services with GNU tools shimmed onto the app's `PATH`. `ArgoCD` adds the Authentik OIDC blueprint, the tunnel route and the Prometheus scrape/alert; `dns` adds a LAN name. The cutover copies both repos, copies their `repo.json` entries and `authorized_keys` lines verbatim (paths are identical), and repoints the UDM forward.

**Tech Stack:** FreeBSD 15.1 / Bastille / ZFS + sanoid, Ansible, Node 24, BorgWarehouse v3.8.1, borg 1.4, OpenSSH, node_exporter textfile collector, Authentik blueprints, cloudflared, Prometheus Operator.

**Spec:** `docs/superpowers/specs/2026-12-10-borgwarehouse-jason-jail-design.md`

## Global Constraints

- BorgWarehouse pinned to tag `v3.8.1`; artifact checksum recorded in role defaults.
- App runs as unprivileged `borgwarehouse` with home `/home/borgwarehouse`; app code root-owned and read-only to it.
- Upstream shell helpers run unmodified; GNU `sed`, `stat`, `du` come from a `PATH` shim (`gsed`, `gstat`, `gdu`).
- Repos dataset `Vault/borgwarehouse-jason/repos`, state dataset `Vault/borgwarehouse-jason/config`; sanoid `backup` template (7 daily), not recursive beyond these.
- No append-only mode.
- Env: `FQDN=borg.starnix.net`, `SSH_SERVER_PORT=2222`, `BETTER_AUTH_URL=https://jason.borg.starnix.net`, `DISABLE_INTEGRATIONS=true`, `NEXT_TELEMETRY_DISABLED=1`, `OIDC_PROVIDER_NAME=Authentik`, `MAIL_SMTP_*` same values as the Kubernetes instance's `borgwarehouse-config`.
- Jail: name `borgwarehouse-jason`, IP `192.168.1.152/24`, gateway `192.168.1.1`, LAN name `jason-borg.starnix.net`. sshd in the jail listens on 22; UDM forward WAN tcp/2222 -> `192.168.1.152:22`.
- Secrets never in git. Run-time vars file from OpenBao `secret/cluster/borgwarehouse-jason` (keys `betterAuthSecret`, `cronjobKey`, `setupSecret`, `oidcClientSecret`, `smtpPassword`), passed with `-e @file` like `playbooks/watcher.yml`.
- Wazuh: standard 30-min ban applies; no allowlist.
- Commits: Conventional Commits, subject <= 50 chars, body <= 72, no AI attribution, `--` not em dashes. Work on branches, PRs, merge once checks pass.
- Ask the operator before: pausing Jason's backups (operator talks to Jason), repointing the UDM forward, deleting anything on `Backup` or the Kubernetes instance.

## Review Focus

1. Helper scripts spawned by Node do not see the shim `PATH` (rc.d/daemon env differs from a login shell): repo create in the UI must still append a correct `authorized_keys` line. Pinned in Task 6 step 3.
2. Storage used shown in 512-byte blocks (BSD `du`), i.e. double the real size. Pinned in Task 3 (shim test) and Task 6 step 3.
3. Jail or host reboot: nullfs mounts, app, sshd, cron and node_exporter all return. Pinned in Task 4 step 4.
4. Jason's clients refuse the new host key with a MITM warning and he does not know what to do. Pinned in Task 8 step 5 (exact `ssh-keygen -R` line + fingerprints for the operator to send).
5. Password login disabled before Jason has linked Authentik locks him out. Pinned by ordering in Task 8 step 7.

---

### Task 1: ZFS datasets and sanoid on Vault

**Files:**
- Modify: `roles/zfs/defaults/main.yml` (`zfs_sanoid_datasets`)
- Create: `roles/bastille_borgwarehouse/defaults/main.yml` (dataset vars only for now)

**Interfaces:**
- Produces: `bw_dataset_repos: "Vault/borgwarehouse-jason/repos"`, `bw_dataset_config: "Vault/borgwarehouse-jason/config"`, mountpoints `/mnt/Vault/borgwarehouse-jason/{repos,config}`.

- [ ] **Step 1:** Branch `feat/borgwarehouse-jason` in `/kronos/IaC` from up-to-date `main`; commit the approved spec as the first commit.
- [ ] **Step 2:** Add `- { name: Vault/borgwarehouse-jason, template: backup, recursive: true }` to `zfs_sanoid_datasets` with a one-line comment pointing at the 2026-10-17 churn note above it.
- [ ] **Step 3:** Run `ansible-playbook playbooks/zfs.yml -l mimir.starnix.net --check --diff`. Expected: only the sanoid.conf stanza for `Vault/borgwarehouse-jason` changes.
- [ ] **Step 4:** `ansible-lint roles/zfs` clean (same warnings as `main`, none new). Commit `feat(zfs): snapshot Jason's BorgWarehouse on Vault`.

### Task 2: Linux build of the standalone artifact

**Files:**
- Create: `roles/bastille_borgwarehouse/files/build-standalone.sh` (POSIX sh, shellcheck clean)
- Modify: `roles/bastille_borgwarehouse/defaults/main.yml`

**Interfaces:**
- Produces: tarball `borgwarehouse-3.8.1-standalone.tar.gz` containing `server.js`, `.next/`, `public/`, `node_modules/`, `helpers/shells/`, `package.json`, `LICENSE`, `sshd_config` at its root; vars `bw_version: "3.8.1"`, `bw_artifact_local` (controller path, default `{{ playbook_dir }}/../.artifacts/borgwarehouse-3.8.1-standalone.tar.gz`, `.artifacts/` git-ignored), `bw_artifact_sha256`, `bw_better_sqlite3_version` (exact version from the tag's `pnpm-lock.yaml`).

- [ ] **Step 1:** Write `build-standalone.sh OUTDIR`: in a `node:24-bookworm-slim` container (docker or podman, whichever exists), shallow-clone `https://github.com/Ravinou/borgwarehouse` at `v3.8.1`, apply the upstream Dockerfile's `output: 'standalone'` sed, `corepack prepare pnpm@12`, `pnpm install --frozen-lockfile`, `pnpm run build`, assemble the layout above, tar it, print its sha256 and the locked `better-sqlite3` version.
- [ ] **Step 2:** Ask the operator before the first run (it downloads the repo, the node image and npm packages; state sizes). Run it; record `bw_artifact_sha256` and `bw_better_sqlite3_version` in defaults; add `.artifacts/` to `.gitignore`.
- [ ] **Step 3:** Verify: `tar tzf` lists `server.js` and `helpers/shells/createRepo.sh`; re-running the script yields a tarball whose file list is identical. `shellcheck` clean. Commit `build(borgwarehouse): add standalone build script`.

### Task 3: Jail, packages, user, mounts, GNU shim, app install

**Files:**
- Create: `roles/bastille_borgwarehouse/{meta/main.yml,tasks/main.yml,tasks/jail.yml,tasks/app.yml,templates/gnu-shim.j2,tests/test_shim.sh,README.md}`

**Interfaces:**
- Consumes: Task 1 dataset vars, Task 2 artifact vars, `bastille_network_bridge` from the `bastille` role.
- Produces: jail `borgwarehouse-jason` running at 192.168.1.152; user `borgwarehouse` (uid/gid 1001, home `/home/borgwarehouse`); nullfs mounts repos -> `/home/borgwarehouse/repos`, config -> `/home/borgwarehouse/app/config`; app at `/home/borgwarehouse/app` (root-owned); shim dir `/usr/local/libexec/borgwarehouse/gnubin` containing `sed`, `stat`, `du` that exec `gsed`, `gstat`, `gdu`.

- [ ] **Step 1: Write the failing test** `tests/test_shim.sh` (runs inside the jail via `bastille cmd`): with `PATH=/usr/local/libexec/borgwarehouse/gnubin:$PATH`, assert `sed --version` mentions GNU, `stat -c %Y /etc/passwd` prints an integer, `du -s -L` of a 1 MiB test file prints `1024` (1K blocks), and `sed -ri 's/a/b/' tmpfile` edits in place.
- [ ] **Step 2:** Run it against the not-yet-built jail. Expected: fails (jail absent).
- [ ] **Step 3:** Implement, modelled on `roles/bastille_watcher/tasks/main.yml` (guarded create with `-B -g`, resolv.conf seed, defaultrouter, start). ZFS datasets created on the host (`community.general.zfs`, `canmount=on`, owned 1001:1001). Packages: `node24 npm-node24 borgbackup bash jq gsed coreutils curl python3 gmake`. Mounts via `bastille mount` (idempotent: check `fstab` first). Unpack the artifact only when `bw_artifact_sha256` differs from a stamp file. Rebuild `better-sqlite3@{{ bw_better_sqlite3_version }}` in a temp dir with `npm install --build-from-source --nodedir=/usr/local` and copy its `build/Release/better_sqlite3.node` over the artifact's copy.
- [ ] **Step 4:** Run `ansible-playbook playbooks/borgwarehouse_jason.yml --check --diff` (playbook created here: hosts `mimir.starnix.net`, role `bastille_borgwarehouse`), then apply. Run `tests/test_shim.sh`. Expected: PASS. Also `bastille cmd borgwarehouse-jason su -m borgwarehouse -c "cd /home/borgwarehouse/app && node -e \"require('better-sqlite3')(':memory:')\""` exits 0.
- [ ] **Step 5:** Re-run the playbook. Expected: `changed=0`. Commit `feat(borgwarehouse): jail, packages and app install`.

### Task 4: Services, sshd, cron, secrets

**Files:**
- Create: `roles/bastille_borgwarehouse/{tasks/services.yml,templates/borgwarehouse.rc.j2,templates/borgwarehouse.env.j2,templates/sshd_config.j2,templates/cron.j2,handlers/main.yml}`

**Interfaces:**
- Consumes: Task 3 paths; run-time vars `vault_bw_better_auth_secret`, `vault_bw_cronjob_key`, `vault_bw_setup_secret`, `vault_bw_oidc_client_secret`, `vault_bw_smtp_password`.
- Produces: rc.d service `borgwarehouse` (daemon(8) as `borgwarehouse`, env file `/usr/local/etc/borgwarehouse.env` mode 0600 root, `PATH` with the shim first, exports `SSH_SERVER_FINGERPRINT_{RSA,ED25519,ECDSA}` from host keys at start), listening on `:3000`; sshd on `:22` with the upstream policy (publickey only, `AllowUsers borgwarehouse`, `AllowTcpForwarding no`, `X11Forwarding no`, `PermitTTY no`, `PermitRootLogin no`); hourly cron for `/api/v1/cron/status` and `/api/v1/cron/storage`.

- [ ] **Step 1:** Assert secrets like the watcher role (non-empty, >= 32 chars for the two app secrets; `no_log`). `OIDC_*` vars are optional in this task: render them only when `vault_bw_oidc_client_secret` is set, and render `DISABLE_PASSWORD_LOGIN=true` only when `bw_disable_password_login` is true (default false).
- [ ] **Step 2:** Implement templates and services; `authorized_keys` created empty with 0600 if missing (never templated, the app owns it). Add a newsyslog entry for the app log like the watcher role's Gatus one.
- [ ] **Step 2b:** Forward the jail's `auth.*` and the app log to Graylog: a `/etc/syslog.d/graylog.conf` in the jail pointing at the same target and format the `roles/syslog` role uses on hosts (read its defaults; no other jail does this yet, so keep it a small task file `tasks/syslog.yml`). Verify a failed test login from the operator's box appears in Graylog (search `source:borgwarehouse-jason`).
- [ ] **Step 3:** Apply. Verify: `curl -s -o /dev/null -w '%{http_code}' http://192.168.1.152:3000/` is 200 or 307 to `/setup`; `ssh -o PasswordAuthentication=yes -o PubkeyAuthentication=no borgwarehouse@192.168.1.152` is refused without a password prompt; `sshd -T` in the jail shows the policy above.
- [ ] **Step 4:** `bastille restart borgwarehouse-jason`, wait, repeat step 3's checks and `mount | grep borgwarehouse-jason` shows both nullfs mounts. Re-run playbook: `changed=0`. Commit `feat(borgwarehouse): services, sshd and cron`.

### Task 5: Last-backup metrics

**Files:**
- Create: `roles/bastille_borgwarehouse/files/bw-metrics.sh`, `roles/bastille_borgwarehouse/tests/test_metrics.sh`, `roles/bastille_borgwarehouse/tests/fixtures/repo.json`

**Interfaces:**
- Produces: `bw-metrics.sh REPO_JSON OUTFILE` writing atomically (tmp + mv) Prometheus text with, per repo, `borgwarehouse_repo_last_backup_timestamp_seconds{repo="<repositoryName>",alias="<alias>"}` (from `lastSave`), `borgwarehouse_repo_alert_window_seconds{...}` (from `alert`), `borgwarehouse_repo_storage_used_bytes{...}`; node_exporter (`node_exporter` pkg) in the jail on `:9100` with `--collector.textfile.directory=/var/db/node_exporter`; cron every 5 min.

- [ ] **Step 1: Write the failing test** `test_metrics.sh` using the fixture (two repos, one with `lastSave: 0`): assert the output contains `borgwarehouse_repo_last_backup_timestamp_seconds{repo="06bc1298",alias="Jason"} 1791300909` and an alert-window line `604800`, and that a repo with `lastSave: 0` still emits its line (value 0).
- [ ] **Step 2:** Run; expected FAIL (script absent).
- [ ] **Step 3:** Implement with `jq`; read the real `repo.json` field names from the live Kubernetes instance's file (`repositoryName`, `alias`, `lastSave`, `alert`, `storageUsed` -- confirm `storageUsed` units against the UI).
- [ ] **Step 4:** Test passes; `shellcheck` clean. Deploy; `curl -s http://192.168.1.152:9100/metrics | grep borgwarehouse_` shows lines (none yet if no repos: header only is fine). Commit `feat(borgwarehouse): export last-backup metrics`.

### Task 6: ArgoCD, DNS and first sign-in

**Files:**
- Modify (ArgoCD, branch `feat/borgwarehouse-jason`): `applications/authentik/authentik-blueprints.yaml`, `applications/cloudflare/cloudflare.yaml`
- Create (ArgoCD): `applications/monitoring/borgwarehouse-jason-alerts.yaml`
- Modify (dns): `starnix.net.zone` (`jason-borg IN A 192.168.1.152`, bump serial)

**Interfaces:**
- Produces: Authentik app slug `borgwarehouse-jason`, provider `borgwarehouse-jason-oidc`, `client_id: borgwarehouse-jason`, redirect `https://jason.borg.starnix.net/api/auth/callback/oidc`, issuer `https://auth.starnix.net/application/o/borgwarehouse-jason/`; policy bindings for users `sasha` and Jason's Authentik username; tunnel route `jason.borg.starnix.net -> http://192.168.1.152:3000`; ScrapeConfig `borgwarehouse-jason` on `192.168.1.152:9100`; alerts `BorgWarehouseJasonDown` (`up == 0` for 15m), `BorgWarehouseJasonBackupStale` (`time() - borgwarehouse_repo_last_backup_timestamp_seconds > borgwarehouse_repo_alert_window_seconds` for 1h, only where timestamp > 0).

- [ ] **Step 1:** Blueprint modelled on `warpgate-oidc.yaml` (confidential client, autogenerated secret, RS256, `sub_mode: user_username`), including the email + `email_verified=true` scope mapping (same reason as Warpgate). Look up Jason's Authentik username with the API; bind both users like `hermes-app`. Tunnel route next to `log.starnix.net`; confirm the cloudflared CiliumNetworkPolicy's `192.168.1.0/24` rule allows port 3000 (add it if ports are restricted). Validate: `kubectl apply --dry-run=server` on the three files, `promtool check rules` via the Prometheus pod. PR, merge, confirm Argo apps Synced/Healthy and the blueprint applied (worker logs). dns PR, merge, `dig @192.168.7.211 jason-borg.starnix.net` returns 192.168.1.152.
- [ ] **Step 2:** Copy the generated client secret from Authentik into OpenBao `secret/cluster/borgwarehouse-jason` (`oidcClientSecret`, `kv patch`), re-run the playbook. In the UI (`https://jason.borg.starnix.net`, valid cert), complete `/setup` with `setupSecret`, creating Jason's account with his Authentik email. If the app supports more than one user, add the operator's account too; otherwise note that the operator signs in as Jason's account for support.
- [ ] **Step 3 (Review Focus 1, 2):** In the UI create a test repo with a throwaway key and quota 1 GB. Verify: `authorized_keys` gained exactly one `command="cd /home/borgwarehouse/repos;borg serve --restrict-to-repository ... --storage-quota 1G",restrict <key>` line; `borg init` from the operator's box with that key over `192.168.1.152:22` works; after the storage cron the UI size matches `du -sk` (1K blocks) within 5%; edit quota to 2 GB rewrites the line; delete removes the line and the directory. Before deleting: set the test repo's alert window to the smallest the UI allows with no backups, trigger `/api/v1/cron/status` by hand, and confirm the stale-backup email arrives at the account's address (the operator's for the test) and `BorgWarehouseJasonBackupStale` goes pending. Prometheus shows `up{job="borgwarehouse-jason"} == 1`.

### Task 7: Pre-cutover checks (no changes to the old instance)

- [ ] **Step 1:** Confirm the Kubernetes pod still reports 3.8.1 (`package.json`). Copy its `repo.json` entries for `06bc1298` and `e0c360bc` and their two `authorized_keys` lines to the operator's scratch space (read-only).
- [ ] **Step 2:** Tell the operator the cutover is ready, list the steps of Task 8, and wait for them to arrange the pause with Jason.

### Task 8: Cutover (operator-gated)

- [ ] **Step 1:** Operator confirms Jason's backups are paused. Remove the two `authorized_keys` lines from the Kubernetes instance (keep a backup of the file) so nothing can write during the copy.
- [ ] **Step 2:** On mimir: `rsync -aH --numeric-ids /mnt/Backup/repos/{06bc1298,e0c360bc} /mnt/Vault/borgwarehouse-jason/repos/`, then `chown -R 1001:1001`. Stop the app, append the two `repo.json` entries (keep ID, alias, quota, alert, comment) and the two `authorized_keys` lines verbatim, start the app.
- [ ] **Step 3:** In the jail, as `borgwarehouse`: `borg check --repository-only` on both repos passes (no passphrase needed). The UI lists both repos with their history dates; metrics show both repos.
- [ ] **Step 4:** Ask the operator, then repoint the UDM "Borg" forward to `192.168.1.152:22` via `PUT /proxy/network/api/s/default/rest/portforward/<id>` (GET the full object, change `fwd`/`fwd_port`). Verify from outside the LAN path if possible (`ssh-keyscan -p 2222 <WAN>` shows the jail's new key) or with the operator.
- [ ] **Step 5 (Review Focus 4):** Give the operator, for Jason: `ssh-keygen -R '[borg.starnix.net]:2222'` and the jail's ED25519/RSA fingerprints. Jason runs a backup from frodo (and aragorn if still in use); both appear in the UI with today's date and in `borgwarehouse_repo_last_backup_timestamp_seconds`.
- [ ] **Step 6:** Jason signs in with password once and links Authentik under Account Settings, Linked accounts. Confirm SSO sign-in works for him and is refused for an Authentik user not in the binding.
- [ ] **Step 7 (Review Focus 5):** Only after step 6 succeeded: set `bw_disable_password_login: true` in `host_vars/mimir.starnix.net.yml`, re-run the playbook, confirm the login page shows only the Authentik button. Commit, PR, merge.
- [ ] **Step 8:** Record the UDM forward change in the spec (or codify it if the UniFi playbooks gain port-forward support). Update `README.md` with operations notes (setup secret, adding repos, the shim, the rebuild of `better-sqlite3` on upgrade).

### Task 9: Retire the old copies (operator approval required)

- [ ] **Step 1:** After at least one successful backup per active machine and the operator's explicit OK: remove the two repos from the Kubernetes instance's `repo.json` (UI delete would also delete data -- prefer editing state after the data move) and `rm -rf /mnt/Backup/repos/{06bc1298,e0c360bc}`. Leave `f99c1023` and the `59f39a0e` line untouched.
- [ ] **Step 2:** With the operator, confirm their own instance still works on the LAN (a `borg list` of `f99c1023` against `borg.starnix.net:2222` from inside the LAN succeeds), and update the notes.
