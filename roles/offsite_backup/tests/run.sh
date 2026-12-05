#!/bin/sh
# Run the offsite_backup script tests. Each test_* function runs in its
# own subshell with a fresh $T; a test fails if any assert_* failed.
# Usage: sh run.sh [test_file...]
set -u

TESTS_DIR=$(cd "$(dirname "$0")" && pwd)
ROLE=$(dirname "$TESTS_DIR")
export TESTS_DIR ROLE

if [ $# -eq 0 ]; then
  set -- "$TESTS_DIR"/test_*.sh
fi

total=0
failed=0
out=$(mktemp)
for file in "$@"; do
  fns=$(sed -n 's/^\(test_[a-z0-9_]*\)() *{.*/\1/p' "$file")
  for fn in $fns; do
    total=$((total + 1))
    if (
      # shellcheck disable=SC1091
      . "$TESTS_DIR/lib.sh"
      setup_t
      # shellcheck disable=SC1090
      . "$file"
      "$fn"
      st=0
      [ -e "$T/.failed" ] && st=1
      rm -rf "$T"
      exit "$st"
    ) > "$out" 2>&1; then
      printf 'ok %s\n' "$fn"
    else
      failed=$((failed + 1))
      printf 'FAIL %s\n' "$fn"
      sed 's/^/    /' "$out"
    fi
  done
done
rm -f "$out"

printf '%d tests, %d failed\n' "$total" "$failed"
[ "$failed" -eq 0 ]
