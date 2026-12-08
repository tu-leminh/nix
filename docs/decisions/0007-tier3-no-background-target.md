# 0007. tier3 has no background target; spill onto the SSDs stays

Date: 2026-12-08 · Status: accepted · Supersedes: the tier3 background target in 0001

## Context
The media pool is meant to run near full (~11 TB, ~500 GB kept free by qui's
cleanup, argohome decision 0004). With tier3's background target `hdd`, a
download that spills onto the SSDs while the HDDs are full is moved back as
soon as cleanup frees HDD space, and the next download spills again: the SSDs
become a buffer that churn keeps passing through.

## Decision
- `/data/tier3`: foreground `hdd`, background target `none`, promote `none`,
  1 replica. Writes go to the HDDs while they have room; spill onto the SSDs
  stays where it landed.
- Cleanup deletes the lowest-ranked torrents first, wherever they are, so over
  time the SSDs hold mostly long-lived, high-ranked torrents and see less churn.
- Rejected: a pinned SSD folder with qui move rules sized to the free SSD space
  (qui only sees whole-pool free space, so it needs manual tuning); un-pinning
  tier3 (every download would be written to the SSDs first).

## Consequences
- The SSDs fill up over time; /var (k3s's datastore) and metadata share them.
  argohome alerts when the SSDs drop below 100 GB free (a 500 GB threshold
  would fire all the time once spill fills them, by design).
- Nothing moves when this is applied: existing data stays where it is.
