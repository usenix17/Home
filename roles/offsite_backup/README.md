# offsite_backup

Nightly ZFS replication of mimir's pools to **fuzzy**, an old Mac
Mini at another site with an 18 TB USB drive. The drive is GELI-encrypted.
Its key lives only in OpenBao (`secret/offsite/fuzzy/geli`) and in sasha's
password manager.

- **Unlocking is always manual.** sasha runs `offsite-unlock`. fuzzy then
  stays unlocked until it reboots or is locked again.
- **Backups are automatic.** mimir runs `offsite-backup` at 00:30. If fuzzy
  is locked or unreachable, it posts to Discord, logs an `err` to syslog
  (Graylog) and exits non-zero.
- `offsite-stale` (09:00) alerts if no backup has succeeded in 72 hours.
- mimir holds no OpenBao credential and has no root on fuzzy.

Design: `docs/superpowers/specs/2026-12-05-offsite-backup-design.md`.

| Script | Runs on | As | Purpose |
|---|---|---|---|
| `offsite-unlock` | sasha's workstation | sasha | `unlock`, `lock`, `status`, `init` |
| `offsite-ctl` | fuzzy | root via `sudo -n` | GELI attach/detach, pool import/export |
| `offsite-prune` | fuzzy | root cron 12:00 | sanoid retention while unlocked and idle |
| `offsite-backup` | mimir | root cron 00:30 | preflight, syncoid, Discord alerts |
| `offsite-stale` | mimir | root cron 09:00 | staleness alert |

Run the script tests with `sh roles/offsite_backup/tests/run.sh`.

### What is replicated

`offsite_backup_jobs` (role defaults) lists each dataset tree, in the
order `offsite-backup` sends them. Only sanoid's daily and monthly
`autosnap_` snapshots are sent, so a tree without them can't be added as
is. Hourlies are left out: mimir prunes them after 24 hours, so the
midnight hourly a run ends on would be gone by the next night's run, and
any dataset written in the minute before midnight would then be refused
with `destination has been modified since most recent snapshot`.

| Source on mimir | Target on fuzzy | Mode | Kept on fuzzy |
|---|---|---|---|
| `Store` | `offsite/Store` | recursive | 30 daily, 12 monthly |
| `Comet` | `offsite/Comet` | recursive | 30 daily, 12 monthly |
| `Backup` | `offsite/Backup` | single | 7 daily |
| `Vault/borgwarehouse-jason` | `offsite/Vault/borgwarehouse-jason` | recursive | 7 daily |

- `Backup` is sent without its children: they are TrueNAS-era `.system`
  datasets and an empty `letsencrypt`, none of them snapshotted.
- `Vault`'s root dataset is empty and unsnapshotted, so only
  `borgwarehouse-jason` is sent. `offsite-backup` creates the
  `offsite/Vault` parent itself.
- The borg repositories in `Backup` and `Vault` rewrite their segment
  files, so each snapshot pins deleted data. fuzzy keeps the same 7
  dailies as mimir; longer retention filled mimir's `Backup` pool in
  October 2026.
- **7-day limit for the borg trees.** mimir keeps only 7 dailies of
  `Backup` and `Vault`. If fuzzy misses 7 nights in a row (locked or
  unreachable), mimir prunes the last snapshot both sides share, and those
  two jobs fail every night after. Recover by destroying
  `offsite/Backup` and `offsite/Vault/borgwarehouse-jason` on fuzzy and
  letting the next run send them again in full (about 2.3T). The 72-hour
  stale alert leaves about 4 days to unlock fuzzy before that happens.
- **30-day limit for Store and Comet.** Each run starts from fuzzy's
  newest daily, and mimir keeps 30. If fuzzy misses more than 30 nights,
  find the newest snapshot of each refused dataset that mimir still has
  (a monthly) and run `sudo zfs rollback -r` to it on fuzzy. Check mimir
  has it first: the rollback destroys every newer snapshot on fuzzy.
- Each job runs even if an earlier one failed. One failure fails the
  night: Discord names the failed sources, and `last_run.log` has a
  `=== source -> target` section per job.

## 1. Bootstrap fuzzy (by hand, on the home LAN)

1. On the Mac Mini, while still in macOS (optional), run
   `sudo pmset autorestart 1` so it powers back on after an outage.
2. Install FreeBSD 15.1 on the internal disk with a ZFS root.
3. As root:
   ```sh
   pkg install -y python3 sudo
   pw useradd sasha -m -G wheel -s /bin/sh
   passwd sasha        # use the fleet become password (become_pass)
   install -d -o sasha -m 700 /home/sasha/.ssh
   # paste sasha's ~/.ssh/id_rsa.pub into /home/sasha/.ssh/authorized_keys
   ```
   Then apply the fleet `freebsd` role (fuzzy is in the `freebsd` group):
   it enrolls fuzzy in FreeIPA and installs passwordless sudo for
   `wheel`.
4. Enroll in Nebula with `dnclient`, the same way mimir runs it: the
   binary at `/root/dnclient` (root-owned, never in a user's home, since
   root runs it) and the `/usr/local/etc/rc.d/dnclient` script, which has
   no rcvar and so runs at every boot. Start it with
   `service dnclient start </dev/null >/dev/null 2>&1`: started from an
   SSH session with stdio attached, the process stays up but its
   tunnel stopped passing traffic once the session closed. Reboot once
   and check that `defined1` comes up. Then create a DNS record so
   `fuzzy.starnix.net` resolves to fuzzy's Nebula address.
5. Partition the 18 TB drive (FreeBSD shows it as 16T, counting in TiB).
   Check the device name with `camcontrol devlist` first.
   ```sh
   gpart create -s gpt da0
   gpart add -t freebsd-zfs -l offsite0 -a 1m da0
   ls /dev/gpt/offsite0
   ```

## 2. One-time secrets

1. The SSH key mimir uses to reach fuzzy (run on your workstation):
   ```sh
   ssh-keygen -t ed25519 -N '' -C offsite@mimir -f /tmp/offsite_key
   ```
   - Put the contents of `/tmp/offsite_key.pub` into
     `offsite_backup_ssh_public_key` in `inventory/group_vars/offsite.yml`.
   - Vault the private half into
     `inventory/host_vars/mimir.starnix.net.yml`:
     `ansible-vault encrypt_string --stdin-name vault_offsite_backup_ssh_private_key < /tmp/offsite_key`
   - Remove the temporary files:
     `shred -u /tmp/offsite_key /tmp/offsite_key.pub`.
2. Create a webhook in the Discord channel for alerts, then vault it the same
   way: `ansible-vault encrypt_string --stdin-name vault_offsite_backup_discord_webhook`.
3. OpenBao: your own identity needs this policy (attach it if your
   existing policy doesn't cover the path):
   ```hcl
   path "secret/data/offsite/fuzzy/geli" {
     capabilities = ["create", "read", "update"]
   }
   ```

## 3. Apply

```sh
ansible-playbook playbooks/offsite_backup.yml
ansible-playbook playbooks/syslog.yaml --limit fuzzy.starnix.net
ansible-playbook playbooks/smartd.yml --limit fuzzy.starnix.net
```

The last one monitors both of fuzzy's disks with smartd and posts
problems to Discord. A long self-test of the backup drive takes about
37 hours, so fuzzy runs one a month (`inventory/group_vars/offsite.yml`)
instead of mimir's one a week. The tests work while the drive is locked.

The role turns on pf with inbound limited to SSH and ping over Nebula,
so after the first apply fuzzy is reachable only as `fuzzy.starnix.net`
(its Nebula address), never by its LAN IP. Enabling pf drops SSH
sessions that were already open, Ansible's persistent connection
included: if the first run hangs, remove `~/.ansible/cp/*` and run it
again.

DNS is fixed too: `resolv.conf` points at local_unbound, resolvconf is
off, so a foreign LAN's DHCP cannot change it. unbound sends
`starnix.net` to the home DNS servers (reachable over the Nebula route
once offsite) and resolves everything else from the roots. dnclient
finds its lighthouse as `lighthouse1.starnix.net`, so that zone uses
`forward-first`: while the home servers are unreachable, unbound falls
back to the public zone, and Nebula can come up on any network. The
lighthouse is also pinned in `/etc/hosts` (`offsite_backup_lighthouses`)
so Nebula comes up even where outside DNS is blocked; update that list
if the lighthouse's public IP changes.

FreeIPA logins are limited to `freebsd_sssd_allow_users` in
`inventory/group_vars/offsite.yml`. Apply that by hand with a play that
renders only `roles/freebsd/templates/sssd.conf.j2`: the full fleet
role re-fetches the host keytab, which rotates fuzzy's keys.

Ansible manages fuzzy as `sasha` with an OpenBao SSH certificate
(`inventory/group_vars/offsite.yml`), so run `bao` to get a fresh
certificate first. The role refuses to run as anyone else, because it
deletes the fleet bootstrap account `cloud`: its shared password hash
would otherwise sit on fuzzy's unencrypted boot disk. It also:

- accepts a certificate only for users listed in
  `offsite_backup_cert_users`, and only one naming that same user;
- refuses root logins and SSH agent, TCP and tunnel forwarding;
- keeps the Bluetooth driver from loading (`devmatch_blocklist`);
- turns on IOMMU DMA translation (`offsite_backup_iommu`) so a device
  on Thunderbolt cannot read memory, GELI keys included. If a boot
  ever hangs, press Esc at the loader menu, `set hw.iommu.dma=0`, then
  `boot`;
- runs `offsite-updates` every Sunday at 06:00: `pkg upgrade -y`
  (packages and base), then a Discord report of what changed, any
  `pkg audit` findings and whether a new kernel waits for a reboot. It
  never reboots, because a reboot locks the drive;
- powers fuzzy back on by itself after a power cut
  (`offsite_backup_autopower`). A Mac stays off after power loss by
  default; `offsite-autopower` clears the chipset bit (AFTERG3_EN) now
  and again at every boot. It refuses any chipset but the Macmini7,1's.
  The drive still comes back locked, so `offsite-unlock` is needed as
  after any reboot, but mimir's next run alerts "LOCKED" instead of
  "unreachable" and fuzzy is reachable to unlock remotely.

To do when fuzzy moves offsite: block outbound traffic from fuzzy to
the friend's LAN (RFC1918) except its gateway, so a compromised fuzzy
cannot probe their devices. Not done at home, where it would cut
mimir's direct Nebula path and push backups through the relay.

## 4. Initialise the drive and seed

1. Run `bao login`, then `roles/offsite_backup/files/offsite-unlock init`.
   This generates the key, stores it in OpenBao (refusing to overwrite an
   existing one), initialises GELI, and creates the `offsite` pool with
   `zfs allow` for the `offsite` user. It also stores the GELI metadata
   backup in OpenBao.
   If `init` stops after storing the key (for example `gpt/offsite0` was
   missing), rerunning it is refused because a key already exists. Fix the
   cause, then finish by hand with the stored key:
   ```sh
   bao kv get -mount=secret -field=key_b64 offsite/fuzzy/geli \
     | ssh sasha@fuzzy.starnix.net sudo -n /usr/local/sbin/offsite-ctl init
   ssh sasha@fuzzy.starnix.net sudo -n /usr/local/sbin/offsite-ctl metadata \
     | bao kv patch -method=rw -mount=secret offsite/fuzzy/geli metadata_b64=-
   ```
   If a half-finished `geli init` left metadata on the partition,
   `offsite-ctl init` refuses (exit 6). Clear it on fuzzy with
   `sudo geli clear gpt/offsite0` first. Only do that on a drive that
   holds no backup yet.
2. **Copy the key into your password manager now:**
   `bao kv get -mount=secret -field=key_b64 offsite/fuzzy/geli`.
3. Start the seed on mimir in tmux with `sudo /usr/local/sbin/offsite-backup`,
   or wait for 00:30. The Dec 2026 seed averaged 50-95 MB/s over USB 3,
   or 3 to 6 hours a terabyte. If a run fails partway, run it again and
   it continues from the newest daily both sides share.
   Nightly runs that start in the meantime exit quietly, and the stale
   check stays quiet for up to 7 days while a run is in progress.
4. When it finishes, compare the dataset lists for each job, e.g.
   `zfs list -r -o name Store` on mimir and
   `zfs list -r -o name offsite/Store` on fuzzy.
5. Move fuzzy to its offsite location. The move cuts its power, so it comes
   back locked: run `offsite-unlock` once it's back on Nebula. Nothing on
   mimir changes.

## 5. After any fuzzy reboot or power cut

Discord gets `offsite backup FAILED ... fuzzy is LOCKED: run offsite-unlock`
every night until you do this:

```sh
bao login
roles/offsite_backup/files/offsite-unlock unlock   # unlock + status
roles/offsite_backup/files/offsite-unlock status
```

The next nightly run catches up and posts `offsite backup recovered`.

## 6. Restore

**Partial** (one dataset, mimir still alive). Unlock fuzzy, then on fuzzy:

```sh
sudo zfs list -t snapshot -r offsite/Store/Music | tail
sudo zfs send -R offsite/Store/Music@<snap> \
  | ssh sasha@mimir.starnix.net sudo zfs receive -u Vault/restore/Music
```

**Full** (mimir lost). Bring fuzzy home and plug it into the LAN of the new
NAS.

1. Unlock with `offsite-unlock` from any Nebula host. Without OpenBao, use
   fuzzy's console instead: `sudo /usr/local/sbin/offsite-ctl unlock`, then
   paste the key from the password manager, press Enter, then Ctrl-D. Don't
   put the key on a command line, because it would land in shell history.
2. On the new NAS, create a pool. Then from fuzzy:
   `sudo zfs send -R offsite/Store@<latest> | ssh <new-nas> sudo zfs receive -u <pool>/Store`.
   Repeat for each target in the table above (without `-R` for
   `offsite/Backup`, which has no children). Create `<pool>/Vault` before
   receiving `borgwarehouse-jason` into it.

The OpenBao entry also holds `metadata_b64`, the GELI metadata backup. If
the drive's GELI metadata is ever damaged, decode it to a file and run
`geli restore <file> gpt/offsite0`.

This repo (with its git remote) carries the scripts, so a restore does not
need mimir.

## 7. fuzzy stolen

Moving fuzzy cuts its power, so it arrives locked, and nothing will ever
hand it the key. Revoke fuzzy's host in defined.net, delete its DNS
record, and remove its FreeIPA host entry (`ipa host-del fuzzy.starnix.net`),
since its keytab was on the stolen boot disk. Rotating the key is optional, since it only opens the stolen drive.

## 8. Gap limit

Incrementals need a snapshot that exists on both sides. mimir keeps 3
monthly snapshots, so if fuzzy stays locked or offline for more than about
90 days, the next run fails with a syncoid error (see
`/var/db/offsite-backup/last_run.log` on mimir), and a full re-send is
needed. Decide what to do with the old copy on fuzzy before you re-send;
nothing automatic destroys it. syncoid bookmarks would lift this limit, but
they would write to mimir's pools, so they are deliberately off.
