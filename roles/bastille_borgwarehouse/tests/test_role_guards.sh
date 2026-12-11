#!/bin/sh
# Role guards that need no live change. Run from the repo root:
#   sh roles/bastille_borgwarehouse/tests/test_role_guards.sh
# The check-mode run uses dummy secrets and stops at the secrets assert.
set -u
ROLE=roles/bastille_borgwarehouse
fail=0

result() {
  if [ "$2" -eq 0 ]; then printf 'ok   %s\n' "$1"; else printf 'FAIL %s\n' "$1"; fail=1; fi
}

# An upgrade must stop the app before its files are replaced.
stop=$(grep -n 'name: "Stop BorgWarehouse before replacing the app"' "$ROLE/tasks/app.yml" | cut -d: -f1)
clear=$(grep -n 'name: "Clear the previous app files' "$ROLE/tasks/app.yml" | cut -d: -f1)
r=1; [ -n "$stop" ] && [ -n "$clear" ] && [ "$stop" -lt "$clear" ] && r=0
result "app is stopped before an upgrade replaces it" "$r"

# SSO-only without the OIDC secret would leave no way to log in.
d=$(mktemp -d)
cat > "$d/vars.yml" <<'VARS'
vault_bw_better_auth_secret: "dummy-dummy-dummy-dummy-dummy-dummy-00"
vault_bw_cronjob_key: "dummy-dummy-dummy-dummy-dummy-dummy-00"
vault_bw_setup_secret: "dummy-dummy-dummy-0"
vault_bw_smtp_password: "dummy"
vault_bw_oidc_client_secret: ""
VARS
out=$(ansible-playbook playbooks/borgwarehouse_jason.yml --check -e @"$d/vars.yml" 2>&1)
rm -rf "$d"
printf '%s' "$out" | grep -q 'Refuse to deploy without the run-time secrets'
r1=$?
printf '%s' "$out" | grep -Eq 'failed=[1-9]'
r2=$?
r=1; [ $r1 -eq 0 ] && [ $r2 -eq 0 ] && r=0
result "SSO-only deploy without the OIDC secret is refused" "$r"

exit "$fail"
