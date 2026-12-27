#!/bin/sh
# Check sshguard and the Wazuh feed for the BorgWarehouse jail.
# Usage: sh test_sshguard.sh [HOST] [JAIL]
# Injects fake sshd failures from 203.0.113.77 (TEST-NET-3), expects a
# pf block, then removes it. Wazuh on mimir will alert on them too.
set -u
HOST=${1:-mimir.starnix.net}
JAIL=${2:-borgjason}
PROBE=203.0.113.77
SSHO="-o IdentitiesOnly=yes -o CertificateFile=$HOME/.ssh/id_ed25519-cert.pub -i $HOME/.ssh/id_ed25519"
fail=0

result() {
  if [ "$2" -eq 0 ]; then printf 'ok   %s\n' "$1"; else printf 'FAIL %s\n' "$1"; fail=1; fi
}

# shellcheck disable=SC2086,SC2029  # SSHO is a word list; args expand locally on purpose
remote() { ssh $SSHO "$HOST" "$@"; }
jcmd() { remote "sudo -n bastille cmd $JAIL $*" 2>/dev/null; }

jcmd pfctl -s info | grep -q 'Status: Enabled'
result "pf enabled in the jail" $?
jcmd pfctl -s rules | grep -q 'block .*from <sshguard>'
result "pf blocks the <sshguard> table" $?
jcmd service sshguard status >/dev/null
result "sshguard running" $?
jcmd cat /usr/local/etc/sshguard.whitelist | grep -qx '192.168.1.0/24'
result "LAN is whitelisted" $?

# No persistent blacklist: a stale job on Jason's machine must not get
# his own address banned for good.
! jcmd ps -ww -ax -o args= | grep -q 'sshg-blocker.* -b '
result "no persistent sshguard blacklist" $?

jcmd pfctl -t sshguard -T delete "$PROBE" >/dev/null
i=0
while [ $i -lt 5 ]; do
  jcmd logger -p auth.info -t "'sshd-session[99999]'" \
    "'Invalid user probe$i from $PROBE port 4242'"
  i=$((i + 1))
done
r=1
for _ in 1 2 3 4 5 6 7 8 9 10; do
  if jcmd pfctl -t sshguard -T show | grep -q "$PROBE"; then r=0; break; fi
  sleep 2
done
result "repeated failures from $PROBE get blocked" $r
jcmd pfctl -t sshguard -T delete "$PROBE" >/dev/null

# Open files, not ossec.log: its "Analyzing file" line is gone after rotation.
remote "sudo -n sh -c 'procstat -f \$(pgrep wazuh-logcollector)'" \
  | grep -q "/usr/local/bastille/jails/$JAIL/root/var/log/auth.log"
result "mimir's Wazuh agent reads the jail auth.log" $?

exit "$fail"
