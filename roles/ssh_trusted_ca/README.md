# ssh_trusted_ca

Makes sshd trust the OpenBao SSH user CA(s): writes `ssh_ca_keys` (a list
of OpenSSH public keys, one per line) to `/etc/ssh/trusted-CA.pem` and sets
`TrustedUserCAKeys`. The `freebsd`, `nsscache` and `omnios` roles include
it; `playbooks/ssh_trusted_ca.yml` runs it alone on group `ssh_ca_trust`,
with no other side effects (use this, not the `freebsd` role, whose
`ipa-enroll` rotates the keytab).

## Rotating the CA

1. Create the new CA in OpenBao (`usenix17/vault`, `ssh.tf`) on a new mount.
2. Append its public key to `ssh_ca_keys`; run the playbook. Hosts now
   trust both CAs.
3. Point the signers (`roles/gcert`, `roles/hermes_ssh`) at the new mount.
4. After the longest certificate TTL has passed and every gcert copy is
   updated, drop the old key from `ssh_ca_keys` and run the playbook.

Re-audit which hosts trust a CA before step 4:
`sshd -T | grep -i trustedusercakeys` on every host.
