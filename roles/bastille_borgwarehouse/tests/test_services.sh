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
  printf '%s\n' "$cfg" | grep -qx "$want"
  result "sshd -T: $want" $?
done

env=$(remote "sudo -n bastille cmd $JAIL sh -c 'procstat -e \$(pgrep -u borgwarehouse node)'" 2>/dev/null)
printf '%s' "$env" | grep -q 'gnubin'
result "app PATH has the GNU shim" $?
! printf '%s' "$env" | grep -q 'BLOCKSIZE='
result "app env has no BLOCKSIZE" $?
printf '%s' "$env" | grep -q 'SSH_SERVER_FINGERPRINT_ED25519=SHA256:'
result "app knows the host key fingerprint" $?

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
