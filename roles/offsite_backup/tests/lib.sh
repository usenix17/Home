# shellcheck shell=sh disable=SC2016
# Test helpers for roles/offsite_backup. Sourced by run.sh in a subshell
# per test; stubs in $T/bin shadow real commands via OFFSITE_PATH.

setup_t() {
  T=$(mktemp -d)
  mkdir -p "$T/bin"
  CALLS="$T/calls"
  : > "$CALLS"
  OFFSITE_PATH="$T/bin:$PATH"
  export T CALLS OFFSITE_PATH
}

# mkstub NAME BODY: stub that logs "NAME args" to $CALLS, then runs BODY.
mkstub() {
  cat > "$T/bin/$1" <<EOF
#!/bin/sh
printf '%s\n' "$1 \$*" >> "\$CALLS"
$2
EOF
  chmod +x "$T/bin/$1"
}

_fail() {
  printf 'FAIL: %s\n' "$1" >&2
  shift
  for line in "$@"; do
    printf '  %s\n' "$line" >&2
  done
  : >> "$T/.failed"
  return 1
}

assert_eq() {
  [ "$1" = "$2" ] || _fail "$3" "expected: $1" "actual:   $2"
}

assert_contains() {
  case "$1" in
    *"$2"*) return 0 ;;
  esac
  _fail "$3" "missing: $2" "in:      $1"
}

assert_not_contains() {
  case "$1" in
    *"$2"*) _fail "$3" "unexpected: $2" "in:         $1" ;;
  esac
  return 0
}

assert_file() {
  [ -e "$1" ] || _fail "$2" "no such file: $1"
}

assert_no_file() {
  [ ! -e "$1" ] || _fail "$2" "file exists: $1"
}

# mimir_env: conf, state dir and common stubs for the mimir-side scripts.
# Stubs: curl saves its JSON body to $T/post (fails if $T/discord_down),
# lockf exits 75 if $T/busy, stat maps BSD `-f %m` to GNU `-c %Y`.
mimir_env() {
  mkdir -p "$T/state"
  printf 'url = "https://discord.com/api/webhooks/x/y"\n' > "$T/curlrc"
  cat > "$T/conf" <<CONF
OB_JOBS='Store offsite/Store recursive'
OB_TARGET_HOST=fuzzy.starnix.net
OB_TARGET_USER=offsite
OB_TARGET_POOL=offsite
OB_SSH_KEY=$T/id_ed25519
OB_KNOWN_HOSTS=$T/known_hosts
OB_CURLRC=$T/curlrc
OB_STATE_DIR=$T/state
OB_LOCKFILE=$T/lock
OB_STALE_HOURS=72
OB_STALE_RUNNING_HOURS=168
OB_BWLIMIT=
CONF
  OB_CONF="$T/conf"
  OB_LIB="$ROLE/files/offsite-lib.sh"
  export OB_CONF OB_LIB
  mkstub logger ':'
  mkstub hostname 'echo mimir'
  mkstub curl 'cat > "$T/post"; [ ! -e "$T/discord_down" ] || exit 22'
  mkstub lockf '[ ! -e "$T/busy" ] || exit 75; shift 4; exec "$@"'
  mkstub stat '/usr/bin/stat -c %Y "$3" 2>/dev/null || exec /usr/bin/stat -f %m "$3"'
}

# set_jobs LINES: replace OB_JOBS (later assignment wins when sourced).
set_jobs() {
  printf "OB_JOBS='%s'\n" "$1" >> "$T/conf"
}

# Portable helpers (GNU and BSD userlands).
sed_i() {
  sed "$1" "$2" > "$2.tmp" && mv "$2.tmp" "$2"
}

touch_days_ago() {
  _ts=$(date -v-"$1"d +%Y%m%d%H%M 2>/dev/null \
    || date -d "$1 days ago" +%Y%m%d%H%M)
  touch -t "$_ts" "$2"
}
