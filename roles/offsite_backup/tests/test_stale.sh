# shellcheck shell=sh
# Tests for files/offsite-stale.

mimir_env
STALE="$ROLE/files/offsite-stale"

test_stale_alerts_when_never() {
  "$STALE"
  assert_eq 0 $? "exit"
  assert_contains "$(cat "$T/post")" "STALE" "alert"
  assert_contains "$(cat "$T/post")" "never" "reason"
}

test_stale_alerts_after_72h() {
  echo $(( $(date +%s) - 73 * 3600 )) > "$T/state/last_success"
  "$STALE"
  assert_contains "$(cat "$T/post")" "73h ago" "alert"
}

test_stale_quiet_when_recent() {
  date +%s > "$T/state/last_success"
  "$STALE"
  assert_no_file "$T/post" "no alert"
}

test_stale_quiet_at_exactly_72h() {
  echo $(( $(date +%s) - 72 * 3600 )) > "$T/state/last_success"
  "$STALE"
  assert_no_file "$T/post" "72h is not older than 72h"
}

test_stale_quiet_while_run_in_progress() {
  touch "$T/busy" "$T/lock"
  "$STALE"
  assert_no_file "$T/post" "quiet during seed"
}

test_stale_alerts_when_run_hung() {
  touch "$T/busy"
  touch_days_ago 8 "$T/lock"
  "$STALE"
  assert_contains "$(cat "$T/post")" "run in progress for more than 168h" \
    "hung"
}

test_stale_alerts_when_busy_and_last_success_old() {
  echo $(( $(date +%s) - 80 * 3600 )) > "$T/state/last_success"
  touch "$T/busy" "$T/lock"
  "$STALE"
  assert_contains "$(cat "$T/post")" "no successful backup for 80h" \
    "steady-state wedge still alerts after 72h"
}
