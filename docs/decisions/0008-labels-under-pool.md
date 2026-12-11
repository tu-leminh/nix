# 0008. Labels under `pool.`; tier3's background target is every device

Date: 2026-12-11 · Status: accepted · Supersedes: 0007

## Context
0007 set tier3's background target to `none` so that data spilling onto the
SSDs while the HDDs are full stays there. bcachefs doesn't work that way: with
no background target it uses the foreground target instead
(`bch2_io_opts_fixups`, bcachefs 1.39.7), so tier3 extents on the SSDs still
carried `background_target=hdd` and reconcile queued 1.74 TB to move back.
bcachefs has no target meaning "any device" either. The labels were `ssd.*`
and `hdd.*`, with no common parent.

## Decision
- Every device label moves under `pool.`: `pool.ssd.nvme0`, `pool.ssd.nvme1`,
  `pool.ssd.ssd0`, `pool.hdd.hdd0..2`. Targets name the new groups:
  pool-wide metadata, foreground and promote `pool.ssd`, background
  `pool.hdd`; `/var` `pool.ssd`.
- `/data/tier3`: foreground `pool.hdd`, background `pool`, promote `none`.
  Writes go to the HDDs while they have room; anything elsewhere is already
  inside `pool`, so nothing is moved.
- Rejected: tier3 foreground `none` (nothing moves, but new torrents are
  written to the SSDs too); accepting the move back (the churn 0007 was
  avoiding).

## Consequences
- The SSDs fill up over time; /var (k3s's datastore) and metadata share them.
  argohome alerts on low SSD free space (label `pool.ssd.*`).
- The old `ssd` and `hdd` groups stay in the superblock with no devices;
  bcachefs never deletes a group. A target naming them finds no devices.
- Relabelling moves no data. Changing the options rescans the extents
  (reconcile).
