# 2. Automatic tablet splitting

**Goal:** start a `payments` table at **1 tablet**, load 100 then 1M NACHA-like entries, and watch the master split it into many tablets and move leaders around.

**Time:** 15 minutes. **Needs:** cluster up. The 1M load takes ~20 to 60s depending on the laptop.

## Why the thresholds are lowered

Defaults split at 512 MB per tablet in the low phase, and at 10 GB in the high phase. 1M payments is ~150 MB, so nothing would happen. `docker-compose.yml` sets these master flags:

| flag | lab value | default |
|---|---|---|
| `enable_automatic_tablet_splitting` | true | true |
| `tablet_split_low_phase_size_threshold_bytes` | 4 MB | 512 MB |
| `tablet_split_low_phase_shard_count_per_node` | 4 | 1 |
| `tablet_split_high_phase_size_threshold_bytes` | 16 MB | 10 GB |
| `tablet_split_high_phase_shard_count_per_node` | 8 | 24 |
| `tablet_force_split_threshold_bytes` | 64 MB | 100 GB |

It also sets the tserver flag `memstore_size_mb=8` (default 128). Splitting only looks at **SST file size on disk**, and rows sitting in the memtable don't count. Small memtables flush quickly.

Check what is live: http://localhost:7000/varz (search `tablet_split`).

## Run

```bash
scripts/sql.sh sql/02-payments-schema.sql     # creates payments ... SPLIT INTO 1 TABLETS
scripts/load-payments.sh 100
scripts/tablets.sh payments                   # 1 tablet, range [0x0000, 0xFFFF]

scripts/load-payments.sh 1000000              # 10 chunks of 100k
watch -n 5 scripts/tablets.sh payments        # or re-run it every few seconds
```

No `watch` on macOS? `brew install watch`, or `while true; do clear; scripts/tablets.sh payments; sleep 5; done`.

## What to look at

1. **100 rows: nothing happens.** 1 tablet, one leader, a few KB.
2. **During the 1M load** you see `[0x0000, 0xFFFF]` become two halves, then quarters, and so on. In a test run of this repo it went 1 → 3 during the load and settled at **12 tablets** (4 per node × 3 nodes) within a minute.
3. **Leaders are unbalanced at first.** Children inherit the parent's leader. Right after splitting, one test run had 6/4/2 leaders. The load balancer then evens it out. Watch the footer of `tablets.sh`.
4. **Master UI → Tables → payments**: tablet sizes, and the split parent tablets disappearing.
5. **`yb_table_properties` can lag.** In testing it reported 6 tablets while `list_tablets` showed 12, because the YSQL layer caches table metadata. Treat `yb-admin list_tablets` as the truth.
6. **Inserts kept going during splits.** No errors in the loader. Splits are online.

## Try next

- Drop and recreate the table with `SPLIT INTO 12 TABLETS` and time the same 1M load. Pre-splitting avoids the single-tablet hot spot at the start. That's what you'd do for a known-large daily NACHA table.
- Force a flush and see sizes: `source scripts/env.sh; ybadmin flush_table ysql.yugabyte payments`.

## NACHA mapping

A file processor that writes into a fresh partition or table each day starts with every write going to one tablet, which is one leader on one node. Auto-splitting rescues you after the fact. Pre-splitting (or hash sharding with a sensible `SPLIT INTO`) means you never hit that phase.
