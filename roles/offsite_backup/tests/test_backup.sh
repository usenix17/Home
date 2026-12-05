# shellcheck shell=sh disable=SC2016
# Tests for files/offsite-backup. ssh and syncoid exit with the code in
# $T/ssh_rc / $T/syncoid_rc (default 0).

mimir_env
BACKUP="$ROLE/files/offsite-backup"
mkstub ssh 'exit "$(cat "$T/ssh_rc" 2>/dev/null || echo 0)"'
mkstub syncoid 'echo "syncoid chatter"; exit "$(cat "$T/syncoid_rc" 2>/dev/null || echo 0)"'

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
  assert_contains "$(cat "$T/post")" "syncoid failed (exit 2)" "discord"
  assert_no_file "$T/state/last_success" "no success"
}

test_syncoid_exact_args() {
  "$BACKUP"
  l=$(grep '^syncoid ' "$CALLS")
  for f in --recursive --no-sync-snap --no-privilege-elevation --no-rollback \
    "--include-snaps=^autosnap_" --compress=none --sendoptions=Lce \
    "--recvoptions=u " "--sshkey=$T/id_ed25519" \
    "--sshoption=IdentitiesOnly=yes" \
    "--sshoption=UserKnownHostsFile=$T/known_hosts" \
    "--sshoption=StrictHostKeyChecking=yes" \
    "Store offsite@fuzzy.starnix.net:offsite/Store"; do
    assert_contains "$l" "$f" "has $f"
  done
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
