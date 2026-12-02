# 2026-11-24: Seagate 2T died; k3s stalled during the rebuild

Refs: nix#4, nix#31, nix#33

## What happened
The Seagate ST2000LM007 (hdd2) died. With the default `degraded=ask` the pool
refused to mount, so the host didn't boot. During the rebuild and a mass delete,
k3s's datastore commits failed (`Transaction commit failed`) and k3s exited.

## Root cause
tier3 keeps one copy spread over every disk, so losing any disk loses data and
`ask` blocks the mount. `/var` was on the HDDs then, which can't keep up with
SQLite commits under heavy pool I/O.

## Fix
`degraded=very` on all mounts and a root emergency shell (nix#31); dead disk
removed with `bcachefs device remove --force`; `/var` pinned to the SSDs
(nix#33, decision 0003).

Found 2026-12-02: 814 of q2's 1,106 torrents (small book files in tier3, one
copy) lost their data; qBittorrent shows them as "missing files".

## Lessons
A dead disk must never stop the boot. The label `hdd.hdd2` was reused for the
10T SAS drive.
