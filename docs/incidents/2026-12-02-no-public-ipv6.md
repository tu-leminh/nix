# 2026-12-02: No public IPv6 after the initrd network change

Refs: nix#36, nix#45, nix#47

## What happened
From the 10:03 reboot the host had only its ULA: no public IPv6 address and no
IPv6 default route, so pods had no IPv6 either. Torrent clients showed no IPv6
address and trackers reported them unconnectable over IPv6. IPv4 was fine.

Once the address was back, q3 was still unconnectable over IPv6: peers' SYNs
reached the NIC and got no answer.

## Root cause
The initrd network (rescue SSH, nix#36) leaves its addresses on the NIC.
NetworkManager found the NIC configured and adopted it as an external
connection instead of activating the "lan" profile, so SLAAC never ran.
`flushBeforeStage2` did not prevent it.

The second part was older and hidden by the first: Cilium serves NodePorts
only on its NodePort addresses, by default one per family that prefers private
ones. For IPv6 that was the ULA node IP, so traffic to the public address went
to the host stack, where nothing listens. A NodePort test from the node itself
passes anyway, because socket-LB translates local connections before any of
this.

## Fix
`keep-configuration=no` for that NIC (matched by MAC), so NetworkManager
activates "lan" at startup; applied live with `nmcli con up lan` (nix#45).
Cilium's `nodePort.addresses` set to every address (nix#47).

## Lessons
After any network change, check `ip -6 route` for a default route and
`nmcli con show --active` for "lan", not just IPv4. Test a NodePort from
outside, or watch a real peer's handshake with tcpdump; a local test proves
nothing. `cilium-dbg shell -- db/show node-addresses` lists which addresses
serve NodePorts.
