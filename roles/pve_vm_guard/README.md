# pve_vm_guard

Restarts a Proxmox VM that died without anyone stopping it.

On 2026-12-13 the host OOM killer on pve2 killed VM 102 (Talos node
`talos-hb1-9mk`). Proxmox does not restart a killed VM unless it is an HA
resource, so the node stayed down for 3.7 days.

## Why not Proxmox HA

HA arms the watchdog on every node that runs an HA resource. A node that
loses corosync quorum for about a minute then hard-resets itself. All five
hosts share one network, so a switch reboot would reset every host at once.
HA also cannot move these VMs (passed-through iGPU, local storage), so the
only thing it would add is the restart.

## What it does

A timer runs `/usr/local/sbin/pve-vm-guard.sh` every minute. For each
stopped VM with `onboot: 1`, it starts the VM when the latest Proxmox task
for that VM is `qmstart`, `qmreset` or `qmreboot`. A VM that was stopped
through Proxmox (`qm stop`, `qm shutdown`, the web UI) has a stop task as
its latest task and is left alone.

Guards:

- Nothing happens in the first 5 minutes after boot (`pve-guests` is
  starting VMs then).
- Locked VMs (backup, migration) are skipped.
- After 3 restarts of one VM within an hour it gives up on that VM.

Everything is logged with the tag `pve-vm-guard`:
`journalctl -t pve-vm-guard`.

## Keeping a VM down

Stop it through Proxmox, or turn the guard off for it with
`qm set <vmid> --onboot 0`. A shutdown from inside the guest (for example
`talosctl shutdown`) leaves no Proxmox task, so the guard restarts it.
