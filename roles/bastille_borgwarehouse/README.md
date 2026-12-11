# bastille_borgwarehouse

A dedicated [BorgWarehouse](https://borgwarehouse.com/) 3.8.1 instance for
Jason, in a Bastille VNET jail `borgjason` on mimir (192.168.1.152). His borg
repos live on the `Vault` pool. It replaced the Kubernetes instance for his
backups; the operator's own repos stay on Kubernetes. Design:
`docs/superpowers/specs/2026-12-10-borgwarehouse-jason-jail-design.md`.

| Path in | Reaches | Notes |
|---|---|---|
| WAN tcp/2222 (UDM "Borg" forward) | jail sshd :22 | `borg serve` only, per-repo `authorized_keys` |
| `https://jason-borg.starnix.net` (Cloudflare tunnel) | jail :3000 | web UI, Authentik SSO only |
| LAN `http://borgjason.starnix.net:3000` | jail :3000 | same UI |

## Run

```sh
# 1. Build the app bundle on Linux (Next.js has no FreeBSD SWC binary).
#    Writes .artifacts/borgwarehouse-3.8.1-standalone.tar.gz; check its
#    sha256 against bw_artifact_sha256.
roles/bastille_borgwarehouse/files/build-standalone.sh .artifacts

# 2. Render the secrets from OpenBao to a private temp file, run, shred.
V=$(mktemp); chmod 600 "$V"
vault kv get -format=json secret/cluster/borgwarehouse-jason | jq '.data.data |
  {vault_bw_better_auth_secret: .betterAuthSecret,
   vault_bw_cronjob_key: .cronjobKey, vault_bw_setup_secret: .setupSecret,
   vault_bw_smtp_password: .smtpPassword,
   vault_bw_oidc_client_secret: .oidcClientSecret}' > "$V"
ansible-playbook playbooks/borgwarehouse_jason.yml -e @"$V" [--check --diff]
shred -u "$V"
```

Snapshots come from `playbooks/zfs.yml` (`Vault/borgwarehouse-jason`,
`backup` template: 7 dailies). The host needs `bastille_devfs_net_ruleset:
true` (mimir's host_vars) before the first run.

## Tests

| Script | Run from | Checks |
|---|---|---|
| `tests/test_services.sh` | workstation | web UI, SSO-only login, sshd policy, app env, mounts, cron |
| `tests/test_sshguard.sh` | workstation | jail pf, sshguard ban end to end, Wazuh feed |
| `tests/test_shim.sh` | on mimir: `sh test_shim.sh` | GNU tool shim, better-sqlite3 |
| `tests/test_metrics.sh` | workstation | `bw-metrics.sh` against `fixtures/repo.json` |

`test_sshguard.sh` fakes sshd failures from 203.0.113.77, which Wazuh
alerts on too. `test_services.sh` makes one refused SSH login from the
workstation; about 15 runs inside 30 minutes would get a non-whitelisted
workstation banned for a few minutes.

## Things that bite

- **Single account.** BorgWarehouse has one user per instance (`jason`).
  Authentik SSO links to it by email, so only Jason can sign in; the
  operator has no UI access by design.
- **SSO only, and the flag is not enough.** `DISABLE_PASSWORD_LOGIN=true`
  closes better-auth's email route, but 3.8.1 still loads the username
  plugin, whose `/sign-in/username` ignores the flag. The account's
  `credential` row in `better_auth.sqlite` was deleted on 2026-12-10
  (backup beside it: `*.bak-20261210-sso-only`). `test_services.sh`
  asserts no stored password exists. The role refuses to run without
  the OIDC client secret, since dropping SSO would leave no way in.
  To restore password login: set
  `bw_disable_password_login: false`, re-run, and restore that backup.
- **GNU tools.** The app's helper scripts assume GNU `sed`, `stat` and
  `du`. `run.sh` puts a shim of `gsed`, `gnustat` and `gdu` first on PATH
  and unsets `BLOCKSIZE` (login.conf sets `K`, which breaks `gdu` output).
- **better-sqlite3** has no FreeBSD prebuilt; `app.yml` compiles it in the
  jail with node-gyp against `/usr/local` headers.
- **Jail name.** Bastille VNET jail names may not contain `-` or `_`,
  hence `borgjason`.
- **LAN command.** Repos copied from the old instance had
  `lanCommand: true`, which makes the UI show the LAN host with no port.
  Keep it false: Jason connects from outside.
- **`borg.starnix.net` inside the LAN** still resolves to the Kubernetes
  instance (192.168.7.209). Test the jail at `192.168.1.152:22`.

## sshguard and the jail's pf

Keys-only sshd already stops logins, but scanners hammer the port.
sshguard reads `/var/log/auth.log` and bans repeat offenders (about 3
failures; bans grow on repeats) in the jail's own pf table `<sshguard>`.
There is deliberately no persistent blacklist: a stale job on one of
Jason's machines (rejected keys count as attacks) must not ban his
address for good. To lift a ban now:
`bastille cmd borgjason pfctl -t sshguard -T delete <ip>`. The LAN and the Kubernetes range are
whitelisted. mimir's own pf does not filter bridged jail traffic, so
Wazuh active response on the host cannot ban for the jail.

- pf needs `/dev/pf`: the jail uses devfs ruleset 14 (`bastille_net`).
- **The jail runs at securelevel 1.** At 2, pf refuses table writes as
  well as rule loads, so sshguard would detect but never ban (seen
  2026-12-10). In a jail, 2 would only add a pf lock.
- pf, devfs and securelevel changes restart the jail (about 10 s).

The jail's `auth.log` also goes to Wazuh through mimir's agent (ArgoCD
`applications/wazuh/shared/default/agent.conf`, a block scoped to
`mimir.starnix.net`) and to Graylog through the jail's rsyslog.

## Monitoring

- node_exporter in the jail on :9100 with textfile metrics from
  `bw-metrics.sh` every 5 minutes (last backup time, alert window and
  storage per repo).
- Prometheus job `borgwarehouse-jason` and alerts in ArgoCD
  `applications/monitoring/borgwarehouse-jason-alerts.yaml`.
- BorgWarehouse emails Jason about stale repos (7-day window per repo).

## Cutover record (2026-12-10)

- Copied repos `06bc1298` ("Jason", aragorn) and `e0c360bc` ("jason2",
  frodo) from `/mnt/Backup/repos` with rsync; same IDs, aliases, quotas
  (1000 GB) and keys. `borg check --repository-only` passed on both.
- UDM port forward **"Borg"** changed by hand (no Home playbook manages
  port forwards): WAN tcp/2222 was `192.168.7.209:2222` (Kubernetes),
  now `192.168.1.152:22` (this jail).
- Jason clears the old host key once per machine:
  `ssh-keygen -R '[borg.starnix.net]:2222'`. New fingerprints:
  ED25519 `SHA256:tDdVooL1DaZeFGuQbxHRxEOma/x7Wis/kDeR3n9Zes4`,
  RSA `SHA256:Hc3A+/VJpIZYWO+jsLxvXJWHh3l4dZ52+7uUDPQ/4so`.
- The old copies and their Kubernetes entries are removed after Jason's
  first backup lands here.
