# shellcheck shell=sh
# offsite-lib.sh: shared helpers for offsite-backup and offsite-stale on
# mimir. Sourced, not executed. Config comes from $OB_CONF.
PATH="${OFFSITE_PATH:-/sbin:/bin:/usr/sbin:/usr/bin:/usr/local/sbin:/usr/local/bin}"

OB_CONF="${OB_CONF:-/usr/local/etc/offsite-backup/offsite-backup.conf}"

ob_load_conf() {
  # shellcheck disable=SC1090
  . "$OB_CONF"
  for _v in OB_SOURCE OB_TARGET_HOST OB_TARGET_USER OB_TARGET_POOL \
    OB_TARGET_DATASET OB_SSH_KEY OB_KNOWN_HOSTS OB_CURLRC OB_STATE_DIR \
    OB_LOCKFILE OB_STALE_HOURS OB_STALE_RUNNING_HOURS; do
    eval "_val=\${$_v:-}"
    if [ -z "$_val" ]; then
      printf 'offsite-backup: %s is not set in %s\n' "$_v" "$OB_CONF" >&2
      exit 1
    fi
  done
  OB_BWLIMIT="${OB_BWLIMIT:-}"
}

# ob_log LEVEL MSG: syslog (daemon facility); err also goes to stderr.
ob_log() {
  logger -p "daemon.$1" -t offsite-backup "$2"
  if [ "$1" = err ]; then
    printf 'offsite-backup: %s\n' "$2" >&2
  fi
}

# ob_age_hours: whole hours since the last successful backup, or "never".
ob_age_hours() {
  _last=$(cat "$OB_STATE_DIR/last_success" 2> /dev/null || true)
  case "$_last" in
    '' | *[!0-9]*) echo never ;;
    *) echo $(( ($(date +%s) - _last) / 3600 )) ;;
  esac
}

# ob_notify TITLE REASON: post to Discord. Never fails the caller.
ob_notify() {
  _age=$(ob_age_hours)
  [ "$_age" = never ] || _age="${_age}h ago"
  _text="**$1** on $(hostname -s): $2 (last success: $_age)"
  if ! jq -n --arg c "$_text" '{content: ($c | .[0:1900])}' \
    | curl -fsS --max-time 20 -K "$OB_CURLRC" \
      -H 'Content-Type: application/json' --data-binary @- \
      > /dev/null 2>&1; then
    ob_log err "discord notify failed"
  fi
  return 0
}

# ob_run_in_progress: true while offsite-backup holds its lock.
ob_run_in_progress() {
  _rc=0
  lockf -s -t 0 "$OB_LOCKFILE" true || _rc=$?
  [ "$_rc" -eq 75 ]
}
