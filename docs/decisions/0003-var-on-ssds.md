# 0003. /var pinned to the SSDs

Date: 2026-11-24 · Status: accepted · Refs: nix#4, nix#33

## Context
`/var` holds k3s's SQLite datastore, containerd and logs (~40G). On the HDDs the
datastore's commits stall until k3s exits (nix#4, and again on 2026-11-24).

## Decision
`/var`: 2 replicas, no EC, foreground and background `ssd`. It is exempt from
the HDD background target in 0001.

## Consequences
Heavy SSD reads (e.g. a big reconcile) still slow it; see
incidents/2026-12-02-reconcile-slows-k3s.md.
