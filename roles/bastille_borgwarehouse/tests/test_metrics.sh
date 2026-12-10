#!/bin/sh
# Unit test for files/bw-metrics.sh against tests/fixtures/repo.json.
# Usage: sh tests/test_metrics.sh (from the role directory or anywhere).
set -u
here=$(cd "$(dirname "$0")" && pwd)
script="$here/../files/bw-metrics.sh"
out=$(mktemp)
trap 'rm -f "$out" "$out".tmp' EXIT
fail=0

want() {
  if grep -qxF -- "$1" "$out"; then
    printf 'ok   %s\n' "$1"
  else
    printf 'FAIL missing: %s\n' "$1"
    fail=1
  fi
}

if ! sh "$script" "$here/fixtures/repo.json" "$out"; then
  echo "FAIL bw-metrics.sh exited non-zero"
  exit 1
fi

want 'borgwarehouse_repo_last_backup_timestamp_seconds{repo="06bc1298",alias="Jason"} 1791300909'
want 'borgwarehouse_repo_alert_window_seconds{repo="06bc1298",alias="Jason"} 604800'
want 'borgwarehouse_repo_storage_used_bytes{repo="06bc1298",alias="Jason"} 185097417728'
want 'borgwarehouse_repo_storage_quota_bytes{repo="06bc1298",alias="Jason"} 1000000000000'
# Never-used repo still reported (value 0); quotes in alias escaped.
want 'borgwarehouse_repo_last_backup_timestamp_seconds{repo="deadbeef",alias="new \"repo\""} 0'
want 'borgwarehouse_repos 2'
grep -q '^# TYPE borgwarehouse_repo_last_backup_timestamp_seconds gauge$' "$out" \
  || { echo "FAIL missing TYPE line"; fail=1; }
[ ! -e "$out.tmp" ] || { echo "FAIL temp file left behind"; fail=1; }

# Fresh install: no repo.json yet -> zero repos, not an error.
if sh "$script" "$here/fixtures/does-not-exist.json" "$out" \
    && grep -qxF 'borgwarehouse_repos 0' "$out"; then
  echo "ok   missing repo.json -> borgwarehouse_repos 0"
else
  echo "FAIL missing repo.json"; fail=1
fi

exit "$fail"
