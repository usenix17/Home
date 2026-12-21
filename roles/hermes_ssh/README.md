# hermes_ssh

SSH access for Hermes Agent (the LLM agent in the `hermes` container on
bork) using short-lived certificates from the OpenBao SSH CA. The agent
never holds an OpenBao credential.

## How it works

- **OpenBao** (`usenix17/vault`, `hermes.tf`): signing role
  `ssh-client-signer-ed25519/roles/hermes` (principal `hermes` only,
  `permit-pty` only, ed25519, 1h), policy `hermes-ssh-sign`, AppRole `hermes-ssh`.
- **Targets** (group `hermes_ssh_targets`): a local `hermes` account with a
  locked password and no `authorized_keys`. Hosts already trust the CA
  (`TrustedUserCAKeys`), and with no `AuthorizedPrincipalsFile` a cert for
  principal `hermes` logs in only as `hermes`. Sudo is an exact list of
  commands (`defaults/main.yml`, plus `hermes_ssh_sudo_commands_extra` per
  host). Never add wildcards: in sudoers they also match spaces and `../`.
- **Signer** (group `hermes_ssh_signer`, bork): `hermes-ssh-cert.timer`
  runs every 20 minutes as root, logs in with the AppRole from
  `/etc/hermes-ssh/{role_id,secret_id}` and writes a fresh 1h
  `id_ed25519-cert.pub` into the agent's `~/.ssh`. Stop the timer and the
  agent loses access within the hour.
- **Network:** the agent's container has no direct route out. The egress
  gate (`/opt/containers/ollama/hermes/egress/nginx.conf` on bork, not in
  git) relays one port per target (`hermes_ssh_gate_ports`), and the agent's
  `~/.ssh/config` maps each host name to its port. Host keys are read from
  each target by Ansible and pinned in `~/.ssh/known_hosts`.

## Provisioning the AppRole credential (once, operator)

With an admin OpenBao token (`gcert` login):

```sh
bao read -field=role_id auth/approle/role/hermes-ssh/role-id \
  | ssh bork 'sudo install -m 600 /dev/stdin /etc/hermes-ssh/role_id'
bao write -f -field=secret_id auth/approle/role/hermes-ssh/secret-id \
  | ssh bork 'sudo install -m 600 /dev/stdin /etc/hermes-ssh/secret_id'
```

Revoke: `bao list auth/approle/role/hermes-ssh/secret-id`, then
`bao write auth/approle/role/hermes-ssh/secret-id-accessor/destroy
secret_id_accessor=<accessor>`.

## Run

Run the whole group: a target missing from the run (unreachable or
`--limit`) drops out of the agent's `known_hosts` until the next full run.

```sh
ansible-playbook playbooks/hermes_ssh.yml --check --diff
ansible-playbook playbooks/hermes_ssh.yml
```

Adding a target: add it to `hermes_ssh_targets`, give it a port in
`hermes_ssh_gate_ports`, add the matching `server` block to the egress
gate's nginx config, then run the playbook.
