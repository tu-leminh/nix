# 2026-12-02: False "Disk added" notices for pool members

Refs: nix#41, nix#42

## What happened
Testing the APM udev rule with `udevadm trigger --action=add` sent two "Disk
added" notices for hdd0 and hdd1, both saying "not in the pool".

## Root cause
The hot-plug script treated the replayed event as a new disk, and checked pool
membership with blkid, which fails at random on a member while the pool writes
its superblock.

## Fix
The script exits for any disk the mounted pool already uses
(`/sys/fs/bcachefs/<uuid>/dev-*/block`); blkid only probes detached disks.

## Lessons
Don't trust blkid on a mounted bcachefs member; ask the kernel's sysfs instead.
`udevadm trigger` replays events to every rule, notifiers included.
