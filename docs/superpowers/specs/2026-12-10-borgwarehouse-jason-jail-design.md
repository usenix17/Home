# BorgWarehouse jail for Jason -- design

Status: draft for operator review (2026-12-10).

## Intent

Jason (the operator's brother) backs up off-site to the operator's
BorgWarehouse. Today that is the shared Kubernetes instance
(`ArgoCD/applications/borgwarehouse`, LB VIP `192.168.7.209`, repos on
mimir's `Backup` pool over NFS), reached through a UDM port forward.

Give him his own BorgWarehouse instance, native on FreeBSD in a Bastille
jail on mimir, with his repos on the new `Vault` pool. The web UI is public
at `https://jason-borg.starnix.net` through the Cloudflare tunnel, with
Authentik SSO. Borg traffic keeps using the existing port forward,
repointed at the jail.

Why: separate his data and his blast radius from the operator's own
backups, use the empty `Vault` pool (raidz2, about 3.4 TB usable), and give
him a web UI he can reach from outside.

## Goals

- A BorgWarehouse instance in a jail on mimir, serving only Jason.
- His repo storage on a dataset in `Vault`.
- Web UI at `https://jason-borg.starnix.net` via the Cloudflare tunnel.
- Sign-in through Authentik (generic OIDC) against his FreeIPA account,
  with password login disabled once his account is linked.
- Both of his existing repos moved over with history intact, each with its
  existing SSH public key and quota unchanged: `06bc1298` (jason@aragorn,
  172 GB) and `e0c360bc` (jason@frodo, 720 GB).
- The UDM "Borg" port forward (WAN tcp/2222) repointed from
  `192.168.7.209:2222` to the jail.
- Everything reproducible from git: `Home` (jail, ZFS, sanoid) and `ArgoCD`
  (tunnel route, Authentik blueprint).

## Non-goals

- Changing the operator's own BorgWarehouse on Kubernetes. It stays, on
  `Backup`, and keeps serving the operator's repos. It simply stops being
  reachable from the internet once the port forward moves.
- Anything installed on Jason's machine. The only change he sees is a new
  SSH host key to accept once. The unused Nebula router (`~/nebula`) stays
  parked.
- LDAP sign-in. BorgWarehouse has no LDAP support; OIDC is the path.
- Multi-tenant or self-service sign-up.

## Anti-goals (failure even if it "works")

- Jason's backups break silently, or his history is lost or forked.
- Long-lived snapshots on the repo dataset: borg rewrites segments, and
  this exact pattern filled `Backup` on 2026-10-17.
- GNU-vs-BSD tool differences making repo management misbehave quietly
  (wrong sizes, `authorized_keys` not edited).
- Secrets in git (all repos are public).
- Running the app as root, or a jail that can reach more than it needs.

## Decisions made by the operator

- Native FreeBSD in a Bastille jail on mimir (not a Linux VM, not Docker).
- Backing storage on the `Vault` pool.
- A separate instance for Jason only; the Kubernetes instance stays for the
  operator.
- Borg keeps using a UDM port forward (no Nebula, no cloudflared on his side).
- Web UI exposed through Cloudflare at `jason-borg.starnix.net`; the name in
  the hostname is acceptable in public git.
  (Originally `jason.borg.starnix.net`; changed 2026-12-10 because
  Cloudflare's free edge certificate covers only one level below
  `starnix.net`.)
- Sign-in via OIDC/LDAP if possible; OIDC through Authentik it is. Jason has
  a FreeIPA account already linked in Authentik.
- Move both of Jason's repos.
- Only Jason uses the WAN 2222 forward, so it is repointed (no new port).
- No append-only mode (same as today); the 7-day ZFS snapshots are the
  safety net. Client-side prune/compact keeps working.
- Alerting: BorgWarehouse emails Jason when his backups go stale (reuse the
  existing SMTP credential), and a Prometheus alert on last-backup age goes
  to the operator through Alertmanager.

## Facts established

- BorgWarehouse v3.8.1 (the version running on Kubernetes; latest release,
  2026-11-13). Next.js 16 + better-auth, `better-sqlite3` (native module),
  Node 24, borg 1.4.x, OpenSSH, supervisord in the upstream image.
- OIDC (docs: https://borgwarehouse.com/docs/admin-manual/oauth-oidc/):
  env `OIDC_CLIENT_ID`, `OIDC_CLIENT_SECRET`, `OIDC_ISSUER_URL`
  (`https://auth.starnix.net/application/o/<slug>/`), `OIDC_PROVIDER_NAME`.
  Callback `https://jason-borg.starnix.net/api/auth/callback/oidc`; scopes
  `openid email profile`. OIDC cannot create accounts: a local account with
  the same email must exist, and the user links the provider under Account
  Settings, Linked accounts. `DISABLE_PASSWORD_LOGIN=true` only after linking.
- Upstream helper scripts (`helpers/shells/*.sh`, bash) use GNU `sed -i` /
  `sed -ri`, `stat -c %Y`, and `du -s` (GNU 1K blocks; BSD `du` reports
  512-byte blocks), plus `jq`, `timeout`, `readlink -f`. They assume
  `home=/home/borgwarehouse` and edit `~/.ssh/authorized_keys`.
- Upstream sshd config: publickey only, `AllowUsers borgwarehouse`, no TCP
  forwarding, no TTY. Repo access is one `authorized_keys` line per repo:
  `command="cd <pool>;borg serve [--append-only] --restrict-to-repository
  <pool>/<id> --storage-quota <N>G",restrict <pubkey>`.
- App state is `config/` (`repo.json`, `users.json`, `better_auth.sqlite`,
  `versions/`), `ssh/` (authorized_keys), `ssh_host/` (host keys), `repos/`.
- The Kubernetes pod reports BorgWarehouse 3.8.1 (`package.json`), although
  its manifest uses the unpinned image and v2-era `NEXTAUTH_*` env names.
  Pinning that image is out of scope here, but do not let it upgrade during
  the migration (check the running version before touching its state).
- Repos on the Kubernetes instance (2026-12-10): `06bc1298` Jason
  (jason@aragorn, 172 GB, last backup 2026-10-06), `e0c360bc` Jason
  (jason@frodo, 720 GB, last backup 2026-12-01), `f99c1023` the operator,
  and an `authorized_keys` line for `59f39a0e` (finn@finnmac, 71 GB) that is
  not in `repo.json`. None are append-only.
- Current UDM forward "Borg": WAN tcp/2222 to `192.168.7.209:2222`, source
  any, interface all.
- mimir has existing `bastille_*` roles (graylog, watcher, triage, minio)
  and `roles/zfs` manages sanoid with per-dataset templates; `backup` =
  7 daily, no hourly/monthly.

## Design

### Jail and storage (`Home`)

- New role `bastille_borgwarehouse` and playbook, modelled on
  `bastille_graylog` / `bastille_watcher`. VNET jail on mimir's LAN bridge
  with its own free `192.168.1.x` address and a LAN A record for the jail in
  `dns/starnix.net.zone` (`borgjason`). `jason-borg.starnix.net` is the
  tunnel hostname; the zone carries `jason-borg CNAME cf` so LAN clients
  reach it the same way (as for `log`).
- Dataset `Vault/borgwarehouse-jason` (child datasets for `repos` and app
  state are fine), nullfs-mounted into the jail. `Vault` itself gets a
  sanoid entry with the `backup` template (7 daily, recursive as needed).
- Inside the jail: `borgbackup` (1.4.x), `node24`, `bash`, `jq`, `gsed`,
  `coreutils`, OpenSSH (base sshd on the jail's own instance, port 22 or
  2222), and a process supervisor (rc.d services are preferred over
  supervisord).
- Run the app as an unprivileged `borgwarehouse` user with home
  `/home/borgwarehouse`, matching the upstream paths so the scripts work
  unmodified. Put a shim directory first on the app's `PATH` mapping
  `sed`->`gsed`, `stat`->`gstat`, `du`->`gdu` (and anything else the
  builder finds) rather than patching upstream scripts.
- sshd mirrors the upstream config (publickey only, `AllowUsers
  borgwarehouse`, no forwarding, no TTY). Fresh host keys.
- Wazuh / pf on mimir: accept the standard 30-minute ban on repeated failed
  logins (builder's-call ruling: borg uses key auth only, so failures mean
  misconfiguration or an attacker; no allowlist or exemption). Make sure the
  jail's sshd log reaches Graylog like other jails.

### Build

- Next.js has no native FreeBSD SWC binary. Build the app on Linux from the
  `v3.8.1` tag with `output: 'standalone'` (as the upstream Dockerfile does),
  ship the standalone output + `public` + `.next/static` + `helpers/shells`
  to the jail, and rebuild `better-sqlite3` for FreeBSD/Node 24 in the jail.
  Where the build runs and how the artifact is versioned and fetched is the
  builder's call; pin to the release tag and record a checksum.

### App configuration

- Env: `FQDN` (the public hostname Jason's borg uses), `SSH_SERVER_PORT=2222`
  (the WAN port shown in generated commands), `BETTER_AUTH_URL=
  https://jason-borg.starnix.net`, `BETTER_AUTH_SECRET`, `CRONJOB_KEY`,
  `OIDC_*`, `DISABLE_INTEGRATIONS=true`, `NEXT_TELEMETRY_DISABLED=1`.
  `DISABLE_PASSWORD_LOGIN=true` is set only after the account is linked.
- The upstream cron (status + storage jobs, hit with `CRONJOB_KEY`) runs from
  the jail's cron.
- Secrets (`BETTER_AUTH_SECRET`, `CRONJOB_KEY`, OIDC client secret) live in
  Ansible Vault in `Home` (the OIDC client secret also in OpenBao for the
  Authentik side, see below). Never in git in clear.

### Authentik and Cloudflare (`ArgoCD`)

- Authentik blueprint in `applications/authentik/authentik-blueprints.yaml`:
  OAuth2/OIDC provider + application (slug e.g. `borgwarehouse-jason`),
  redirect URI above, scopes `openid email profile`, and a policy binding
  allowing Jason and the operator only. Client secret from OpenBao via the
  existing blueprint pattern. Watch the known `email_verified` mapping
  gotcha (see Semaphore/Warpgate notes); better-auth trusts the `oidc`
  provider for linking, so it should not block, but verify.
- Tunnel route `jason-borg.starnix.net` -> `http://<jail-ip>:3000` in
  `applications/cloudflare/cloudflare.yaml`. Check the cloudflared egress
  policy allows that LAN destination.

### Migration

1. Build and verify the jail with an empty repo set; create Jason's local
   account (email = his Authentik email) and the admin.
2. Pause Jason's backups (coordinate with him; the operator owns that
   conversation).
3. Copy `06bc1298` and `e0c360bc` from `/mnt/Backup/repos/` to the new
   repos dataset (rsync or similar; repos must not be written during the
   copy), and recreate each repo entry in the new instance with the same ID,
   alias, quota and public key, so each `authorized_keys` line points at the
   copied repo. `borg check --repository-only` passes on each copy.
4. Repoint the UDM "Borg" forward to `<jail-ip>:2222` (and codify it if the
   `Home` UniFi playbooks support port forwards; otherwise record it).
5. Jason runs one backup from each machine (aragorn, frodo), accepts the
   new host key; both succeed and show in the UI. aragorn has not backed up
   since 2026-10-06, so the operator checks with Jason whether it is still
   in use.
6. Jason links Authentik in the UI; then set `DISABLE_PASSWORD_LOGIN=true`.
7. Only after successful backups and operator approval: remove both repos
   from the Kubernetes instance (UI or repo.json + authorized_keys) and
   delete their data from `Backup`. Leave the operator's repo and the
   `59f39a0e` (finn@finnmac) line alone.

### Protection and monitoring

- No append-only (operator decision). 7-day sanoid snapshots (`backup`
  template) on the repos dataset.
- BorgWarehouse SMTP (`MAIL_SMTP_*`, the same sender credential the
  Kubernetes instance uses, copied into Ansible Vault) so its stale-backup
  emails reach Jason. Per-repo alert windows carried over from the old
  instance (7 days for both).
- Prometheus alert to the operator on last-backup age per repo, plus an
  up-check for the web UI and the SSH port. How the age is exposed
  (textfile exporter in the jail reading `getLastSave.sh`, the app's API, or
  similar) is the builder's call.

## Left to the builder

- Jail IP, jail name, VNET details, which supervisor, exact dataset layout.
- Build pipeline location and artifact handling (pinned to v3.8.1).
- Copy mechanism for the repo.
- Whether the UDM port forward can be codified with the current collection.
- Probe and last-backup-age exporter mechanism.

## Success criteria

- `https://jason-borg.starnix.net` loads with a valid cert; SSO through
  Authentik signs Jason in; password login is disabled; someone not in the
  binding is refused.
- Jason's backup over WAN tcp/2222 succeeds against the jail; the repo shows
  his full archive history (archive list matches the pre-move list).
- Stopping a test repo's backups past its window fires both the email and
  the Prometheus alert.
- The UI shows correct storage used (cross-check with `du -sk`) and last
  backup time.
- Creating, editing quota, toggling append-only and deleting a test repo in
  the UI all edit `authorized_keys` correctly.
- Jail, dataset, sanoid, tunnel route and blueprint all come from git; a
  re-run of the playbook is a no-op.
- The operator's own Kubernetes BorgWarehouse is unaffected (LAN backups
  still work).
