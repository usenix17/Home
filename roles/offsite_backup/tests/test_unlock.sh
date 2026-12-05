# shellcheck shell=sh disable=SC2016
# Tests for files/offsite-unlock. The bao stub serves the key from
# $T/kv_key; the ssh stub saves stdin per offsite-ctl subcommand.

KEY=$(head -c 64 /dev/urandom | base64 -w0)
printf '%s' "$KEY" > "$T/kv_key"
UNLOCK="$ROLE/files/offsite-unlock"

mkstub bao '
case "$1 $2" in
  "token lookup") [ ! -e "$T/nologin" ] || exit 2 ;;
  "kv get") cat "$T/kv_key" ;;
  "kv put")
    [ ! -e "$T/exists" ] || exit 2
    cat > "$T/put_stdin"; cp "$T/put_stdin" "$T/kv_key" ;;
  "kv patch") cat > "$T/patch_stdin" ;;
esac'
mkstub ssh '
for a in "$@"; do sub=$a; done
cat > "$T/ssh_stdin_$sub"
case "$sub" in
  status)
    if [ -e "$T/locked" ]; then printf "geli=detached\npool=exported\n"
    else printf "geli=attached\npool=imported\n"; fi ;;
  metadata) [ -e "$T/no_metadata" ] || echo TUVUQQ== ;;
esac'

test_unlock_pipes_key_to_ctl() {
  "$UNLOCK" unlock > /dev/null
  assert_eq 0 $? "exit"
  assert_eq "$KEY" "$(cat "$T/ssh_stdin_unlock")" "key piped"
  assert_contains "$(cat "$CALLS")" \
    "ssh sasha@fuzzy.starnix.net sudo -n /usr/local/sbin/offsite-ctl unlock" \
    "remote cmd"
  assert_contains "$(cat "$CALLS")" \
    "bao kv get -mount=secret -field=key_b64 offsite/fuzzy/geli" "kv path"
  assert_not_contains "$(cat "$CALLS")" "$KEY" "key not in args"
}

test_unlock_prints_status() {
  out=$("$UNLOCK" unlock)
  assert_contains "$out" "pool=imported" "status shown"
  assert_not_contains "$out" "$KEY" "key not printed"
}

test_unlock_requires_bao_login() {
  touch "$T/nologin"
  "$UNLOCK" unlock 2> "$T/err"
  assert_eq 2 $? "exit"
  assert_contains "$(cat "$T/err")" "bao login" "hint"
  assert_not_contains "$(cat "$CALLS")" "ssh" "no ssh"
}

test_unlock_reports_still_locked() {
  touch "$T/locked"
  "$UNLOCK" unlock > /dev/null 2> "$T/err"
  assert_eq 3 $? "exit"
  assert_contains "$(cat "$T/err")" "still locked" "message"
}

test_lock_and_status_pass_through() {
  "$UNLOCK" lock
  assert_eq 0 $? "lock exit"
  assert_contains "$(cat "$CALLS")" "offsite-ctl lock" "lock"
  assert_eq "geli=attached
pool=imported" "$("$UNLOCK" status)" "status"
}

test_init_writes_cas0_then_inits() {
  out=$("$UNLOCK" init)
  assert_eq 0 $? "exit"
  assert_contains "$(cat "$CALLS")" \
    "bao kv put -mount=secret -cas=0 offsite/fuzzy/geli key_b64=-" "cas=0"
  assert_eq 88 "$(tr -d '\n' < "$T/put_stdin" | wc -c | tr -d ' ')" \
    "88-char key"
  assert_eq "$(cat "$T/put_stdin")" "$(cat "$T/ssh_stdin_init")" \
    "disk initialised with the stored key"
  assert_contains "$(cat "$CALLS")" \
    "bao kv patch -method=rw -mount=secret offsite/fuzzy/geli metadata_b64=-" "metadata (rw: no patch capability needed)"
  assert_eq "TUVUQQ==" "$(cat "$T/patch_stdin")" "metadata stored"
  assert_not_contains "$out" "$(cat "$T/put_stdin")" "key never printed"
  assert_contains "$out" "password manager" "reminder"
}

test_init_stops_if_key_exists() {
  touch "$T/exists"
  "$UNLOCK" init > /dev/null 2>&1
  assert_eq 4 $? "exit"
  assert_not_contains "$(cat "$CALLS")" "offsite-ctl init" "no disk init"
}

test_usage_on_unknown_subcommand() {
  "$UNLOCK" bogus 2> /dev/null
  assert_eq 1 $? "usage exit"
}

test_init_fails_when_metadata_empty() {
  touch "$T/no_metadata"
  "$UNLOCK" init > "$T/out" 2> "$T/err"
  assert_eq 5 $? "exit"
  assert_contains "$(cat "$T/err")" "metadata" "message"
  assert_no_file "$T/patch_stdin" "nothing stored"
  assert_not_contains "$(cat "$T/out")" "initialised" "no success claim"
}
