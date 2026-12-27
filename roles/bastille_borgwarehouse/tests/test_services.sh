#!/bin/sh
# Check the running BorgWarehouse jail from the operator's workstation.
# Usage: sh test_services.sh [JAIL_IP] [HOST] [JAIL]
set -u
IP=${1:-192.168.1.152}
HOST=${2:-mimir.starnix.net}
JAIL=${3:-borgjason}
SSHO="-o IdentitiesOnly=yes -o CertificateFile=$HOME/.ssh/id_ed25519-cert.pub -i $HOME/.ssh/id_ed25519"
fail=0

result() {
  if [ "$2" -eq 0 ]; then printf 'ok   %s\n' "$1"; else printf 'FAIL %s\n' "$1"; fail=1; fi
}

code=$(curl -s -o /dev/null -m 10 -w '%{http_code}' "http://$IP:3000/")
case $code in 200|307|308) r=0 ;; *) r=1 ;; esac
result "web UI answers on :3000 ($code)" "$r"

# Password sign-in is off (SSO only). The flag only closes the email
# route; better-auth's username route ignores it, so no password may exist.
code=$(curl -s -o /dev/null -m 10 -w '%{http_code}' -H 'Content-Type: application/json' \
  -H "Origin: https://jason-borg.starnix.net" \
  --data '{"email":"nobody@example.invalid","password":"not-a-real-password-123"}' \
  "http://$IP:3000/api/auth/sign-in/email")
r=1; [ "$code" = 400 ] && r=0
result "email/password sign-in disabled ($code)" "$r"

# A password-only attempt must be refused before any password prompt.
out=$(ssh -o BatchMode=yes -o PubkeyAuthentication=no -o ConnectTimeout=5 \
  -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
  "borgwarehouse@$IP" true 2>&1)
printf '%s' "$out" | grep -q 'Permission denied (publickey)'
result "sshd offers publickey only" $?

# shellcheck disable=SC2086,SC2029  # SSHO is a word list; args expand locally on purpose
remote() { ssh $SSHO "$HOST" "$@"; }

cfg=$(remote "sudo -n bastille cmd $JAIL sshd -T" 2>/dev/null)
for want in 'allowusers borgwarehouse' 'passwordauthentication no' \
  'allowtcpforwarding no' 'permittty no' 'permitrootlogin no' 'port 22'; do
  printf '%s\n' "$cfg" | grep -qix "$want"  # OpenSSH 10.6 prints mixed case
  result "sshd -T: $want" $?
done

# shellcheck disable=SC2016  # $1 and the SQL are for the jail's node
creds=$(remote "sudo -n jexec -U borgwarehouse $JAIL /usr/local/bin/node -e '
const D = require(\"/home/borgwarehouse/app/node_modules/.pnpm/better-sqlite3@13.1.1/node_modules/better-sqlite3\");
const c = new D(\"/home/borgwarehouse/app/config/better_auth.sqlite\", {readonly: true});
console.log(c.prepare(\"select count(*) n from account where providerId = ?\").get(\"credential\").n);
'" 2>/dev/null)
r=1; [ "$creds" = 0 ] && r=0
result "no stored password for any account (${creds:-?})" "$r"

env=$(remote "sudo -n bastille cmd $JAIL sh -c 'procstat -e \$(pgrep -u borgwarehouse node)'" 2>/dev/null)
printf '%s' "$env" | grep -q 'gnubin'
result "app PATH has the GNU shim" $?
! printf '%s' "$env" | grep -q 'BLOCKSIZE='
result "app env has no BLOCKSIZE" $?
printf '%s' "$env" | grep -q 'SSH_SERVER_FINGERPRINT_ED25519=SHA256:'
result "app knows the host key fingerprint" $?

# daemon(8) must reopen the log on newsyslog's SIGHUP (-H), else output
# goes to an unlinked file after rotation. Force one rotation, then the
# supervisor must hold the new log's inode. (daemon retitles itself, so
# its flags are not visible in ps.)
# shellcheck disable=SC2016  # expands inside the jail
rot=$(remote "sudo -n jexec $JAIL sh -c '
  newsyslog -F -f /usr/local/etc/newsyslog.conf.d/borgwarehouse.conf; sleep 2
  ino=\$(stat -f %i /var/log/borgwarehouse.log)
  fstat -p \$(cat /var/run/borgwarehouse.pid) | awk -v i=\$ino \"\\\$6 == i\" | wc -l'" 2>/dev/null)
r=1; [ "${rot:-0}" -gt 0 ] && r=0
result "app supervisor reopens its log on rotation" "$r"

mnt=$(remote "mount -t nullfs" 2>/dev/null)
for m in repos app/config; do
  printf '%s\n' "$mnt" | grep -q "on .*/jails/$JAIL/root/home/borgwarehouse/$m "
  result "nullfs mount $m" $?
done

remote "sudo -n bastille cmd $JAIL cat /etc/cron.d/borgwarehouse" 2>/dev/null \
  | grep -q 'libexec/borgwarehouse/cron status'
result "hourly status job in /etc/cron.d" $?
remote "sudo -n bastille cmd $JAIL service cron status" >/dev/null 2>&1
result "cron running in the jail" $?

exit "$fail"
