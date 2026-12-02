# 0002. Erasure coding on as the pool default

Date: 2026-11-21, reaffirmed 2026-12-02 · Status: accepted · Refs: nix#4, nix#40

## Context
EC was turned off once because parity read-modify-write stalled the SMR laptop
HDDs. It is no longer experimental in bcachefs, uses otherwise idle CPU, and
adapts to the devices present (it does not need a fixed disk count), so more
HDD room gives it more to work with.

## Decision
`erasure_code=1` pool-wide; tier1 keeps 3 replicas (3+2 with EC). Off for
`/data/tier3` (1 replica) and `/var` (SSD-only stripes can't form: only two SSDs
share a bucket size, the Samsung uses 1M buckets).

## Consequences
If HDD stalls return, set `--erasure_code=0` on the affected directory and bump
the tiering stamp in `storage-services.nix`. Issue nix#4 tracks it.
