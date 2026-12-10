#!/bin/sh
# Prove the GNU shim gives BorgWarehouse's helper scripts the GNU
# behaviour they assume. Run on the jail host:
#   sh test_shim.sh [JAIL]
# shellcheck disable=SC2016  # commands expand inside the jail, not here
set -u
JAIL=${1:-borgjason}
SHIM=/usr/local/libexec/borgwarehouse/gnubin
fail=0

check() {
  name=$1
  shift
  if out=$(bastille cmd "$JAIL" env -u BLOCKSIZE PATH="$SHIM:/usr/bin:/bin:/usr/local/bin" \
      sh -c "$*" 2>&1); then
    printf 'ok   %s: %s\n' "$name" "$(printf '%s' "$out" | tail -1)"
  else
    printf 'FAIL %s: %s\n' "$name" "$(printf '%s' "$out" | tail -1)"
    fail=1
  fi
}

check "sed is GNU" 'sed --version | grep -q "GNU sed"'
check "stat -c %Y" 'stat -c %Y /etc/passwd | grep -Eq "^[0-9]+$"'
check "du in 1K blocks" 'f=$(mktemp) && dd if=/dev/random of="$f" bs=1m count=1 2>/dev/null &&
  sync && sleep 6 && s=$(du -s -L -- "$f" | cut -f1) && rm -f "$f" && [ "$s" -ge 1024 ] && [ "$s" -le 1100 ]'
check "sed -ri in place" 'f=$(mktemp) && echo aaa >"$f" && sed -ri "s/a+/b/" "$f" &&
  grep -qx b "$f" && rm -f "$f"'
# better-sqlite3 lives under pnpm's .pnpm store, not top-level node_modules.
check "better-sqlite3 loads" 'cd /home/borgwarehouse/app &&
  m=$(ls -d node_modules/.pnpm/better-sqlite3@*/node_modules/better-sqlite3) &&
  su -m borgwarehouse -c "node -e \"require(\\\"./$m\\\")(\\\":memory:\\\")\""'

exit "$fail"
