# 0006. Boot: one ESP for now, a pool that mounts degraded

Date: 2026-12-02 · Status: accepted, revisit · Refs: nix#31, nix#36

## Context
The pool survives a missing member (2 replicas, `degraded=very`), but `/boot`
lives only on the 2T Crucial. A second ESP on the Samsung NVMe was planned
(evacuate it, repartition to a 1G ESP plus a pool partition, sync `/boot`
after each switch); it was deferred to keep things simple.

## Decision
- The root mounts by the pool's external UUID with `degraded=very`; an initrd
  unit waits up to 30s for every member first, so a slow disk doesn't start a
  needless degraded mount, while a dead one still boots.
- systemd-boot boot counting and 10 generations; initrd SSH for remote rescue;
  the SAS HBA driver is in the initrd.

## Consequences
If the Crucial dies, the box won't boot until an ESP is rebuilt from the
installer ISO. Revisit the Samsung ESP when touching that disk.
