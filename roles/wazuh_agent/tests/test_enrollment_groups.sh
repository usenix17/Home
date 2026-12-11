#!/bin/sh
# Fixture test for tasks/enrollment.yml. Each fixture must end with exactly
# one <groups>default,freebsd</groups> inside <enrollment>, the rest of the
# file unchanged, and a second run must report no change.
set -u
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail=0
for fx in "$here"/fixtures/*.conf; do
  name=$(basename "$fx")
  cp "$fx" "$work/$name"
  run() {
    ANSIBLE_STDOUT_CALLBACK=default ANSIBLE_LOCALHOST_WARNING=false \
      ansible-playbook -i localhost, -c local "$here/enrollment_groups.yml" \
      -e "wazuh_agent_conf=$work/$name" 2>/dev/null
  }
  out1=$(run); r1=$?
  out2=$(run); r2=$?
  groups=$(sed -n '/<enrollment>/,/<\/enrollment>/p' "$work/$name" |
    grep -c '<groups>default,freebsd</groups>')
  total=$(grep -c '<groups>default,freebsd</groups>' "$work/$name")
  rest_ok=yes
  # Everything outside the enrollment block must match the fixture.
  strip() { sed '/<enrollment>/,/<\/enrollment>/d' "$1"; }
  [ "$(strip "$fx")" = "$(strip "$work/$name")" ] || rest_ok=no
  ch1=$(printf '%s\n' "$out1" | sed -n 's/.*changed=\([0-9]*\).*/\1/p')
  ch2=$(printf '%s\n' "$out2" | sed -n 's/.*changed=\([0-9]*\).*/\1/p')
  if [ "$r1" -eq 0 ] && [ "$r2" -eq 0 ] && [ "$groups" = 1 ] &&
     [ "$total" = 1 ] && [ "$rest_ok" = yes ] && [ "${ch1:-0}" -ge 1 ] &&
     [ "${ch2:-x}" = 0 ]; then
    echo "PASS $name"
  else
    echo "FAIL $name (rc=$r1/$r2 groups=$groups total=$total" \
      "rest=$rest_ok changed=$ch1/$ch2)"
    fail=1
  fi
done
exit $fail
