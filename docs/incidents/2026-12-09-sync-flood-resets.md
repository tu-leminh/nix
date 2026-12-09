# 2026-12-07, 2026-12-09: Hardware resets ("data fabric sync flood")

Status: open, root cause not confirmed

## What happened
The box reset itself twice and was back in about a minute each time: 2026-12-07
19:12 and 2026-12-09 15:59 (+07). On the next boot the kernel logged the AMD
reset reason `[0x08000800]: an uncorrected error caused a data fabric sync
flood event`. The journal simply stops; no shutdown, no OS error beforehand.
bcachefs replayed its journal cleanly. The stop on 2026-12-07 05:50 → 10:45 has
no reset reason and was likely a real power-off.

## Ruled out so far
- Power: the public IPv4 and the IPv6 prefix were unchanged, so the router
  stayed up.
- Load and heat: both resets came with disks and CPU nearly idle; CPU ~68 °C,
  SAS HBA 60 °C, NVMe ≤ 71 °C.
- RAM overclock: one 16 GB DDR5 stick at JEDEC 4800 MT/s, 1.1 V.
- PCIe: no AER errors on any device (counters reset at boot, though).
- The 10T SAS disk: short self-test passed, no grown defects or uncorrected
  errors.

## Suspects
The LSI SAS3008 HBA (added ~2026-12-02; the resets began 2026-12-07), the RAM
stick, the board firmware (BIOS AM5IB019, 07/2025) or the power supply.

## Monitoring added (hosts/homelab/nixos/hardware-monitoring.nix)
rasdaemon records machine-check, AER and memory errors; an ntfy "Unclean
restart" notice with the reset reason at boot; PCIe AER and rasdaemon counts as
metrics, alerted on in argohome. Next reset: check `ras-mc-ctl --summary` and
`--errors`, and the AER counters before it.

## Next steps once confirmed
Reseat the HBA and RAM, give the HBA airflow, memtest86+ overnight, a newer
BIOS, `pcie_aspm=off` if the HBA is implicated.
