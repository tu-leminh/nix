# 0009. BFQ and queue depth 32 on the HDDs

Date: 2026-12-20 · Status: accepted

## Context
4K remuxes played from Jellyfin dropped frames while something else used the
same HDD. The trigger was Jellyfin's first-play subtitle extraction, which
reads a whole 76 GB file while playback reads the same disk at ~8 MB/s; the
10T SAS drive (hdd2) sat at 100% busy and playback fell to 0.7x. The pool's
media (tier3) is on the HDDs only and the SSDs have no room for it.

The HDDs ran mq-deadline, and the SAS drive accepted 254 queued commands, so
its firmware reordered for throughput and the scheduler barely mattered.

## Decision
All rotational disks get the BFQ scheduler and a queue depth of 32, by udev
rule. The SSDs keep `none`.

Tested on hdd2 with fio for 90 s per run: a 10 MB/s "playback" reader against
a flat-out reader (S1) and a flat-out writer (S2).

| Setup | S1 playback MB/s | S2 playback MB/s | Worst wait | Background kept | Busy s/GB |
|---|---|---|---|---|---|
| mq-deadline, depth 254 (before) | 10.1 | 6.7 | 1.7–2.3 s | 100% | 6.5–6.8 |
| mq-deadline, depth 32 | 10.5 | 8.0 | 1.5 s | ~100% | 6.1–7.0 |
| mq-deadline, depth 32, read_expire 150 | 10.2 | 6.7 | 1.4 s | ~100% | 6.2–7.1 |
| **BFQ, depth 32** | **10.3** | **10.3** | 1.1 s | 70–78% | 7.0–7.1 |
| mq-deadline, depth 8 | 7.7 | 6.2 | 1.8 s | more | 5.8–6.6 |
| BFQ, depth 8 | 4.5 | 9.0 | 1.9 s | less | 8.0–9.2 |

BFQ at depth 32 was the only setup to hold playback in both cases. Afterwards a
remux played for 30 minutes with background load and no dropped frames.

Rejected: a shorter mq-deadline `read_expire` (no gain); a lower queue depth
(worse); the SATA SSDs as a read cache (doesn't help the first play, ssd0 has
no room to leave the SSD tier); pinning the library to a new 4 TB SSD (cost;
kept as the next step if this isn't enough).

## Consequences
- Bulk work on an HDD (scrub, reconcile moves, subtitle extraction, downloads)
  gets a fair share instead of the whole disk while something else reads it,
  so it takes longer.
- BFQ favours reads over background writes: downloads to tier3 can slow
  during playback.
- bcachefs's own threads (moves, promotes) count as one process to BFQ.
- It only changes request order: no extra I/O, data placement unchanged.
