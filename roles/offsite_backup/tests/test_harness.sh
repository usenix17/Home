# shellcheck shell=sh
# Self-test for the harness itself.

test_stub_records_calls() {
  mkstub x ':'
  PATH="$OFFSITE_PATH" x a b
  assert_contains "$(cat "$CALLS")" "x a b" "stub logged its call"
}
