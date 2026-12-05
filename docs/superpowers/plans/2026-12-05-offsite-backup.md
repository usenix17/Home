# Offsite Backup (mimir to fuzzy) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Nightly ZFS replication of mimir's `Store` pool to a GELI-encrypted
pool on fuzzy, unlocked only by sasha by hand, with Discord alerts when a
backup fails or goes stale.

**Architecture:** Five small POSIX `sh` scripts. Two run on fuzzy
(`offsite-ctl` for root lock/unlock/init, `offsite-prune` for retention),
two on mimir (`offsite-backup` nightly, `offsite-stale` daily) sharing
`offsite-lib.sh`, and one on sasha's workstation (`offsite-unlock`, which
pipes the key from OpenBao into `offsite-ctl`). One Ansible role,
`offsite_backup`, with `target` (fuzzy) and `source` (mimir) sides, deploys
everything. The scripts are unit-tested on Linux with PATH stubs for `geli`,
`zpool`, `ssh`, `syncoid`, `curl`, `bao`, etc.

**Tech Stack:** FreeBSD 15.1, OpenZFS, GELI, sanoid/syncoid 2.3.0, OpenBao
CLI (`bao`), curl, jq, Ansible (`community.general`), Discord webhooks,
Nebula (defined.net).

**Spec:** `docs/superpowers/specs/2026-12-05-offsite-backup-design.md`
(approved 2026-12-05). Read it first. This plan only adds the decisions the
spec leaves open.

## Global Constraints

- All scripts: POSIX `sh`, `#!/bin/sh`, `set -eu`, never `set -x`, clean
  under `shellcheck -s sh`. They must run under FreeBSD `/bin/sh` and under
  `bash --posix` (the Linux test runner).
- The GELI key never touches disk, never sits in an exported environment
  variable, and never appears in any process's arguments. Moving it through
  pipes, or a non-exported shell variable passed to the `printf` builtin, is
  fine.
- The Discord webhook URL never appears in process arguments (it goes to
  curl via `-K <curlrc>`).
- Each script sets `PATH="${OFFSITE_PATH:-/sbin:/bin:/usr/sbin:/usr/bin:/usr/local/sbin:/usr/local/bin}"`
  as its first statement after `set -eu`. Tests set `OFFSITE_PATH` so stubs
  win. `sudo`'s env_reset strips it in production.
- No change to mimir's pools or datasets. No `--force-delete`, no
  `--create-bookmark`, no `zfs destroy` in any script.
- Names: pool `offsite`, provider `gpt/offsite0`, target dataset
  `offsite/Store`, backup user `offsite`, operator `sasha`, mimir Nebula IP
  `100.69.0.48`, host `fuzzy.starnix.net`, OpenBao KV mount `secret`, path
  `offsite/fuzzy/geli`, fields `key_b64`, `metadata_b64`.
- GELI: `geli init -P -K - -s 4096 -e AES-XTS -l 256 gpt/offsite0`. Key = 64
  random bytes, base64 = exactly 88 characters.
- Schedules: `offsite-backup` 00:30 daily, `offsite-stale` 09:00 daily (both
  on mimir), `offsite-prune` 12:00 daily (on fuzzy). Stale threshold 72 h.
- fuzzy retention: hourly 24, daily 30, monthly 12, yearly 0,
  `autosnap = no`, `autoprune = yes`.
- **Plan decision (deviates from the spec's doas wording):** fuzzy uses
  `sudo` rather than `doas`, to match the fleet and let Ansible `become`.
  `sasha` gets `NOPASSWD` only for `/usr/local/sbin/offsite-ctl`. Everything
  else needs `become_pass`.
- Commits: Conventional Commits, subject at most 50 chars, body at most 72
  per line, imperative mood, no AI attribution, no Co-Authored-By. No
  em-dashes or en-dashes anywhere (use `--`).
- Work in `/kronos/IaC/.worktrees/offsite-backup` on branch
  `docs/offsite-backup`. Rebase on `main` before opening the PR.
- Installing anything on sasha's workstation (shellcheck, ansible-lint)
  needs sasha's explicit OK first.

## Review Focus

1. **Empty or garbage key reaching `offsite-ctl`** (bao not logged in, wrong
   path, truncated paste) must be rejected before `geli` is called, with a
   clear message. Pinned by `test_unlock_rejects_empty_key` and
   `test_unlock_rejects_bad_length` (Task 1).
2. **A failure reason containing quotes, backslashes or newlines** must
   still produce valid Discord JSON. Pinned by
   `test_notify_escapes_reason` (Task 3).
3. **Discord down or webhook deleted** must not change the backup's exit
   status, and the notify failure must be logged. Pinned by
   `test_discord_down_keeps_backup_status` (Task 4).
4. **The nightly cron firing while the multi-day seed is still running**
   must exit 0 quietly without touching syncoid. Pinned by
   `test_busy_lock_skips_quietly` (Task 4).
5. **The stale check during the seed** (no `last_success` yet, run in
   progress) must not page sasha every morning, yet must alert once a run
   has been going for more than 7 days. Pinned by
   `test_stale_quiet_while_run_in_progress` and
   `test_stale_alerts_when_run_hung` (Task 3).

---

## File Structure

All paths are relative to the worktree root.

| Path | Responsibility |
|---|---|
| `roles/offsite_backup/files/offsite-ctl` | fuzzy, root: `unlock`, `lock`, `status`, `init`, `metadata` |
| `roles/offsite_backup/files/offsite-prune` | fuzzy, root cron: sanoid prune when unlocked and idle |
| `roles/offsite_backup/files/offsite-lib.sh` | mimir: `ob_log`, `ob_notify`, `ob_age_hours`, config loading |
| `roles/offsite_backup/files/offsite-backup` | mimir, root cron: preflight, syncoid, state, alerts |
| `roles/offsite_backup/files/offsite-stale` | mimir, root cron: staleness alert |
| `roles/offsite_backup/files/offsite-unlock` | sasha's workstation: `unlock`, `lock`, `status`, `init` |
| `roles/offsite_backup/templates/offsite-backup.conf.j2` | mimir config (sh vars) |
| `roles/offsite_backup/templates/discord.curlrc.j2` | mimir webhook as curl config |
| `roles/offsite_backup/templates/sanoid.conf.j2` | fuzzy retention |
| `roles/offsite_backup/templates/sudoers-offsite.j2` | fuzzy sudo rules |
| `roles/offsite_backup/{defaults,handlers}/main.yml` | role vars, `restart-sshd` |
| `roles/offsite_backup/tasks/{main,target,source}.yml` | dispatch and each side |
| `roles/offsite_backup/README.md` | runbook |
| `roles/offsite_backup/tests/run.sh`, `tests/lib.sh` | POSIX test runner and helpers |
| `roles/offsite_backup/tests/test_{ctl,prune,lib,stale,backup,unlock}.sh` | tests |
| `playbooks/offsite_backup.yml` | play 1 `offsite` (target), play 2 `storage` (source) |
| `inventory/inventory.yml` | new `offsite` group |
| `inventory/group_vars/offsite.yml` | interpreter vars, public key, become pass |
| `inventory/host_vars/mimir.starnix.net.yml` | `!vault` private key and webhook |

### Test harness interface (Task 1 builds it, every later task uses it)

`tests/lib.sh` provides:

- `setup_t`: makes `T=$(mktemp -d)` and `$T/bin`, then exports
  `OFFSITE_PATH="$T/bin:$PATH"` and `CALLS="$T/calls"`.
- `mkstub NAME BODY`: writes executable `$T/bin/NAME`, which appends
  `NAME <args>` as one line to `$CALLS`, then runs `BODY` (sh code; may read
  stdin, use `$@`, `exit N`).
- `assert_eq EXP ACT MSG`, `assert_contains HAY NEEDLE MSG`,
  `assert_not_contains HAY NEEDLE MSG`, `assert_file PATH MSG`,
  `assert_no_file PATH MSG`. On failure each prints `FAIL: MSG` plus
  details and returns 1.

`tests/run.sh [file...]` sources `lib.sh`, then for each `tests/test_*.sh`
(or the given files) and each function matching `^test_[a-z0-9_]*()` runs
`( . lib.sh; . file; setup_t; fn )` in a subshell. It prints `ok fn` or
`FAIL fn`, deletes `$T`, and exits 1 if any test failed. Run it as
`sh roles/offsite_backup/tests/run.sh` and as
`bash --posix roles/offsite_backup/tests/run.sh`.

Scripts under test are invoked by path: `"$ROLE/files/offsite-ctl"`, where
`ROLE` is the role directory, set by `run.sh`.

---

### Task 1: Test harness and `offsite-ctl`

**Files:**
- Create: `roles/offsite_backup/tests/run.sh`, `roles/offsite_backup/tests/lib.sh`
- Create: `roles/offsite_backup/files/offsite-ctl`
- Test: `roles/offsite_backup/tests/test_ctl.sh`

**Interfaces:**
- Produces: the harness above.
- Produces: `offsite-ctl {unlock|lock [-f]|status|init|metadata}`, run as
  root. Env overrides (tests only): `OFFSITE_CTL_PROVIDER` (default
  `gpt/offsite0`), `OFFSITE_CTL_POOL` (`offsite`), `OFFSITE_CTL_METADATA`
  (`/var/backups/gpt_offsite0.eli`), `OFFSITE_CTL_BACKUP_USER`
  (`offsite`).
- `status` prints exactly two lines, `geli=attached|detached` and
  `pool=imported|exported`, and exits 0. Attached means
  `geli status -s <provider>.eli` exits 0. Imported means
  `zpool list -H -o name <pool>` exits 0.
- Exit codes: 0 ok, 1 usage, 2 bad key, 3 geli failed, 4 zpool/zfs failed,
  5 busy (receive running), 6 already initialised.

- [ ] **Step 1: Get tooling OK.** Ask sasha before installing `shellcheck`
  (`sudo pacman -S shellcheck`). Do not proceed past Step 6 without it.

- [ ] **Step 2: Write `tests/lib.sh` and `tests/run.sh`** to the interface
  above. Add one self-test file `tests/test_harness.sh` with
  `test_stub_records_calls` (calls a stub with args `a b` and asserts
  `$CALLS` contains `x a b`).

- [ ] **Step 3: Run the harness self-test**

Run: `sh roles/offsite_backup/tests/run.sh roles/offsite_backup/tests/test_harness.sh`
Expected: `ok test_stub_records_calls`, exit 0.

- [ ] **Step 4: Write failing tests in `tests/test_ctl.sh`.** Stub
  `b64decode` as `base64 -d`, and stub `geli`, `zpool`, `zfs`, `pgrep`
  with behaviour driven by marker files in `$T` (for example `geli status`
  exits 0 only if `$T/attached` exists, `geli attach` creates it, and
  `geli attach` saves its stdin to `$T/geli_stdin`). `KEY` is
  `$(head -c 64 /dev/urandom | base64 -w0)`.

```sh
test_unlock_attaches_and_imports() {
  printf '%s' "$KEY" | "$ROLE/files/offsite-ctl" unlock; assert_eq 0 $? "exit"
  assert_contains "$(cat "$CALLS")" "geli attach -p -k - gpt/offsite0" "attach"
  assert_contains "$(cat "$CALLS")" "zpool import -N -o cachefile=none offsite" "import"
  assert_eq "$(printf '%s' "$KEY" | base64 -d | od -An -tx1)" "$(od -An -tx1 < "$T/geli_stdin")" "raw key bytes to geli"
  assert_not_contains "$(cat "$CALLS")" "$KEY" "key never in args"
}
test_unlock_rejects_empty_key() {
  printf '' | "$ROLE/files/offsite-ctl" unlock 2>"$T/err"; assert_eq 2 $? "exit"
  assert_not_contains "$(cat "$CALLS")" "geli attach" "geli not called"
  assert_contains "$(cat "$T/err")" "empty key" "message"
}
test_unlock_rejects_bad_length() {
  printf 'abcd' | "$ROLE/files/offsite-ctl" unlock 2>"$T/err"; assert_eq 2 $? "exit"
  assert_contains "$(cat "$T/err")" "expected 88" "message"
}
test_unlock_idempotent_when_unlocked() {   # attached + imported already
  touch "$T/attached" "$T/imported"
  printf '%s' "$KEY" | "$ROLE/files/offsite-ctl" unlock; assert_eq 0 $? "exit"
  assert_not_contains "$(cat "$CALLS")" "geli attach" "no second attach"
}
test_lock_exports_then_detaches() {
  touch "$T/attached" "$T/imported"
  "$ROLE/files/offsite-ctl" lock; assert_eq 0 $? "exit"
  assert_eq "zpool export offsite|geli detach gpt/offsite0.eli" \
    "$(grep -E '^(zpool export|geli detach)' "$CALLS" | paste -sd'|')" "order"
}
test_lock_refuses_while_receiving() {      # pgrep stub exits 0
  touch "$T/attached" "$T/imported" "$T/receiving"
  "$ROLE/files/offsite-ctl" lock 2>/dev/null; assert_eq 5 $? "busy"
  "$ROLE/files/offsite-ctl" lock -f; assert_eq 0 $? "forced"
}
test_status_lines() {
  touch "$T/attached"
  assert_eq "geli=attached
pool=exported" "$("$ROLE/files/offsite-ctl" status)" "status"
}
test_init_creates_pool_and_delegation() {
  printf '%s' "$KEY" | "$ROLE/files/offsite-ctl" init; assert_eq 0 $? "exit"
  c=$(cat "$CALLS")
  assert_contains "$c" "geli init -P -K - -s 4096 -e AES-XTS -l 256 gpt/offsite0" "init"
  assert_contains "$c" "zpool create -o cachefile=none -O compression=lz4 -O atime=off -O mountpoint=none -O readonly=on -O volmode=none offsite gpt/offsite0.eli" "create"
  assert_contains "$c" "zfs allow -u offsite create,mount,receive,hold,release offsite" "allow"
}
test_init_refuses_initialised_provider() { # geli dump stub exits 0
  touch "$T/has_metadata"
  printf '%s' "$KEY" | "$ROLE/files/offsite-ctl" init 2>/dev/null; assert_eq 6 $? "refuse"
  assert_not_contains "$(cat "$CALLS")" "geli init" "no init"
}
test_metadata_prints_base64() {            # b64encode stub = base64 -w0
  printf 'META' > "$T/meta"; export OFFSITE_CTL_METADATA="$T/meta"
  assert_eq "$(printf META | base64 -w0)" "$("$ROLE/files/offsite-ctl" metadata)" "metadata"
}
```

- [ ] **Step 5: Run and confirm failures**

Run: `sh roles/offsite_backup/tests/run.sh roles/offsite_backup/tests/test_ctl.sh`
Expected: every `test_*` FAILs (script missing).

- [ ] **Step 6: Implement `files/offsite-ctl`.** Read stdin into a
  non-exported variable (`key=$(cat)`) and reject it if empty (exit 2,
  "empty key") or not 88 base64 characters (exit 2, "expected 88"). Feed it
  with `printf '%s' "$key" | b64decode -r | geli attach -p -k - "$prov"`.
  `init` refuses with exit 6 if `geli dump "$prov"` succeeds, then runs
  init, attach, `zpool create` (exact flags as in the test) and
  `zfs allow`. The `-K -` and `-k -` feeds each get their own `printf`.
  The busy check is `pgrep -f 'zfs (receive|recv)'`. `metadata` is
  `b64encode -r "$meta"` with the header line stripped (FreeBSD `-r`
  emits raw base64).

- [ ] **Step 7: Run tests and shellcheck**

Run: `sh roles/offsite_backup/tests/run.sh && bash --posix roles/offsite_backup/tests/run.sh && shellcheck -s sh roles/offsite_backup/files/offsite-ctl roles/offsite_backup/tests/*.sh`
Expected: all `ok`, shellcheck prints nothing.

- [ ] **Step 8: Commit**

```bash
git add roles/offsite_backup/tests roles/offsite_backup/files/offsite-ctl
git commit -m "feat(offsite): add offsite-ctl lock/unlock helper"
```

---

### Task 2: `offsite-prune` and fuzzy sanoid config

**Files:**
- Create: `roles/offsite_backup/files/offsite-prune`, `roles/offsite_backup/templates/sanoid.conf.j2`
- Test: `roles/offsite_backup/tests/test_prune.sh`

**Interfaces:**
- Consumes: harness (Task 1).
- Produces: `offsite-prune` (no args, root cron). Env override for tests:
  `OFFSITE_PRUNE_POOL` (default `offsite`). It exits 0 in every quiet
  case and returns sanoid's exit code otherwise. It logs via
  `logger -t offsite-prune`.
- `sanoid.conf.j2` uses role vars `offsite_backup_target_dataset`,
  `offsite_backup_retention` (dict with keys `hourly`, `daily`,
  `monthly`, `yearly`).

- [ ] **Step 1: Write failing tests**

```sh
test_prune_skips_when_locked() {          # zpool list exits 1
  "$ROLE/files/offsite-prune"; assert_eq 0 $? "exit"
  assert_not_contains "$(cat "$CALLS")" "sanoid" "no sanoid"
}
test_prune_skips_while_receiving() {      # imported, pgrep exits 0
  touch "$T/imported" "$T/receiving"; "$ROLE/files/offsite-prune"; assert_eq 0 $? "exit"
  assert_not_contains "$(cat "$CALLS")" "sanoid" "no sanoid"
}
test_prune_runs_sanoid() {
  touch "$T/imported"; "$ROLE/files/offsite-prune"; assert_eq 0 $? "exit"
  assert_contains "$(cat "$CALLS")" "sanoid --prune-snapshots" "pruned"
}
```

- [ ] **Step 2: Run, expect FAIL.**
  `sh roles/offsite_backup/tests/run.sh roles/offsite_backup/tests/test_prune.sh`

- [ ] **Step 3: Implement `offsite-prune`**, plus `sanoid.conf.j2` with one
  `[{{ offsite_backup_target_dataset }}]` section (`use_template = offsite`,
  `recursive = yes`) and `[template_offsite]` holding the retention values,
  `autosnap = no`, `autoprune = yes`. Start it with
  `# {{ ansible_managed }}` as `roles/zfs/templates/sanoid.conf.j2` does.

- [ ] **Step 4: Run all tests and shellcheck (same command as Task 1 Step 7, adding the new file). Expected: all ok.**

- [ ] **Step 5: Commit** `feat(offsite): prune fuzzy snapshots when idle`

---

### Task 3: `offsite-lib.sh` and `offsite-stale` (mimir)

**Files:**
- Create: `roles/offsite_backup/files/offsite-lib.sh`, `roles/offsite_backup/files/offsite-stale`
- Create: `roles/offsite_backup/templates/offsite-backup.conf.j2`, `roles/offsite_backup/templates/discord.curlrc.j2`
- Test: `roles/offsite_backup/tests/test_lib.sh`, `roles/offsite_backup/tests/test_stale.sh`

**Interfaces:**
- Config file (sh, sourced). Path is `OB_CONF`, default
  `/usr/local/etc/offsite-backup/offsite-backup.conf`. Variables and
  production values: `OB_SOURCE=Store`, `OB_TARGET_HOST=fuzzy.starnix.net`,
  `OB_TARGET_USER=offsite`, `OB_TARGET_POOL=offsite`,
  `OB_TARGET_DATASET=offsite/Store`,
  `OB_SSH_KEY=/usr/local/etc/offsite-backup/id_ed25519`,
  `OB_KNOWN_HOSTS=/usr/local/etc/offsite-backup/known_hosts`,
  `OB_CURLRC=/usr/local/etc/offsite-backup/discord.curlrc`,
  `OB_STATE_DIR=/var/db/offsite-backup`,
  `OB_LOCKFILE=/var/run/offsite-backup.lock`, `OB_STALE_HOURS=72`,
  `OB_STALE_RUNNING_HOURS=168`, `OB_BWLIMIT=` (empty = no limit).
- Library path is `OB_LIB`, default
  `/usr/local/libexec/offsite-backup/offsite-lib.sh`. Both mimir scripts
  source `$OB_LIB`, then call `ob_load_conf`.
- Produces (in `offsite-lib.sh`):
  - `ob_load_conf`: sources `$OB_CONF`, fails (exit 1, message on stderr)
    if any `OB_*` above except `OB_BWLIMIT` is empty.
  - `ob_log LEVEL MSG`: `logger -p "daemon.$LEVEL" -t offsite-backup "$MSG"`.
    When LEVEL is `err`, it also prints MSG to stderr.
  - `ob_notify TITLE REASON`: posts
    `{"content": "**TITLE** on <hostname -s>: REASON (last success: <age>)"}`
    truncated to 1900 chars. The JSON is built with
    `jq -n --arg c "$text" '{content: ($c | .[0:1900])}'` and piped to
    `curl -fsS --max-time 20 -K "$OB_CURLRC" -H 'Content-Type: application/json' --data-binary @-`.
    If curl fails, it calls `ob_log err "discord notify failed"`. It always
    returns 0.
  - `ob_age_hours`: prints whole hours since the epoch in
    `$OB_STATE_DIR/last_success`, or `never`.
  - `ob_run_in_progress`: returns 0 if `lockf -s -t 0 "$OB_LOCKFILE" true`
    exits 75.
- `<age>` renders as `Nh ago` or `never`.
- `discord.curlrc.j2` holds exactly `url = "{{ offsite_backup_discord_webhook }}"`.
- `offsite-stale` (no args): alerts with `ob_notify "offsite backup STALE" ...`
  when the age is `never` or above `OB_STALE_HOURS`. If a run is in
  progress, it stays quiet unless the lock file's mtime is more than
  `OB_STALE_RUNNING_HOURS` old (then the reason is `run in progress for
  more than 168h`). Exit 0 always.

- [ ] **Step 1: Write failing tests.** In each test, write a conf into
  `$T/conf` with `OB_STATE_DIR=$T/state` and `OB_CURLRC=$T/curlrc`
  (content `url = "https://discord.com/api/webhooks/x/y"`). Export
  `OB_CONF` and `OB_LIB="$ROLE/files/offsite-lib.sh"`. Stub `logger`,
  `hostname` (prints `mimir`), `jq` (real jq passed through via
  `exec /usr/bin/jq "$@"`), `curl` (saves stdin to `$T/post`; exits 22 if
  `$T/discord_down` exists), and `lockf` (exits 75 if `$T/busy` exists).

```sh
test_notify_escapes_reason() {
  . "$OB_LIB"; ob_load_conf
  ob_notify "offsite backup FAILED" 'bad "quote" \ back
newline'
  assert_eq 'bad "quote" \ back' "$(jq -r .content "$T/post" | sed -n 's/.*mimir: //p' | head -1)" "round-trips"
}
test_notify_url_not_in_args() {
  . "$OB_LIB"; ob_load_conf; ob_notify T R
  assert_not_contains "$(cat "$CALLS")" "discord.com" "url hidden"
  assert_contains "$(cat "$CALLS")" "curl -fsS --max-time 20 -K $T/curlrc" "curlrc used"
}
test_notify_failure_logged_returns_0() {
  touch "$T/discord_down"; . "$OB_LIB"; ob_load_conf
  ob_notify T R; assert_eq 0 $? "returns 0"
  assert_contains "$(cat "$CALLS")" "logger -p daemon.err -t offsite-backup discord notify failed" "logged"
}
test_load_conf_rejects_missing_var() {
  sed -i '/^OB_TARGET_HOST=/d' "$T/conf"
  ( . "$OB_LIB"; ob_load_conf ) 2>/dev/null; assert_eq 1 $? "exit 1"
}
test_stale_alerts_when_never() {
  "$ROLE/files/offsite-stale"; assert_contains "$(cat "$T/post")" "STALE" "alert"
  assert_contains "$(cat "$T/post")" "never" "reason"
}
test_stale_alerts_after_72h() {
  echo $(( $(date +%s) - 73*3600 )) > "$T/state/last_success"
  "$ROLE/files/offsite-stale"; assert_contains "$(cat "$T/post")" "73h ago" "alert"
}
test_stale_quiet_when_recent() {
  date +%s > "$T/state/last_success"; "$ROLE/files/offsite-stale"
  assert_no_file "$T/post" "no alert"
}
test_stale_quiet_while_run_in_progress() {
  touch "$T/busy" "$T/lock"; "$ROLE/files/offsite-stale"; assert_no_file "$T/post" "quiet during seed"
}
test_stale_alerts_when_run_hung() {
  touch "$T/busy"; touch -d '8 days ago' "$T/lock"; "$ROLE/files/offsite-stale"
  assert_contains "$(cat "$T/post")" "run in progress for more than 168h" "hung"
}
```

(`OB_LOCKFILE=$T/lock` in the test conf. `touch -d` is GNU and only used
in tests.)

- [ ] **Step 2: Run, expect FAIL.**

- [ ] **Step 3: Implement `offsite-lib.sh`, `offsite-stale`, and both
  templates.** `offsite-backup.conf.j2` maps each `OB_*` to a role var
  named `offsite_backup_<lowercase suffix>` (for example
  `OB_TARGET_HOST={{ offsite_backup_target_host }}`). For the lock file's
  age, use `stat -f %m` on FreeBSD; the test stub environment provides a
  `stat` stub that maps `-f %m` to GNU `stat -c %Y`.

- [ ] **Step 4: Run all tests and shellcheck. Expected: all ok.**

- [ ] **Step 5: Commit** `feat(offsite): add Discord notify and stale check`

---

### Task 4: `offsite-backup` (mimir nightly)

**Files:**
- Create: `roles/offsite_backup/files/offsite-backup`
- Test: `roles/offsite_backup/tests/test_backup.sh`

**Interfaces:**
- Consumes: `ob_load_conf`, `ob_log`, `ob_notify`, `ob_age_hours` (Task 3)
  and the conf variables.
- Produces: `offsite-backup` (no args from cron). It re-executes itself
  under the lock as `lockf -s -t 0 "$OB_LOCKFILE" "$0" __locked`. If that
  returns 75, it calls `ob_log info "previous run still active"` and exits
  0. Exit codes: 0 success or busy, 1 config, 2 unreachable, 3 locked,
  4 syncoid failed.
- SSH options, used for both the preflight and syncoid:
  `-i $OB_SSH_KEY -o IdentitiesOnly=yes -o UserKnownHostsFile=$OB_KNOWN_HOSTS -o StrictHostKeyChecking=yes -o BatchMode=yes -o ConnectTimeout=30`.
- Preflight: `ssh <opts> $OB_TARGET_USER@$OB_TARGET_HOST zpool list -H -o name $OB_TARGET_POOL`.
  If ssh exits 255, the reason is `fuzzy unreachable` (exit 2). Any other
  non-zero exit gives `fuzzy is LOCKED: run offsite-unlock` (exit 3).
- syncoid command, exactly (the bwlimit flag only when `OB_BWLIMIT` is
  non-empty):

```
syncoid --recursive --no-sync-snap --no-privilege-elevation --no-rollback \
  --include-snaps='^autosnap_' --compress=none --sendoptions=Lce \
  --recvoptions='u x mountpoint' --sshkey=$OB_SSH_KEY \
  --sshoption=IdentitiesOnly=yes --sshoption=UserKnownHostsFile=$OB_KNOWN_HOSTS \
  --sshoption=StrictHostKeyChecking=yes [--target-bwlimit=$OB_BWLIMIT] \
  $OB_SOURCE $OB_TARGET_USER@$OB_TARGET_HOST:$OB_TARGET_DATASET
```

  A failure gives reason `syncoid failed (exit N)` and exit 4.
- On failure: `ob_log err REASON`, `ob_notify "offsite backup FAILED" REASON`,
  touch `$OB_STATE_DIR/failing`, then exit with the code.
- On success: write `date +%s` to `$OB_STATE_DIR/last_success`. If
  `failing` exists, call `ob_notify "offsite backup recovered" "replication
  succeeded"` and remove it. Then `ob_log info "replication succeeded"`.

- [ ] **Step 1: Write failing tests** (same conf and stubs as Task 3, plus
  `ssh`, which exits with `$(cat $T/ssh_rc)` (default 0), and `syncoid`,
  which exits with `$(cat $T/syncoid_rc)` (default 0). The `lockf` stub
  shifts past `-s -t 0 FILE` and `exec`s the rest unless `$T/busy`
  exists.)

```sh
test_success_records_and_stays_quiet() {
  "$ROLE/files/offsite-backup"; assert_eq 0 $? "exit"
  assert_file "$T/state/last_success" "recorded"; assert_no_file "$T/post" "no discord"
}
test_locked_fails_loudly() {
  echo 1 > "$T/ssh_rc"; "$ROLE/files/offsite-backup" 2>"$T/err"; assert_eq 3 $? "exit"
  assert_contains "$(cat "$T/post")" "fuzzy is LOCKED: run offsite-unlock" "discord"
  assert_contains "$(cat "$CALLS")" "logger -p daemon.err" "syslog"
  assert_not_contains "$(cat "$CALLS")" "syncoid" "no syncoid"
  assert_file "$T/state/failing" "streak marked"; assert_no_file "$T/state/last_success" "no success"
}
test_unreachable_fails_loudly() {
  echo 255 > "$T/ssh_rc"; "$ROLE/files/offsite-backup" 2>/dev/null; assert_eq 2 $? "exit"
  assert_contains "$(cat "$T/post")" "fuzzy unreachable" "discord"
}
test_syncoid_failure() {
  echo 2 > "$T/syncoid_rc"; "$ROLE/files/offsite-backup" 2>/dev/null; assert_eq 4 $? "exit"
  assert_contains "$(cat "$T/post")" "syncoid failed (exit 2)" "discord"
}
test_syncoid_exact_args() {
  "$ROLE/files/offsite-backup"; l=$(grep '^syncoid ' "$CALLS")
  for f in --recursive --no-sync-snap --no-privilege-elevation --no-rollback \
    "--include-snaps=^autosnap_" --compress=none --sendoptions=Lce \
    "Store offsite@fuzzy.starnix.net:offsite/Store"; do
    assert_contains "$l" "$f" "has $f"; done
  assert_not_contains "$l" "force-delete" "never force-delete"
  assert_not_contains "$l" "bwlimit" "no bwlimit by default"
}
test_recovered_posts_once() {
  touch "$T/state/failing"; "$ROLE/files/offsite-backup"
  assert_contains "$(cat "$T/post")" "recovered" "posted"; assert_no_file "$T/state/failing" "cleared"
}
test_busy_lock_skips_quietly() {
  touch "$T/busy"; "$ROLE/files/offsite-backup"; assert_eq 0 $? "exit 0"
  assert_not_contains "$(cat "$CALLS")" "syncoid" "no syncoid"; assert_no_file "$T/post" "quiet"
}
test_discord_down_keeps_backup_status() {
  echo 1 > "$T/ssh_rc"; touch "$T/discord_down"
  "$ROLE/files/offsite-backup" 2>/dev/null; assert_eq 3 $? "still 3"
  assert_contains "$(cat "$CALLS")" "discord notify failed" "notify failure logged"
}
```

- [ ] **Step 2: Run, expect FAIL.**
- [ ] **Step 3: Implement `offsite-backup`.** Build the syncoid argument
  list with `set --` so it is quoted correctly. Do not use `eval`.
- [ ] **Step 4: Run all tests and shellcheck. Expected: all ok.**
- [ ] **Step 5: Commit** `feat(offsite): add nightly offsite-backup job`

---

### Task 5: `offsite-unlock` (sasha's workstation)

**Files:**
- Create: `roles/offsite_backup/files/offsite-unlock`
- Test: `roles/offsite_backup/tests/test_unlock.sh`

**Interfaces:**
- Consumes: `offsite-ctl` subcommands and status format (Task 1).
- Produces: `offsite-unlock {unlock|lock|status|init}`. Env:
  `OFFSITE_HOST` (default `fuzzy.starnix.net`), `OFFSITE_USER` (`sasha`),
  `OFFSITE_KV_MOUNT` (`secret`), `OFFSITE_KV_PATH` (`offsite/fuzzy/geli`),
  `OFFSITE_CTL` (`/usr/local/sbin/offsite-ctl`). Every remote call is
  `ssh "$OFFSITE_USER@$OFFSITE_HOST" sudo -n "$OFFSITE_CTL" <sub>`.
- `unlock`: first runs `bao token lookup >/dev/null` (exit 2 with
  "run bao login first" if it fails), then
  `bao kv get -mount=$M -field=key_b64 $P | ssh ... unlock`, then `status`.
  It exits 3 with "fuzzy still locked" unless the status contains
  `pool=imported`, and 0 otherwise.
- `init`: `openssl rand 64 | openssl base64 -A | bao kv put -mount=$M -cas=0 $P key_b64=-`.
  If that fails, it exits 4 without calling ssh. Otherwise it runs
  `bao kv get ... | ssh ... init`, then
  `ssh ... metadata | bao kv patch -mount=$M $P metadata_b64=-`, then
  prints `Copy key_b64 into your password manager: bao kv get -mount=$M -field=key_b64 $P`.
  It never prints the key.

- [ ] **Step 1: Write failing tests.** The `bao` stub prints `$KEY` for
  `kv get`, saves stdin to `$T/put_stdin` for `kv put`, and exits 2 for
  `kv put` if `$T/exists` exists. The `ssh` stub saves stdin to
  `$T/ssh_stdin_<sub>` and prints `geli=attached\npool=imported` for
  `status`, unless `$T/locked` exists.

```sh
test_unlock_pipes_key_to_ctl() {
  "$ROLE/files/offsite-unlock" unlock; assert_eq 0 $? "exit"
  assert_eq "$KEY" "$(cat "$T/ssh_stdin_unlock")" "key piped"
  assert_contains "$(cat "$CALLS")" "ssh sasha@fuzzy.starnix.net sudo -n /usr/local/sbin/offsite-ctl unlock" "remote cmd"
  assert_not_contains "$(cat "$CALLS")" "$KEY" "key not in args"
}
test_unlock_requires_bao_login() {         # bao token lookup exits 2
  touch "$T/nologin"; "$ROLE/files/offsite-unlock" unlock 2>"$T/err"; assert_eq 2 $? "exit"
  assert_not_contains "$(cat "$CALLS")" "ssh" "no ssh"
}
test_unlock_reports_still_locked() {
  touch "$T/locked"; "$ROLE/files/offsite-unlock" unlock 2>/dev/null; assert_eq 3 $? "exit"
}
test_init_writes_cas0_then_inits() {
  out=$("$ROLE/files/offsite-unlock" init); assert_eq 0 $? "exit"
  assert_contains "$(cat "$CALLS")" "bao kv put -mount=secret -cas=0 offsite/fuzzy/geli key_b64=-" "cas=0"
  assert_eq 88 "$(tr -d '\n' < "$T/put_stdin" | wc -c | tr -d ' ')" "88-char key"
  assert_contains "$(cat "$CALLS")" "bao kv patch -mount=secret offsite/fuzzy/geli metadata_b64=-" "metadata"
  assert_not_contains "$out" "$(cat "$T/put_stdin")" "key never printed"
}
test_init_stops_if_key_exists() {
  touch "$T/exists"; "$ROLE/files/offsite-unlock" init 2>/dev/null; assert_eq 4 $? "exit"
  assert_not_contains "$(cat "$CALLS")" "offsite-ctl init" "no disk init"
}
```

- [ ] **Step 2: Run, expect FAIL.**
- [ ] **Step 3: Implement `offsite-unlock`.**
- [ ] **Step 4: Run all tests and shellcheck. Expected: all ok.**
- [ ] **Step 5: Commit** `feat(offsite): add manual offsite-unlock script`

---

### Task 6: Ansible role, target side (fuzzy), inventory, playbook

**Files:**
- Create: `roles/offsite_backup/defaults/main.yml`, `handlers/main.yml`, `tasks/main.yml`, `tasks/target.yml`, `templates/sudoers-offsite.j2`
- Create: `playbooks/offsite_backup.yml`, `inventory/group_vars/offsite.yml`
- Modify: `inventory/inventory.yml` (add the `offsite` group after `storage`)

**Interfaces:**
- Defaults (all `offsite_backup_`-prefixed): `side` (no default; set per
  play), `source_ip: "100.69.0.48"`, `target_host: "fuzzy.starnix.net"`,
  `target_user: "offsite"`, `target_pool: "offsite"`,
  `target_dataset: "offsite/Store"`, `source: "Store"`,
  `operator: "sasha"`, `retention: {hourly: 24, daily: 30, monthly: 12, yearly: 0}`,
  `ssh_key: /usr/local/etc/offsite-backup/id_ed25519`,
  `known_hosts: /usr/local/etc/offsite-backup/known_hosts`,
  `curlrc: /usr/local/etc/offsite-backup/discord.curlrc`,
  `state_dir: /var/db/offsite-backup`,
  `lockfile: /var/run/offsite-backup.lock`, `stale_hours: 72`,
  `stale_running_hours: 168`, `bwlimit: ""`,
  `discord_webhook: "{{ vault_offsite_backup_discord_webhook }}"`,
  `ssh_private_key: "{{ vault_offsite_backup_ssh_private_key }}"`,
  `ssh_public_key` (set in `group_vars/offsite.yml`).
- `tasks/main.yml` asserts `offsite_backup_side in ['source', 'target']`,
  then runs `include_tasks: "{{ offsite_backup_side }}.yml"`.
- `group_vars/offsite.yml`: `ansible_python_interpreter: /usr/local/bin/python3`,
  `ansible_shell_executable: /bin/sh`, `ansible_user: sasha`,
  `ansible_become_pass: "{{ become_pass }}"`, `offsite_backup_ssh_public_key: "<filled at bring-up>"`.
- Playbook: play 1 `hosts: offsite`, `become: true`, role vars
  `offsite_backup_side: target`. Play 2 `hosts: storage`, `become: true`,
  `offsite_backup_side: source`. Header comment in the style of
  `playbooks/smartd.yml`, naming the vault vars.

`tasks/target.yml` does, in order:
1. `community.general.pkgng`: `sanoid`, `mbuffer`, `sudo`, `python3`.
2. Users: `sasha` (groups `wheel`, password from
   `become_pass | password_hash('sha512')`, `update_password: on_create`)
   and `offsite` (shell `/bin/sh`, password `*`, home `/home/offsite`).
3. `~offsite/.ssh/authorized_keys` (0600, owner offsite) containing exactly
   `from="{{ offsite_backup_source_ip }}",restrict {{ offsite_backup_ssh_public_key }}`.
4. SSH CA: copy `{{ ssh_ca }}` to `/etc/ssh/trusted-CA.pem`. Set
   `TrustedUserCAKeys /etc/ssh/trusted-CA.pem`, `PasswordAuthentication no`
   and `KbdInteractiveAuthentication no`, each via `lineinfile` with
   `validate: /usr/sbin/sshd -T -f %s`. Notify `restart-sshd`. Copy the
   task shapes from `roles/freebsd/tasks/main.yml:220-245`.
5. `/usr/local/etc/sudoers.d/offsite` from `sudoers-offsite.j2`, with
   `validate: /usr/local/sbin/visudo -cf %s`. Content:
   `sasha ALL=(root) NOPASSWD: /usr/local/sbin/offsite-ctl` and
   `%wheel ALL=(ALL) ALL`.
6. Install `offsite-ctl` and `offsite-prune` into `/usr/local/sbin` (0755
   root:wheel), and `sanoid.conf.j2` to `/usr/local/etc/sanoid/sanoid.conf`.
7. Root cron `offsite-prune` at `0 12 * * *`.
8. `sysrc` (`community.general.sysrc`): `sshd_enable=YES`, `ntpd_enable=YES`,
   `ntpd_sync_on_start=YES`. Assert `geli_devices` is unset, so the drive
   is never attached at boot.

- [ ] **Step 1: Write the role files, inventory group and playbook as above.**
- [ ] **Step 2: Syntax check**

Run: `ansible-playbook playbooks/offsite_backup.yml --syntax-check`
Expected: `playbook: playbooks/offsite_backup.yml`, exit 0.

- [ ] **Step 3: Lint (if sasha OKed installing ansible-lint in Task 1)**

Run: `ansible-lint roles/offsite_backup playbooks/offsite_backup.yml`
Expected: no violations, or only ones the repo's existing roles also have.

- [ ] **Step 4: Commit** `feat(offsite): add target side of offsite role`

---

### Task 7: Ansible role, source side (mimir)

**Files:**
- Create: `roles/offsite_backup/tasks/source.yml`
- Create: `inventory/host_vars/mimir.starnix.net.yml`

**Interfaces:**
- Consumes: Task 3/4 scripts and templates, Task 6 defaults.
- `host_vars/mimir.starnix.net.yml` holds two inline `!vault` strings
  (made with `ansible-vault encrypt_string`, like
  `inventory/host_vars/beastyboi.starnix.net.yml`):
  `vault_offsite_backup_discord_webhook` and
  `vault_offsite_backup_ssh_private_key`. Until sasha supplies the real
  values, leave a commented placeholder block and **do not commit invented
  secrets**.

`tasks/source.yml` does, in order:
1. `pkgng`: `jq` (sanoid, curl and mbuffer are already present; list them
   anyway so a rebuilt mimir works).
2. Directories: `/usr/local/etc/offsite-backup` (0700 root),
   `/usr/local/libexec/offsite-backup` (0755), `{{ offsite_backup_state_dir }}` (0700).
3. Private key to `{{ offsite_backup_ssh_key }}` (0400, `no_log: true`).
4. `known_hosts`: `slurp` `/etc/ssh/ssh_host_ed25519_key.pub` with
   `delegate_to: "{{ offsite_backup_target_host }}"`, then write
   `{{ offsite_backup_target_host }} <type> <key>` to
   `{{ offsite_backup_known_hosts }}` (0644).
5. Templates `offsite-backup.conf.j2` (0600) and `discord.curlrc.j2` (0400,
   `no_log: true`).
6. Files: `offsite-lib.sh` to `/usr/local/libexec/offsite-backup/` (0644),
   `offsite-backup` and `offsite-stale` to `/usr/local/sbin/` (0755).
7. Root cron: `offsite-backup` at `30 0 * * *`, `offsite-stale` at
   `0 9 * * *`. Name the entries `offsite-backup` and `offsite-stale`.
8. No task on this side runs `zfs` or `zpool`. Say so in a comment at the
   top of `source.yml` so reviewers can hold the line (spec anti-goal: no
   changes to mimir's pools).

- [ ] **Step 1: Write `source.yml` and the placeholder host_vars.**
- [ ] **Step 2: Syntax check and lint** (same commands as Task 6). Expected: pass.
- [ ] **Step 3: Check mode against mimir** (read-only, does not need fuzzy)

Run: `ansible-playbook playbooks/offsite_backup.yml --limit mimir.starnix.net --check --diff -e offsite_backup_skip_known_hosts=true`
(Add a `when: not (offsite_backup_skip_known_hosts | default(false))`
to the slurp/known_hosts tasks for this.)
Expected: changes only under `/usr/local/etc/offsite-backup`,
`/usr/local/libexec/offsite-backup`, `/usr/local/sbin/offsite-*`,
`/var/db/offsite-backup`, root crontab, and the `jq` package.

- [ ] **Step 4: Commit** `feat(offsite): add source side of offsite role`

---

### Task 8: README runbook

**Files:**
- Create: `roles/offsite_backup/README.md`

Sections, each a numbered procedure with exact commands:
1. **Bootstrap fuzzy by hand:**
   - FreeBSD 15.1 install with ZFS root.
   - `pkg install python3 sudo`, plus a `sasha` user with
     `~/.ssh/authorized_keys` from sasha's `~/.ssh/id_rsa.pub`.
   - `dnclient` enrollment as on mimir.
   - DNS record `fuzzy.starnix.net` pointing to fuzzy's Nebula IP.
   - Optional `pmset autorestart 1` from macOS before wiping.
   - Partition the drive:
     `gpart create -s gpt da0 && gpart add -t freebsd-zfs -l offsite0 -a 1m da0`.
2. **One-time secrets:**
   - `ssh-keygen -t ed25519 -N '' -C offsite@mimir -f /tmp/offsite_key`.
     Put the public half in `group_vars/offsite.yml` and the private half
     via `ansible-vault encrypt_string` into `host_vars/mimir...`. Then
     `shred` the temp files.
   - Create the Discord webhook and store it with `encrypt_string`.
   - Add an OpenBao policy for sasha if needed:
     `path "secret/data/offsite/fuzzy/geli" { capabilities = ["create","read","update"] }`
     (create/update are needed for `-cas=0` put and `patch`).
3. **Apply:** `ansible-playbook playbooks/offsite_backup.yml`, then
   `ansible-playbook playbooks/syslog.yaml --limit fuzzy.starnix.net`.
4. **Init and seed:** `offsite-unlock init`, copy the key into the password
   manager, run `offsite-backup` on mimir (or wait for 00:30), and expect
   about 2 days.
5. **After any fuzzy reboot:** `bao login`, then `offsite-unlock`.
6. **Restore:** partial restore, and full restore without mimir (spec 9.4),
   including attaching by hand on fuzzy's console from the password-manager
   key: `printf '%s' '<key>' | b64decode -r | geli attach -p -k - gpt/offsite0`.
7. **fuzzy stolen:** spec 9.5.
8. **Gap limit:** spec 9.3.

- [ ] **Step 1: Write the README.** It must contain no em-dashes or
  en-dashes. Check with `grep -nP '[\x{2014}\x{2013}]' roles/offsite_backup/README.md`
  (expect no output).
- [ ] **Step 2: Commit** `docs(offsite): add offsite backup runbook`

---

### Task 9: Bring-up and acceptance (needs fuzzy hardware and sasha)

Run the spec's success criteria (section 11) live. Each step needs sasha
present. Record the results in a `## Review` section appended to this plan.

- [ ] **Step 1: Run the test suite on FreeBSD.** Copy
  `roles/offsite_backup` to mimir `/tmp`, then run `sh tests/run.sh` there
  under FreeBSD `/bin/sh`. Expected: all ok (`test_*` stubs that rely on
  GNU `touch -d` / `base64 -w0` may need `OFFSITE_TEST_GNU=0` guards. If
  any fail only for that reason, note it rather than patching
  production code).
- [ ] **Step 2: Bootstrap** fuzzy per README 1-3 on the home LAN.
- [ ] **Step 3: Verify the key goes in through stdin.** Before running
  `init` on the real drive, check on fuzzy with a throwaway md device:
  `mdconfig -a -s 64m`, then
  `head -c 64 /dev/random | geli init -P -K - md0`, and confirm
  `geli init` accepted `-K -`. Destroy the md afterwards.
- [ ] **Step 4: Init.** Run `offsite-unlock init`. Criterion 1: grep both
  hosts for the key's first 16 base64 chars (`grep -rF` over `/`,
  excluding `/dev` and `/proc`); expect nothing.
- [ ] **Step 5: Seed.** Run `offsite-backup` on mimir in `tmux`.
  Criterion 2: compare the dataset lists once it finishes.
- [ ] **Step 6: Criterion 3.** Reboot fuzzy. Expect it locked, the next
  `offsite-backup` to exit 3, a Discord message, and an `err` line in
  Graylog.
- [ ] **Step 7: Criterion 4.** Run `offsite-unlock`. The next run should
  succeed and post `recovered`.
- [ ] **Step 8: Criterion 5.** While steps 4-7 run, watch
  `ps -axww | grep -E 'geli|bao|curl'` and expect no key, token or
  webhook URL.
- [ ] **Step 9: Criterion 6.** As `offsite` on fuzzy, `geli status` and
  `zpool export offsite` must fail.
- [ ] **Step 10: Criterion 7 (restore test).**
  `zfs send offsite/Store/Music@<snap>` to `Vault/restoretest` on mimir.
  Compare `sha256` of 20 random files against `Store/Music@<snap>`, then
  `zfs destroy -r Vault/restoretest` (sasha confirms the destroy).
- [ ] **Step 11: Criterion 8.** Set `last_success` to 4 days ago and run
  `offsite-stale`; expect a Discord STALE message. Break the curlrc URL and
  confirm a forced failure still exits 3.
- [ ] **Step 12: Criterion 10.** Capture `zfs get -s local -r all Store`
  before Step 2 and after Step 7. `diff` must be empty.
- [ ] **Step 13: Move fuzzy offsite.** Run `offsite-unlock`, then confirm
  the next nightly succeeds over the internet.
- [ ] **Step 14: Open the PR.** Rebase on `main`, push, and open a PR. The
  body has no AI attribution.
