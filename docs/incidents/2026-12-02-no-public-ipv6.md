# 2026-12-02: No public IPv6 after the initrd network change

Refs: nix#36, nix#45

## What happened
From the 10:03 reboot the host had only its ULA: no public IPv6 address and no
IPv6 default route, so pods had no IPv6 either. Torrent clients showed no IPv6
address and trackers reported them unconnectable over IPv6. IPv4 was fine.

## Root cause
The initrd network (rescue SSH, nix#36) leaves its addresses on the NIC.
NetworkManager found the NIC configured and adopted it as an external
connection instead of activating the "lan" profile, so SLAAC never ran.
`flushBeforeStage2` did not prevent it.

## Fix
`keep-configuration=no` for that NIC (matched by MAC), so NetworkManager
activates "lan" at startup; applied live with `nmcli con up lan` (nix#45).

## Lessons
After any network change, check `ip -6 route` for a default route and
`nmcli con show --active` for "lan", not just IPv4. Inbound IPv6 also needs the
router's IPv6 firewall to allow the torrent ports to the node's `::100` address.
