# shellcheck shell=sh disable=SC2016
# Tests for files/offsite-backup. ssh and syncoid exit with the code in
# $T/ssh_rc / $T/syncoid_rc (default 0); `zfs create` over ssh exits
# with $T/create_rc. Both stubs read stdin, as the real ones may.

mimir_env
BACKUP="$ROLE/files/offsite-backup"
mkstub ssh 'read -r _ || true
case "$*" in *"zfs create"*) exit "$(cat "$T/create_rc" 2>/dev/null || echo 0)" ;; esac
exit "$(cat "$T/ssh_rc" 2>/dev/null || echo 0)"'
# syncoid fails (exit 2) when its args contain the text in $T/syncoid_fail.
mkstub syncoid 'read -r _ || true
echo "syncoid chatter"
if [ -e "$T/syncoid_fail" ]; then
  case "$*" in *"$(cat "$T/syncoid_fail")"*) exit 2 ;; esac
fi
exit "$(cat "$T/syncoid_rc" 2>/dev/null || echo 0)"'

THREE_JOBS='Store offsite/Store recursive
Comet offsite/Comet recursive
Backup offsite/Backup single'

test_success_records_and_stays_quiet() {
  "$BACKUP"
  assert_eq 0 $? "exit"
  assert_file "$T/state/last_success" "recorded"
  assert_no_file "$T/post" "no discord"
  assert_contains "$(cat "$CALLS")" \
    "logger -p daemon.info -t offsite-backup replication succeeded" "logged"
}

test_preflight_ssh_options() {
  "$BACKUP"
  assert_contains "$(grep '^ssh ' "$CALLS")" "ssh -i $T/id_ed25519 -o IdentitiesOnly=yes -o UserKnownHostsFile=$T/known_hosts -o StrictHostKeyChecking=yes -o BatchMode=yes -o ConnectTimeout=30 offsite@fuzzy.starnix.net zpool list -H -o name offsite" \
    "preflight command"
}

test_locked_fails_loudly() {
  echo 1 > "$T/ssh_rc"
  "$BACKUP" 2> "$T/err"
  assert_eq 3 $? "exit"
  assert_contains "$(cat "$T/post")" "fuzzy is LOCKED: run offsite-unlock" \
    "discord"
  assert_contains "$(cat "$CALLS")" "logger -p daemon.err" "syslog"
  assert_contains "$(cat "$T/err")" "fuzzy is LOCKED" "stderr for cron mail"
  assert_not_contains "$(cat "$CALLS")" "syncoid" "no syncoid"
  assert_file "$T/state/failing" "streak marked"
  assert_no_file "$T/state/last_success" "no success"
}

test_unreachable_fails_loudly() {
  echo 255 > "$T/ssh_rc"
  "$BACKUP" 2> /dev/null
  assert_eq 2 $? "exit"
  assert_contains "$(cat "$T/post")" "fuzzy unreachable" "discord"
}

test_syncoid_failure() {
  echo 2 > "$T/syncoid_rc"
  "$BACKUP" 2> /dev/null
  assert_eq 4 $? "exit"
  assert_contains "$(cat "$T/post")" "replication failed for Store (exit 2)" \
    "discord"
  assert_no_file "$T/state/last_success" "no success"
}

test_syncoid_exact_args() {
  "$BACKUP"
  l=$(grep '^syncoid ' "$CALLS")
  for f in --recursive --no-sync-snap --no-privilege-elevation --no-rollback \
    '--include-snaps=^autosnap_.*_(daily|monthly)$ ' \
    --compress=none --sendoptions=Lce \
    "--recvoptions=u " "--sshkey=$T/id_ed25519" \
    "--sshoption=IdentitiesOnly=yes" \
    "--sshoption=UserKnownHostsFile=$T/known_hosts" \
    "--sshoption=StrictHostKeyChecking=yes" \
    "Store offsite@fuzzy.starnix.net:offsite/Store"; do
    assert_contains "$l" "$f" "has $f"
  done
  # Hourlies age off mimir before the next night's run.
  assert_not_contains "$l" "--include-snaps=^autosnap_ " "no hourlies"
  assert_not_contains "$l" "force-delete" "never force-delete"
  assert_not_contains "$l" "bookmark" "never bookmarks"
  assert_not_contains "$l" "mountpoint" "no -x mountpoint (needs extra delegation)"
  assert_not_contains "$l" "bwlimit" "no bwlimit by default"
}

test_bwlimit_when_set() {
  sed_i 's/^OB_BWLIMIT=.*/OB_BWLIMIT=20m/' "$T/conf"
  "$BACKUP"
  assert_contains "$(grep '^syncoid ' "$CALLS")" "--target-bwlimit=20m" \
    "bwlimit passed"
}

test_syncoid_output_kept_off_stdout() {
  "$BACKUP" > "$T/out"
  assert_eq "" "$(cat "$T/out")" "quiet stdout, so cron mails only failures"
  assert_contains "$(cat "$T/state/last_run.log")" "syncoid chatter" "logged"
}

test_recovered_posts_once() {
  touch "$T/state/failing"
  "$BACKUP"
  assert_contains "$(cat "$T/post")" "recovered" "posted"
  assert_no_file "$T/state/failing" "cleared"
}

test_busy_lock_skips_quietly() {
  touch "$T/busy"
  "$BACKUP"
  assert_eq 0 $? "exit 0"
  assert_not_contains "$(cat "$CALLS")" "syncoid" "no syncoid"
  assert_no_file "$T/post" "quiet"
  assert_contains "$(cat "$CALLS")" "previous run still active" "logged info"
}

test_discord_down_keeps_backup_status() {
  echo 1 > "$T/ssh_rc"
  touch "$T/discord_down"
  "$BACKUP" 2> /dev/null
  assert_eq 3 $? "still 3"
  assert_contains "$(cat "$CALLS")" "discord notify failed" \
    "notify failure logged"
}

test_runs_every_job_in_order() {
  set_jobs "$THREE_JOBS"
  "$BACKUP"
  assert_eq 0 $? "exit"
  l=$(grep '^syncoid ' "$CALLS")
  assert_eq 3 "$(printf '%s\n' "$l" | wc -l | tr -d ' ')" "one syncoid per job"
  assert_contains "$(printf '%s\n' "$l" | sed -n 1p)" \
    "--recursive" "Store recursive"
  assert_contains "$(printf '%s\n' "$l" | sed -n 1p)" \
    "Store offsite@fuzzy.starnix.net:offsite/Store" "Store first"
  assert_contains "$(printf '%s\n' "$l" | sed -n 2p)" \
    "Comet offsite@fuzzy.starnix.net:offsite/Comet" "Comet second"
  assert_contains "$(printf '%s\n' "$l" | sed -n 3p)" \
    "Backup offsite@fuzzy.starnix.net:offsite/Backup" "Backup third"
  assert_not_contains "$(printf '%s\n' "$l" | sed -n 3p)" "--recursive" \
    "single job is not recursive"
  assert_file "$T/state/last_success" "recorded"
}

test_failed_job_does_not_stop_the_rest() {
  set_jobs "$THREE_JOBS"
  echo "Comet " > "$T/syncoid_fail"
  "$BACKUP" 2> /dev/null
  assert_eq 4 $? "exit"
  assert_contains "$(cat "$CALLS")" \
    "Backup offsite@fuzzy.starnix.net:offsite/Backup" "later job still ran"
  assert_contains "$(cat "$T/post")" "Comet (exit 2)" "names the failed job"
  assert_not_contains "$(cat "$T/post")" "Store (exit" "only the failed job"
  assert_no_file "$T/state/last_success" "no success"
  assert_file "$T/state/failing" "streak marked"
}

test_creates_missing_parent_below_pool() {
  set_jobs 'Store offsite/Store recursive
Vault/borgwarehouse-jason offsite/Vault/borgwarehouse-jason recursive'
  "$BACKUP"
  assert_eq 0 $? "exit"
  c=$(grep '^ssh .*zfs create' "$CALLS")
  assert_contains "$c" "ssh -i $T/id_ed25519 -o IdentitiesOnly=yes -o UserKnownHostsFile=$T/known_hosts -o StrictHostKeyChecking=yes -o BatchMode=yes -o ConnectTimeout=30 offsite@fuzzy.starnix.net zfs create -p -u offsite/Vault" \
    "parent created with the backup key"
  assert_eq 1 "$(printf '%s\n' "$c" | wc -l | tr -d ' ')" \
    "no create for a job directly under the pool"
}

test_parent_create_failure_skips_only_that_job() {
  set_jobs 'Vault/borgwarehouse-jason offsite/Vault/borgwarehouse-jason recursive
Store offsite/Store recursive'
  echo 1 > "$T/create_rc"
  "$BACKUP" 2> /dev/null
  assert_eq 4 $? "exit"
  assert_not_contains "$(cat "$CALLS")" "syncoid --recursive --no-sync-snap --no-privilege-elevation --no-rollback --include-snaps=^autosnap_.*_(daily|monthly)$ --compress=none --sendoptions=Lce --recvoptions=u --sshkey=$T/id_ed25519 --sshoption=IdentitiesOnly=yes --sshoption=UserKnownHostsFile=$T/known_hosts --sshoption=StrictHostKeyChecking=yes Vault" \
    "no syncoid for the skipped job"
  assert_contains "$(cat "$CALLS")" \
    "Store offsite@fuzzy.starnix.net:offsite/Store" "other job ran"
  assert_contains "$(cat "$T/post")" \
    "Vault/borgwarehouse-jason (cannot create offsite/Vault)" "reason posted"
}

test_bad_job_mode_is_a_config_error() {
  set_jobs 'Store offsite/Store sideways'
  "$BACKUP" 2> "$T/err"
  assert_eq 1 $? "exit"
  assert_contains "$(cat "$T/err")" "bad OB_JOBS line" "explained"
  assert_not_contains "$(cat "$CALLS")" "ssh " "no preflight"
  assert_not_contains "$(cat "$CALLS")" "syncoid" "no syncoid"
}

test_job_missing_target_is_a_config_error() {
  set_jobs 'Store'
  "$BACKUP" 2> /dev/null
  assert_eq 1 $? "exit"
  assert_not_contains "$(cat "$CALLS")" "syncoid" "no syncoid"
}

test_log_has_a_section_per_job() {
  set_jobs "$THREE_JOBS"
  "$BACKUP"
  log=$(cat "$T/state/last_run.log")
  assert_contains "$log" "=== Store -> offsite/Store" "Store section"
  assert_contains "$log" "=== Backup -> offsite/Backup" "Backup section"
}
