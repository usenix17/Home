# shellcheck shell=sh disable=SC2016
# Tests for files/offsite-prune.

PRUNE="$ROLE/files/offsite-prune"

mkstub zpool '[ -e "$T/imported" ]'
mkstub pgrep '[ -e "$T/receiving" ]'
mkstub sanoid 'exit "$(cat "$T/sanoid_rc" 2>/dev/null || echo 0)"'
mkstub logger ':'

test_prune_skips_when_locked() {
  "$PRUNE"
  assert_eq 0 $? "exit"
  assert_not_contains "$(cat "$CALLS")" "sanoid" "no sanoid"
}

test_prune_skips_while_receiving() {
  touch "$T/imported" "$T/receiving"
  "$PRUNE"
  assert_eq 0 $? "exit"
  assert_not_contains "$(cat "$CALLS")" "sanoid" "no sanoid"
}

test_prune_runs_sanoid() {
  touch "$T/imported"
  "$PRUNE"
  assert_eq 0 $? "exit"
  assert_contains "$(cat "$CALLS")" "sanoid --prune-snapshots" "pruned"
}

test_prune_returns_sanoid_failure() {
  touch "$T/imported"
  echo 3 > "$T/sanoid_rc"
  "$PRUNE"
  assert_eq 3 $? "sanoid exit code passed through"
  assert_contains "$(cat "$CALLS")" "logger -p daemon.err -t offsite-prune" "logged"
}
