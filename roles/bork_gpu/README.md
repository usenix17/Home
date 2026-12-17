# bork_gpu

Diagnostics for bork's RTX 3060 Ti dropping off the PCIe bus.

## The problem

Since 2026-11-26 the GPU in SLOT 2 (root port `00:02.0`) has dropped off
the bus four times: an AER Uncorrected Fatal **Surprise Down** error,
then NVIDIA Xid 79. There are no corrected errors beforehand and no
errors from any other device at the time, and every drop happened at
idle. After a drop the card answers `ffff` to config reads, and warm
reboots often fail POST with the no-graphics beep code. The fans have
also sometimes not spun at power-on. Suspects: the card, its PCIe power
cable, or the slot.

## What this role does

- Adds `pcie_aspm=off` to the kernel command line through
  `/etc/default/grub.d/bork-gpu.cfg` (takes effect at the next boot). The
  root port shows ASPM L1 enabled; a link that fails to leave L1 at idle
  is a known cause of this kind of drop.
- Runs `gpu-log.service`, which writes one CSV line of GPU state every
  10 s to the journal: power draw, clocks, temperature, fan, PCIe link
  and the throttle reasons. A `hw_power_brake_slowdown` or `hw_slowdown`
  of `Active` just before a drop points at the power feed.

Read it with `journalctl -t gpu-log`. Around a drop:
`journalctl -t gpu-log --since "<time> -5min" --until "<time>"`.

## Undo

Delete `/etc/default/grub.d/bork-gpu.cfg`, run `update-grub`, and
`systemctl disable --now gpu-log`.
