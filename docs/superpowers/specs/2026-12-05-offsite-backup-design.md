# Offsite Backup of mimir to fuzzy -- Design

- **Date:** 2026-12-05
- **Status:** Draft, awaiting approval
- **Owner:** sasha
- **Hosts:** `mimir.starnix.net` (source NAS), `fuzzy.starnix.net` (offsite
  target, new), `vault.starnix.net` (OpenBao, DigitalOcean)

## 1. Intent

mimir is the home NAS (FreeBSD 15.1, ZFS). Its pools are mirrored, have hot
spares, and are scrubbed and snapshotted, so a single disk failure is already
handled. What mimir cannot survive is losing the whole machine: theft, fire, or
a dead pool. This project keeps a second copy of the data that matters in a
different physical location so that any of those events is recoverable.

The offsite box is an old Intel Mac Mini (`Macmini7,1`, late 2014:
i7-4578U, 16 GB soldered RAM, gigabit Ethernet, USB 3.0), renamed
`fuzzy.starnix.net`, running FreeBSD with an 18 TB WD external USB drive as
the backup target. fuzzy lives somewhere other than mimir's house and is
reachable only over the Nebula mesh (defined.net). Because fuzzy sits in a
place sasha does not fully control, the backup drive is GELI-encrypted and the
key is never stored on fuzzy. The key lives in OpenBao on `vault.starnix.net`,
which runs in DigitalOcean and so is not lost in the same fire as mimir, with
an offline copy in sasha's password manager.

The key design choice: **unlocking is always a manual act by sasha; backups
are automatic.** sasha runs an unlock script that pulls the key from OpenBao
and pipes it into fuzzy. fuzzy then stays unlocked until it reboots or sasha
locks it. mimir replicates nightly into whatever is there, and fails loudly
when the pool is locked. mimir never sees the key and holds no OpenBao
credential.

### Threats in scope

| Threat | Covered by |
|---|---|
| mimir stolen, burned, or flooded | Copy on fuzzy at another site |
| A mimir pool dies beyond repair | Copy on fuzzy |
| fuzzy or its drive stolen | GELI. Moving fuzzy cuts its power, which locks the drive, and nothing automatic will ever unlock it again |
| Someone at fuzzy's site browses a powered-off or rebooted fuzzy | Same as above |

### Explicitly out of scope / accepted risks

- **Ransomware / malicious deletion.** sasha is not concerned about it. No
  append-only, immutable, or pull-based-isolation design is needed. mimir is
  trusted to push to fuzzy.
- **Availability of the backup.** There is no SLA on fuzzy's internet link or
  on how fast a restore must happen. fuzzy is cold storage, never used for
  live reads or writes.
- **Accepted risk: root on a running, unlocked fuzzy.** While unlocked, the
  plaintext is readable by anyone who gets root on fuzzy without cutting its
  power. That's the cost of "unlock once, back up nightly", and it is
  accepted. Passwordless sudo for `wheel` (kept from the fleet baseline)
  means any `wheel` login on fuzzy is root, which is also accepted.
- **Accepted risk: FreeIPA host keytab on fuzzy.** fuzzy's FreeIPA host
  keytab sits on its unencrypted boot disk at the remote site. A stolen
  fuzzy exposes that host principal, so theft response includes removing
  fuzzy's host entry in FreeIPA.

## 2. Goals, non-goals, anti-goals

### Goals

- **G1 (Must):** Replicate every dataset under mimir's `Store` pool,
  recursively, to fuzzy, automatically every night. Extended 2026-12-20 to
  `Comet`, `Backup` and `Vault` (see 10.1).
- **G2 (Must):** The fuzzy backup drive is GELI-encrypted. Its key exists
  only in OpenBao, in sasha's password manager, and in kernel memory on fuzzy
  while attached.
- **G3 (Must):** Unlocking fuzzy is only ever done by sasha, by hand, with a
  POSIX `sh` script that pulls the key from OpenBao and pipes it over SSH
  (Nebula) into `geli attach` on fuzzy. Nothing unlocks fuzzy automatically.
- **G4 (Must):** When the nightly backup fails for any reason, including
  fuzzy being locked after a reboot or power cut, it fails loudly: a message
  lands in sasha's Discord via webhook.
- **G5 (Must):** Everything is deployed by a new Ansible role in
  `/kronos/IaC`, following the conventions of existing roles (`zfs`,
  `smartd`, etc.). fuzzy also gets the fleet-wide `freebsd` baseline
  (FreeIPA, sudoers), by sasha's decision on 2026-12-05.
- **G6 (Should):** fuzzy keeps a longer history than mimir does. (Except
  the borg trees added in 10.1, which keep mimir's 7 dailies.)
- **G7 (Should):** No successful backup for 72 hours raises a Discord alert,
  whatever the cause.

### Non-goals

- Backing up `zroot` on mimir. (`Comet`, `Backup` and `Vault` were
  non-goals until 2026-12-20; see 10.1.)
- Making fuzzy a file server, or browsable without an unlock.
- Automating the FreeBSD install on the Mac Mini or its Nebula enrollment
  (both are one-time manual steps, documented in the role README).
- Fast seeding. USB 2.0 makes the first sync slow, and that's accepted.

### Anti-goals (failure even if it "works")

- The GELI key, or any credential that can fetch it, is ever written to
  fuzzy's disks or to mimir.
- Anything unlocks fuzzy without sasha running the unlock by hand: not on
  boot, not on a timer, not from mimir.
- Any change to mimir's pools or datasets: no new datasets, no property
  changes, no extra snapshot schedules. Scripts, packages, SSH keys and cron
  jobs on mimir are fine.
- Backup traffic or key material crosses the internet outside Nebula.
- An automated run destroys datasets or snapshots on fuzzy other than through
  the defined retention policy.
- A locked fuzzy produces a silent failure.

## 3. Current state (observed 2026-12-05)

mimir, FreeBSD 15.1-RELEASE-p3:

| Pool | Layout | Used | Backed up? |
|---|---|---|---|
| Store | 3-way mirror, 9 TB disks, 4 hot spares | 5.15T | **Yes, all of it** |
| Comet | mirror | 2.26T | No |
| Backup | mirror (borg repos) | 1.35T | No |
| Vault | raidz2, empty | ~0 | No |
| zroot | mirror | 205G | No |

`Store` contents: the root dataset (524G) holds `Pictures`, `Documents`,
`IaC`, `sasha`, `bin` and app data (authentik, ghost, minio, harbor, nomad,
wazuh, influx, couch) as plain directories. Child datasets include
`Store/Videos` (1.48T), `Store/Music`, `Store/bastille/**` (jails and the
`ipa9` bhyve zvol), `Store/iocage/**`, `Store/graylog-*`, `Store/.system/**`
(legacy TrueNAS). All are in scope.

Snapshots: sanoid (managed by `roles/zfs`) snapshots `Store` recursively with
the `production` template: 24 hourly, 30 daily, 3 monthly. Snapshot names are
`autosnap_<date>_<time>_<period>`. huginn already pulls
`Store/bastille/vms/ipa9` with syncoid, which leaves `syncoid_huginn...`
snapshots on mimir. Those must be left alone.

Tooling already on mimir: `sanoid`, `syncoid`, `mbuffer`, `pv`, `lzop`,
`zstd`, `curl`. Nebula runs as `/root/dnclient` on interface `defined1`.
mimir's Nebula address is `100.69.0.48`. sshd trusts the OpenBao SSH CA
(`/etc/ssh/trusted-CA.pem`, set up by `playbooks/vault_ssh_ca.yml`).

OpenBao (verified from mimir): `vault.starnix.net` resolves to the Nebula
address `100.69.0.45`, is routed via `defined1`, and `/v1/sys/health` answers
`200`. So OpenBao traffic stays on Nebula from Nebula hosts.

`fuzzy.starnix.net` does not resolve yet. A DNS record pointing at fuzzy's
Nebula address has to be created.

Scheduled jobs on mimir the backup should avoid: smartd short self-test daily
at 02:00, long self-test Saturday 03:00, and periodic(8) daily at 03:01, which
scrubs any pool not scrubbed in 14 days (a scrub of Store takes hours).

Link: fuzzy's site has up to 940 Mbps. No other details or guarantees.

## 4. Architecture

```
  sasha's workstation (any Nebula host with bao + SSH CA cert)
   offsite-unlock (POSIX sh, run by hand)
     1. bao kv get key  <------------------  vault.starnix.net (OpenBao)
     2. pipe key over SSH (Nebula) ------+
                                         v
  mimir.starnix.net                  fuzzy.starnix.net
   offsite-backup (sh, nightly cron)  offsite-ctl unlock (via sudo, as sasha)
     1. check pool imported  ------->   geli attach -k - ; zpool import -N
        locked? -> FAIL LOUDLY          ... stays unlocked until reboot/lock
     2. syncoid Store  ------------->   zfs receive into offsite/Store
                                      offsite-prune (cron on fuzzy)
                                        sanoid --prune-snapshots if imported
```

Two independent paths, with no overlap in what they can do:

- **sasha** (unlock path): holds the OpenBao token and the root-capable login
  on fuzzy. Can attach, detach, import and export.
- **mimir** (backup path): holds only an SSH key for an unprivileged
  `offsite` user on fuzzy with delegated `zfs receive`. Cannot unlock,
  cannot read the key, and has no root on fuzzy.

## 5. fuzzy (target host)

### 5.1 Base system

- FreeBSD 15.x (match mimir's major), installed by hand on the Mac Mini's
  internal disk with a ZFS root (`zroot`).
- Nebula via `dnclient`, enrolled by hand in defined.net, the same way mimir
  runs it.
- Inventory: fuzzy is in the fleet `freebsd` group (FreeIPA enrollment,
  sssd, passwordless sudo for `wheel`, pkgbase) and in a new `offsite`
  group that the offsite role targets. sasha decided on 2026-12-05 to keep
  fuzzy FreeIPA-enrolled with the fleet sudoers, reversing the earlier
  minimal-baseline choice.
- On top of that, the `offsite_backup` role's target side adds:
  - an explicit passwordless sudo rule for `offsite-ctl` (`sasha` is the
    FreeIPA account, already in `wheel`)
  - packages: `sanoid`, `mbuffer`, the chosen compressor, `sudo`
  - ntp, and syslog forwarding to Graylog
- Nice-to-have: the Mac Mini powers on by itself after a power cut (firmware
  setting, set from macOS with `pmset autorestart 1` before wiping). After
  that, fuzzy is back on Nebula but locked, and the nightly alert tells sasha
  to unlock.

### 5.2 Backup drive

- GPT on the 18 TB drive, one `freebsd-zfs` partition labelled `offsite0`,
  addressed as `/dev/gpt/offsite0` so USB device renumbering does not
  matter.
- GELI: `geli init -P -K - -s 4096 -e AES-XTS -l 256 gpt/offsite0`. No
  passphrase (`-P`), key file only, read from stdin. Never marked for
  boot-time attach (`-b` must not be used), and no `geli_devices` in
  `rc.conf`.
- ZFS pool `offsite` on `gpt/offsite0.eli`: single vdev, `compression=lz4`,
  `atime=off`, `cachefile=none` (nothing tries to import it at boot).
  `volmode=none` is set on `offsite/Store` before the first receive, so
  received zvols (the `ipa9` disk) never appear as GEOM devices on fuzzy.
- Received data lives under `offsite/Store`. It is read-only and never
  mounts automatically: the pool is always imported with `zpool import -N`,
  receives use `-u`, and `readonly=on` is set on `offsite/Store` after the
  first receive. How received `mountpoint` properties are neutralised is the
  builder's call, as long as nothing under the received tree mounts on
  import.
- GELI metadata backup (`/var/backups/gpt_offsite0.eli`) may stay on fuzzy
  since it is useless without the key. A copy also goes into OpenBao next to
  the key, so the drive can be recovered if fuzzy's boot disk dies.

### 5.3 `offsite-ctl` (root operations)

`/usr/local/sbin/offsite-ctl`, POSIX `sh`. `sasha` runs it as root via
`sudo -n`. Subcommands:

- `unlock`: reads the base64 key from stdin, decodes it (`b64decode -r`),
  and feeds it to `geli attach -p -k - gpt/offsite0`, then runs
  `zpool import -N offsite`. Idempotent: if already unlocked, it drains
  stdin and exits 0.
- `lock`: `zpool export offsite`, then `geli detach gpt/offsite0.eli`.
  Idempotent. Refuses while a `zfs receive` is running, unless `-f` is
  given.
- `status`: GELI attached yes/no, pool imported yes/no.
- `init`: one-time. Reads the key from stdin, runs `geli init`, attaches,
  and creates the pool and `offsite/Store` with the properties in 5.2.
  Refuses if `gpt/offsite0` already carries GELI metadata.

### 5.4 Backup user

- Local user `offsite`, no password, shell `/bin/sh`.
- mimir's dedicated SSH key in `~offsite/.ssh/authorized_keys` with
  `from="100.69.0.48",restrict`, without a forced command (syncoid has to
  run `zfs`, `mbuffer` and the compressor).
- `zfs allow` on the `offsite` pool for `offsite`: `receive`, `create`,
  `mount`, `hold`, `release`, `rollback`, and the property permissions
  syncoid needs to set. The delegation is stored in the pool, so it survives
  lock and unlock cycles.
- `offsite` has no sudo rights.

### 5.5 Retention and pruning on fuzzy

- sanoid config on fuzzy: `offsite/Store`, `recursive = yes`,
  `autosnap = no`, `autoprune = yes`, `hourly = 0`, `daily = 30`,
  `monthly = 12`, `yearly = 0`. The trees added in 10.1 get their own
  sections: `offsite/Comet` as for Store, the borg trees 7 daily only.
- `offsite-prune` (root cron on fuzzy, daily at 12:00): exits quietly if the
  pool isn't imported, or if a `zfs receive` is running. Otherwise it runs
  `sanoid --prune-snapshots`.
- Snapshots not named `autosnap_*` would never be pruned, so they are
  excluded from the send (in particular huginn's `syncoid_huginn*` snapshots
  on `Store/bastille/vms/ipa9`). Hourlies are excluded too (see 10.2), so
  only daily and monthly `autosnap_` snapshots reach fuzzy.

## 6. Unlock script (sasha, manual)

`offsite-unlock`, POSIX `sh`, kept in the role
(`roles/offsite_backup/files/offsite-unlock`) and run from sasha's
workstation or any Nebula host. Must pass `shellcheck -s sh`, and must run
under both FreeBSD `/bin/sh` and Linux `dash`/`bash --posix`.

```
offsite-unlock [unlock|lock|status|init] [fuzzy-host]
```

Flow for `unlock`:

1. Requires an existing OpenBao login (`bao login` done beforehand; the
   script uses the CLI's normal token lookup and never asks for a token on
   the command line).
2. Requires an SSH login to `sasha@fuzzy.starnix.net` (OpenBao-signed SSH
   cert or key).
3. `bao kv get -field=key_b64 <path>` piped straight into
   `ssh sasha@fuzzy sudo -n offsite-ctl unlock`. Nothing is held in a shell
   variable, written to a file, or passed as an argument.
4. Prints `offsite-ctl status` and exits non-zero if the pool isn't imported.

`lock` and `status` pass through to `offsite-ctl`.

`init` (one-time bootstrap):

1. Generates 64 random bytes (`openssl rand 64 | openssl base64 -A`) inside
   a pipe.
2. Writes `key_b64` to OpenBao with `-cas=0`, so OpenBao refuses to
   overwrite an existing key.
3. Reads it back from OpenBao and pipes it into
   `ssh sasha@fuzzy sudo -n offsite-ctl init`. Writing first and reading back
   guarantees the disk is only ever initialised with a key OpenBao
   actually holds.
4. Stores the GELI metadata backup in OpenBao as `metadata_b64`.
5. Prints a reminder to copy `key_b64` into the password manager by hand.
   The script never prints the key itself.

Secret handling rules (apply to every script in this design):

- The key never touches disk, never sits in an environment variable, and
  never appears in process arguments.
- `set -eu`, and never `set -x`.

## 7. mimir (source host): nightly backup

`/usr/local/sbin/offsite-backup`, POSIX `sh`, `shellcheck -s sh` clean.
Root cron, daily at 00:30, clear of the 02:00 smartd test and the 03:01
periodic run. Every two weeks it may overlap a long scrub of Store; that only
slows it down.

Steps:

1. Take a lock with `lockf -t 0`. If a previous run (for example the multi-day
   seed) is still going, log at `info` and exit 0.
2. Preflight over SSH as `offsite@fuzzy`: is fuzzy reachable, and is the
   `offsite` pool imported (`zpool list -H offsite`)?
   - Unreachable: **fail loudly**, reason `fuzzy unreachable`.
   - Reachable but not imported: **fail loudly**, reason
     `fuzzy is LOCKED: run offsite-unlock`.
3. Replicate:

   ```
   syncoid --recursive --no-sync-snap --no-privilege-elevation \
           --sshkey /usr/local/etc/offsite-backup/id_ed25519 \
           Store offsite@fuzzy.starnix.net:offsite/Store
   ```

   The builder tunes the remaining flags: compression (mostly photos and
   video, so cheap or none), `--sendoptions` (for example `Lce`),
   `--recvoptions` for 5.2, the exclusion of non-`autosnap_` snapshots, and
   an optional `--target-bwlimit` exposed as a role variable (off by
   default). Never `--force-delete`. Never destroy anything on fuzzy.
4. On success, write the timestamp to `/var/db/offsite-backup/last_success`
   and log at `info`.

"Fail loudly" means all of these, on every failed night:

- **Discord webhook (primary).** `offsite-backup` posts a message to a
  Discord channel webhook (see 7.1).
- `logger -p daemon.err -t offsite-backup "<one-line reason>"`, which goes
  through mimir's existing syslog into Graylog, for the record and for
  searching.
- Non-zero exit with the reason on stderr, so cron also mails root.

Staleness (G7): `offsite-stale`, a separate root cron job on mimir (daily at
09:00), posts to the same Discord webhook when `last_success` is older than 72
hours or missing. It catches failures where `offsite-backup` never got to
report, such as cron not running or the script dying before its alert step.

### 7.1 Discord notifications

- One Discord channel webhook, created by sasha in Discord. Its URL is a
  secret (anyone with it can post to the channel). It lives in Ansible Vault
  as `offsite_backup_discord_webhook` and is deployed to
  `/usr/local/etc/offsite-backup/discord.curlrc` (root, `0400`) as a curl
  config file (`url = "..."`).
- Posting is done by one shared function, `notify()`, in a small sourced
  library used by both `offsite-backup` and `offsite-stale`:
  `curl -fsS --max-time 20 -K <curlrc> -H 'Content-Type: application/json'
  -d @-`, with the JSON body on stdin. The URL never appears in process
  arguments.
- The JSON is built with `jq -n --arg` (the role installs `jq`), so a reason
  string with quotes or newlines can't break the payload.
- Message content: a short title (`offsite backup FAILED` or
  `offsite backup STALE`), the one-line reason (for example
  `fuzzy is LOCKED: run offsite-unlock`), the host, the time, and the age of
  `last_success`.
- Recovery: after one or more failures, the first successful run posts a
  single `offsite backup recovered` message. Plain successful nights post
  nothing.
- If the Discord post itself fails (Discord down, webhook deleted), the
  failure is logged to syslog at `err` and the script's exit status still
  reflects the backup result. A broken webhook never masks or causes a
  backup failure.
- The webhook is called over the public internet (Discord isn't on Nebula).
  That's fine: only alert text goes out, never data or key material.

mimir holds: the `offsite` SSH private key
(`/usr/local/etc/offsite-backup/id_ed25519`, root `0400`), fuzzy's pinned
host key in a dedicated `known_hosts`, the Discord webhook curlrc, the
scripts, and their cron entries. It holds no OpenBao credential.

## 8. OpenBao

- KV v2 secret `secret/offsite/fuzzy/geli` (use whatever KV v2 mount already
  exists). Fields:
  - `key_b64`: base64 of 64 random bytes, the GELI key file.
  - `metadata_b64`: base64 of the GELI metadata backup.
- Access is sasha's own identity. No AppRole and no machine policy. If
  sasha's existing policy doesn't cover this path, add a policy granting
  `create` and `read` on `secret/data/offsite/fuzzy/geli` (KV v2 policies
  must use the `data/` path) and attach it to sasha's identity.
- Break-glass: `key_b64` is also stored by hand in sasha's password manager.

## 9. Operations

### 9.1 Seeding (on the home LAN)

1. Install FreeBSD on fuzzy, enroll it in Nebula, create the DNS record, and
   apply the role.
2. `offsite-unlock init`, then copy the key into the password manager.
3. Let the 00:30 cron start the seed, or run `offsite-backup` by hand. USB
   2.0 caps it at roughly 30-35 MB/s, so 5.15 TB takes about **2 days**.
   `lockf` keeps later nightly runs from colliding with it.
4. Confirm the dataset lists match, then move fuzzy to its offsite location.
   The power cut locks it, so run `offsite-unlock` once it's back online.
   Its Nebula address doesn't change, so nothing on mimir changes.

### 9.2 Steady state

Nightly incrementals over the internet. Whenever fuzzy reboots (power cut,
updates), backups stop and alert every night until sasha runs
`offsite-unlock`.

### 9.3 Gap limit

Incrementals start from fuzzy's newest snapshot, which must still exist
on mimir (10.2). mimir keeps 30 dailies of Store and Comet, so if fuzzy
stays locked or offline for more than 30 days, the next run refuses the
datasets written since. sasha recovers by hand with `zfs rollback -r` on
fuzzy to the newest snapshot mimir still has, a monthly for up to about
90 days. Past that, or past 7 days for the borg trees, which have no
monthlies, nothing is shared and a full re-send is needed, done by hand
after deciding what to do with the old copy. syncoid's
`--create-bookmark` would remove this limit, but it writes bookmarks on
mimir's datasets, so it stays **off** under the no-pool-changes rule.

### 9.4 Restore

- Partial: `offsite-unlock` (if locked), then from fuzzy
  `zfs send -R offsite/Store/<ds>@<snap>` back to mimir or a new NAS, as
  sasha via sudo or with `send` delegated to sasha.
- After losing mimir: bring fuzzy home, `offsite-unlock` from any Nebula
  host (or attach on fuzzy's console with the key from the password
  manager), and `zfs send -R` over the LAN.
- The role README carries this procedure, written for someone who no longer
  has mimir. The IaC repo has a git remote, so the scripts survive mimir.

### 9.5 fuzzy stolen

Moving fuzzy cuts its power, so it arrives locked, and nothing will hand it
the key. Revoke fuzzy's host in defined.net, remove its DNS record, and
delete its FreeIPA host entry (its keytab was on the stolen boot disk).
Rotating the key is optional, since it only opens the stolen drive.

## 10. Decisions

### Made by sasha

- Back up all of `Store`, recursively. Nothing else. (Superseded
  2026-12-20 by 10.1.)
- No changes to mimir's pools. Jobs and scripts on mimir are fine.
- Unlock is manual, run by sasha. Backups are automatic and fail loudly when
  fuzzy is locked.
- Key in OpenBao, with an offline copy in sasha's password manager.
- fuzzy is in the fleet `freebsd` group: FreeIPA-enrolled, with the fleet
  sudoers (passwordless sudo for `wheel`).
- Seed over the home LAN. Slow USB 2.0 seeding is accepted.
- Implementation as a new Ansible role in `/kronos/IaC`.
- Backup failures alert via a Discord webhook.

### 10.1 More pools (2026-12-20)

By sasha:

- Also back up `Comet`, `Backup` and `Vault`.
- fuzzy keeps 7 daily snapshots of the borg data in `Backup` and `Vault`,
  as mimir does. Borg rewrites its segment files, so each snapshot pins
  deleted data; long retention filled mimir's `Backup` pool in Oct 2026.
- Deploy to mimir only after the drive's first long SMART self-test
  passes, so the first copy of the new pools doesn't overlap it.
- Accepted limit: mimir keeps only 7 dailies of the borg trees, so if fuzzy
  misses 7 nights in a row, the last common snapshot is pruned on mimir and
  those jobs fail until their targets are destroyed and re-seeded (about
  2.3T). Store and Comet keep 3 monthlies on mimir, so they tolerate a
  much longer outage.

By the builder (review these):

- Sources run as an ordered list of jobs (`offsite_backup_jobs`), each with
  a target under `offsite/`, a mode and a retention schedule. Every job runs
  even if an earlier one failed; any failure fails the night and names the
  failed sources.
- `Backup` is sent non-recursively: its children (TrueNAS-era `.system`,
  an empty `letsencrypt`) have no snapshots. Snapshotting them would change
  mimir, which the anti-goals forbid.
- `Vault`: only `Vault/borgwarehouse-jason` is sent, to
  `offsite/Vault/borgwarehouse-jason`. Vault's root is empty and
  unsnapshotted. `offsite-backup` creates the `offsite/Vault` parent with
  `zfs create -p -u` over the backup key, under the existing `create`
  delegation.
- `Vault/borgwarehouse-jason` is Jason's backup data. It now also sits on
  fuzzy, under the same GELI encryption as everything else.

### 10.2 Dailies only (2026-12-22)

The 2026-12-22 run failed for 7 Store datasets with `destination has been
modified since most recent snapshot`. Cause: each run ended on mimir's
00:00 hourly. mimir keeps hourlies for 24 hours, so by the next 00:30 run
that snapshot was gone from mimir and syncoid sent from the 23:59 daily
instead. ZFS accepts that only when the target was not written between
the two, so the datasets written in that minute were refused. The same
race made the first seed fail on 2026-12-20.

By sasha:

- Send only daily and monthly `autosnap_` snapshots, and keep no hourlies
  on fuzzy. fuzzy only ever got one useful hourly a night.
- One-time cleanup on fuzzy (done 2026-12-22 by hand, as root): `zfs
  rollback -r` of each dataset to its newest daily, after checking mimir
  still had all 57 of them. That destroyed one hourly per dataset.

Effect: a night's copy always starts from a daily, which mimir keeps 30
days (7 for the borg trees), so fuzzy can now miss up to 30 nights. See
9.3 for what happens past that.

### Made by the designer (review these)

- Names: pool `offsite`, GPT label `offsite0`, target `offsite/Store`,
  scripts `offsite-unlock`, `offsite-ctl`, `offsite-backup`,
  `offsite-prune`.
- mimir pushes as an unprivileged `offsite` user with `zfs allow`, with no
  root on fuzzy.
- sasha reaches fuzzy through the OpenBao SSH CA and uses `sudo -n` for
  `offsite-ctl`.
- The unlock script uses the `bao` CLI and sasha's own login, and mimir gets
  no AppRole.
- Retention on fuzzy: 30 dailies, 12 monthlies, no hourlies (10.2; 7
  dailies for the borg trees, see 10.1). Pruning runs
  from a cron on fuzzy, only while unlocked.
- Nightly run at 00:30. Staleness check daily at 09:00, alerting at 72
  hours.
- Discord also gets a single "recovered" message after a failure streak.
  Successful nights stay quiet. Graylog keeps the log record as well.
- Snapshots not made by sanoid are excluded from the send.
- Bookmarks off (9.3).

## 11. Success criteria

1. `offsite-unlock init` creates the encrypted pool. The key is in OpenBao,
   and a search of fuzzy's and mimir's filesystems for the key's base64 finds
   nothing.
2. After the seed, `zfs list -r -o name offsite/Store` on fuzzy matches
   `zfs list -r -o name Store` on mimir (prefix aside).
3. Rebooting fuzzy leaves the drive locked (`geli status` empty, no `offsite`
   pool). The next `offsite-backup` run exits non-zero with
   `fuzzy is LOCKED`, a Discord message with that reason arrives, an `err`
   line reaches Graylog, and nothing changes on either side. After
   `offsite-unlock`, the next run posts one `recovered` message.
4. `offsite-unlock` from sasha's workstation unlocks fuzzy, and the next
   nightly run succeeds without further action.
5. While the scripts run, `ps` on the workstation, mimir and fuzzy never
   shows the key or a token in any argument list.
6. mimir holds no OpenBao credential. The `offsite` user on fuzzy cannot run
   `geli` or `zpool import`/`export` (verified by trying).
7. Restore test: send `offsite/Store/Music@<snap>` back into a scratch
   dataset on mimir's empty `Vault` pool, compare file checksums with
   `Store/Music@<snap>`, then destroy the scratch dataset. (This touches
   `Vault` temporarily, and never `Store`.)
8. An artificially old `last_success` makes `offsite-stale` post to
   Discord. With the webhook URL deliberately broken, a failing backup still
   exits non-zero and logs both the backup error and the notify error.
   The webhook URL never shows up in `ps` output.
9. `shellcheck -s sh` passes on all scripts, and `ansible-lint` passes on the
   role.
10. Applying the role leaves mimir's datasets and their local properties
    unchanged (compare `zfs get -s local -r all Store` before and after).

## 12. Implementation shape (for the plan)

- New role `roles/offsite_backup` with `source` (mimir) and `target`
  (fuzzy) task files, chosen by group membership. The target side carries
  the minimal FreeBSD baseline from 5.1.
- New playbook `playbooks/offsite_backup.yml`.
- Inventory: new `offsite` group with fuzzy and its interpreter vars. mimir
  stays where it is.
- The SSH key pair for mimir to fuzzy is generated once, stored in Ansible
  Vault, and deployed by the role. The Discord webhook URL is stored in
  Ansible Vault the same way (sasha creates the webhook in Discord first).
- Role README: fuzzy install and Nebula enrollment, OpenBao path/policy
  setup, `init`, seeding, unlock after reboot, restore, theft response.

## 13. Left to the builder

- Exact syncoid flags, within the rules in section 7.
- How received mountpoints are neutralised, within the rules in 5.2.
- Discord message formatting (plain `content` vs an embed).
- Whether the OpenBao policy change is scripted or documented.
