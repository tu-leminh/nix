# 2026-12-02: Data move to the 10T slows the k3s datastore

Refs: nix#40, decision 0001

## What happened
After enabling SSD/HDD tiering, reconcile moved ~1.6T off the SSDs at ~100 MB/s
for about 5 hours. k3s logged 138 slow SQL statements in 3 hours (up to 26s),
the victoria-metrics and cilium operators restarted once each, and
`NodeDiskIOSaturation` fired. No app went down.

## Root cause
Reconcile reads the SSDs hard (the Crucial was 42% busy, the SAS disk 93%), and
`/var` shares those SSDs.

## Fix
None needed: it ends when reconcile finishes. Track with
`bcachefs fs usage -h /` ("Pending reconcile").

## Lessons
Expect this after any target change that moves a lot of data; schedule such
changes when a few hours of sluggish k3s are acceptable.
