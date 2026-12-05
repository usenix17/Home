# shellcheck shell=sh disable=SC2016
# Tests for files/offsite-ctl. Stubs keep state as marker files in $T:
# attached, imported, has_metadata, receiving.

KEY=$(head -c 64 /dev/urandom | base64 -w0)
CTL="$ROLE/files/offsite-ctl"

mkstub geli '
case "$1" in
  status) [ -e "$T/attached" ] ;;
  attach) cat > "$T/geli_stdin"; touch "$T/attached" ;;
  detach) rm -f "$T/attached" ;;
  dump) [ -e "$T/has_metadata" ] ;;
  init) cat > "$T/geli_init_stdin"; touch "$T/has_metadata" ;;
esac'
mkstub zpool '
case "$1" in
  list) [ -e "$T/imported" ] ;;
  import|create) touch "$T/imported" ;;
  export) rm -f "$T/imported" ;;
esac'
mkstub zfs ':'
mkstub pgrep '[ -e "$T/receiving" ]'
mkstub pkill 'rm -f "$T/receiving"'

test_unlock_attaches_and_imports() {
  printf '%s' "$KEY" | "$CTL" unlock
  assert_eq 0 $? "exit"
  assert_contains "$(cat "$CALLS")" "geli attach -p -k - gpt/offsite0" "attach"
  assert_contains "$(cat "$CALLS")" \
    "zpool import -N -o cachefile=none offsite" "import"
  assert_eq "$(printf '%s' "$KEY" | base64 -d | od -An -tx1)" \
    "$(od -An -tx1 < "$T/geli_stdin")" "raw key bytes to geli"
  assert_not_contains "$(cat "$CALLS")" "$KEY" "key never in args"
}

test_unlock_rejects_empty_key() {
  printf '' | "$CTL" unlock 2> "$T/err"
  assert_eq 2 $? "exit"
  assert_not_contains "$(cat "$CALLS")" "geli attach" "geli not called"
  assert_contains "$(cat "$T/err")" "empty key" "message"
}

test_unlock_rejects_bad_length() {
  printf 'abcd' | "$CTL" unlock 2> "$T/err"
  assert_eq 2 $? "exit"
  assert_not_contains "$(cat "$CALLS")" "geli attach" "geli not called"
  assert_contains "$(cat "$T/err")" "expected 88" "message"
}

test_unlock_rejects_non_base64() {
  printf '!%s' "${KEY#?}" | "$CTL" unlock 2> "$T/err"
  assert_eq 2 $? "exit"
  assert_not_contains "$(cat "$CALLS")" "geli attach" "geli not called"
}

test_unlock_idempotent_when_unlocked() {
  touch "$T/attached" "$T/imported"
  printf '%s' "$KEY" | "$CTL" unlock
  assert_eq 0 $? "exit"
  assert_not_contains "$(cat "$CALLS")" "geli attach" "no second attach"
  assert_not_contains "$(cat "$CALLS")" "zpool import" "no second import"
}

test_lock_exports_then_detaches() {
  touch "$T/attached" "$T/imported"
  "$CTL" lock
  assert_eq 0 $? "exit"
  assert_eq "zpool export offsite|geli detach gpt/offsite0.eli" \
    "$(grep -E '^(zpool export|geli detach)' "$CALLS" | paste -sd'|' -)" \
    "order"
}

test_lock_idempotent_when_locked() {
  "$CTL" lock
  assert_eq 0 $? "exit"
  assert_not_contains "$(cat "$CALLS")" "zpool export" "no export"
  assert_not_contains "$(cat "$CALLS")" "geli detach" "no detach"
}

test_lock_refuses_while_receiving() {
  touch "$T/attached" "$T/imported" "$T/receiving"
  "$CTL" lock 2> /dev/null
  assert_eq 5 $? "busy"
  assert_file "$T/imported" "still imported"
  "$CTL" lock -f
  assert_eq 0 $? "forced"
  assert_no_file "$T/imported" "exported after -f"
}

test_status_lines() {
  touch "$T/attached"
  assert_eq "geli=attached
pool=exported" "$("$CTL" status)" "status"
}

test_init_creates_pool_and_delegation() {
  printf '%s' "$KEY" | "$CTL" init
  assert_eq 0 $? "exit"
  c=$(cat "$CALLS")
  assert_contains "$c" \
    "geli init -P -K - -s 4096 -e AES-XTS -l 256 gpt/offsite0" "init"
  assert_contains "$c" "zpool create -o cachefile=none -O compression=lz4 -O atime=off -O mountpoint=none -O readonly=on -O volmode=none offsite gpt/offsite0.eli" "create"
  assert_contains "$c" \
    "zfs allow -u offsite create,mount,receive,hold,release offsite" "allow"
  assert_eq "$(printf '%s' "$KEY" | base64 -d | od -An -tx1)" \
    "$(od -An -tx1 < "$T/geli_init_stdin")" "raw key bytes to geli init"
  assert_not_contains "$c" "$KEY" "key never in args"
}

test_init_refuses_initialised_provider() {
  touch "$T/has_metadata"
  printf '%s' "$KEY" | "$CTL" init 2> /dev/null
  assert_eq 6 $? "refuse"
  assert_not_contains "$(cat "$CALLS")" "geli init" "no init"
}

test_metadata_prints_base64() {
  printf 'META' > "$T/meta"
  export OFFSITE_CTL_METADATA="$T/meta"
  assert_eq "$(printf META | base64 -w0)" "$("$CTL" metadata)" "metadata"
}

test_usage_on_unknown_subcommand() {
  "$CTL" bogus 2> /dev/null
  assert_eq 1 $? "usage exit"
}
