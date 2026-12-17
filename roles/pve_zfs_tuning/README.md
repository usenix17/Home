# pve_zfs_tuning

ZFS module options for the Proxmox hosts. The role writes
`/etc/modprobe.d/zfs.conf`, rebuilds the initramfs when it changes, and
sets any parameter whose live value differs, so no reboot is needed.

| Option | Value | Why |
|---|---|---|
| `zfs_arc_max` | 2 GiB | Each host has 32 GiB and gives 24 GiB to its Talos VM. iGPU passthrough pins all of that RAM, so it cannot swap or balloon. With a 4 GiB ARC the host OOM killer took VM 102 (`talos-hb1-9mk`) on 2026-12-13. ARC adds little here: Longhorn caches inside the guests |
| `zfs_dirty_data_max` | 512 MiB | Keeps txgs small so the USB-C `fast-storage` pool does not stall `txg_sync` under Longhorn write load |
| `zfs_txg_timeout` | 5 s | Same reason: frequent, small syncs |

Override per host in `host_vars` with the whole `pve_zfs_tuning_options`
dict.
