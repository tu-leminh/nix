# 0001. SSD/HDD tiering; tier3 on the HDDs only

Date: 2026-12-02 · Status: accepted; tier3 background target superseded by 0007, then 0008 · Refs: nix#40

## Context
Until the 10T SAS drive arrived, the pool had no foreground/background/promote
targets: the 500G WD Blue alone couldn't absorb foreground writes (it sat at 97%
while the NVMe was at 68%), and bcachefs can't move data off a target that is
itself out of room. With 10T of HDD the HDD tier finally has room. Separately,
the 2T Crucial (also the only boot disk, see 0006) was taking ~160 GB/day of
writes, mostly torrents, media and metrics in tier3.

## Decision
- Pool: `foreground_target=ssd`, `background_target=hdd`, `promote_target=ssd`,
  `metadata_target=ssd`. Writes land on SSDs, move to HDDs, hot reads are cached
  back on SSDs. This is bcachefs's main advantage over plain RAID.
- `/data/tier3`: 1 replica, no EC, foreground and background `hdd`,
  `promote_target=none`: bulk data never touches the SSDs.
- Rejected: no pool-wide caching (defeats the point of bcachefs); cheap SSDs
  as a dedicated promote target, deferred for simplicity.

## Consequences
- Crucial writes should drop well below 160 GB/day; check Homepage "Written 24h".
- tier3 has one copy: losing an HDD loses the tier3 data on it.
- The move after switching saturates disks for hours and slows the k3s datastore
  (see incidents/2026-12-02-reconcile-slows-k3s.md).
