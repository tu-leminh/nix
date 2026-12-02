# 0004. SMART: one short self-test a week, no long tests, no scrub

Date: 2026-12-01 · Status: accepted · Refs: nix#38

## Context
Long tests take hours to a day on the big HDDs and slow the pool; the health
attributes are watched continuously anyway (smartctl_exporter, alerts). A
scheduled bcachefs scrub was also considered and rejected as unnecessary load.

## Decision
smartd `DEVICESCAN`, `-a -s S/../../7/02`: one short test per disk on Sunday
02:00, covering disks plugged in later. No long tests, no scheduled scrub.

## Consequences
Surface defects show up through attributes and reads, not proactive scans.
Run a long test or scrub by hand when a disk looks suspect.
