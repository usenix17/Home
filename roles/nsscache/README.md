# nsscache

Debian clients pull FreeIPA users and groups from the in-cluster
nsscache-http service (`https://nsscache.starnix.net/{passwd,group}`) into
a local NSS `files` cache, then authenticate with pam_unix. Lookups keep
working when FreeIPA is down. FreeBSD hosts use sssd against FreeIPA
instead.

This role automates the manual steps in the upstream client guide, and
also installs the Vault SSH CA as `TrustedUserCAKeys` (`ssh_ca_keys` must be
set in group_vars or host_vars).

## Docs

- Service and client docs: https://github.com/usenix17/nsscache
  (`README.md`, `CLIENT_SETUP.md`, `OIDC.md`); local checkout `~/nsscache`.
- Server deployment: ArgoCD repo, `applications/nsscache/nsscache.yaml`.

## Run

    ansible-playbook playbooks/nsscache.yml --limit <host>

Hosts with a running sssd are treated as live FreeIPA clients and their
sssd/pam_sss wiring is left alone.
