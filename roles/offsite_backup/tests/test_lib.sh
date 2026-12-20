# shellcheck shell=sh
# Tests for files/offsite-lib.sh (sourced library).

mimir_env

test_notify_escapes_reason() {
  # shellcheck disable=SC1090
  . "$OB_LIB"
  ob_load_conf
  ob_notify "offsite backup FAILED" 'bad "quote" \ back
newline'
  assert_eq 'bad "quote" \ back' \
    "$(jq -r .content "$T/post" | sed -n 's/.*mimir: //p' | head -1)" \
    "reason round-trips through JSON"
}

test_notify_format() {
  # shellcheck disable=SC1090
  . "$OB_LIB"
  ob_load_conf
  ob_notify "offsite backup FAILED" "fuzzy is LOCKED: run offsite-unlock"
  assert_eq "**offsite backup FAILED** on mimir: fuzzy is LOCKED: run offsite-unlock (last success: never)" \
    "$(jq -r .content "$T/post")" "message text"
}

test_notify_truncates_to_1900() {
  # shellcheck disable=SC1090
  . "$OB_LIB"
  ob_load_conf
  ob_notify T "$(head -c 3000 /dev/zero | tr '\0' x)"
  assert_eq 1900 "$(jq -r '.content | length' "$T/post")" "truncated"
}

test_notify_url_not_in_args() {
  # shellcheck disable=SC1090
  . "$OB_LIB"
  ob_load_conf
  ob_notify T R
  assert_not_contains "$(cat "$CALLS")" "discord.com" "url hidden"
  assert_contains "$(cat "$CALLS")" "curl -fsS --max-time 20 -K $T/curlrc" \
    "curlrc used"
}

test_notify_failure_logged_returns_0() {
  touch "$T/discord_down"
  # shellcheck disable=SC1090
  . "$OB_LIB"
  ob_load_conf
  ob_notify T R
  assert_eq 0 $? "returns 0"
  assert_contains "$(cat "$CALLS")" \
    "logger -p daemon.err -t offsite-backup discord notify failed" "logged"
}

test_age_hours() {
  # shellcheck disable=SC1090
  . "$OB_LIB"
  ob_load_conf
  assert_eq never "$(ob_age_hours)" "no file"
  echo $(( $(date +%s) - 5 * 3600 - 60 )) > "$T/state/last_success"
  assert_eq 5 "$(ob_age_hours)" "whole hours"
}

test_load_conf_rejects_missing_var() {
  sed_i '/^OB_TARGET_HOST=/d' "$T/conf"
  # shellcheck disable=SC1090
  ( . "$OB_LIB"; ob_load_conf ) 2> "$T/err"
  assert_eq 1 $? "exit 1"
  assert_contains "$(cat "$T/err")" "OB_TARGET_HOST" "names the var"
}

test_load_conf_requires_jobs() {
  sed_i '/^OB_JOBS=/d' "$T/conf"
  # shellcheck disable=SC1090
  ( . "$OB_LIB"; ob_load_conf ) 2> "$T/err"
  assert_eq 1 $? "exit"
  assert_contains "$(cat "$T/err")" "OB_JOBS is not set" "named"
}
