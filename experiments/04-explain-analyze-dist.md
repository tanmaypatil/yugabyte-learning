# 4. EXPLAIN (ANALYZE, DIST)

**Goal:** read the distributed part of a query plan: how many storage read requests (RPCs to tablets) and rows scanned each plan costs, and how indexes change that.

**Time:** 15 minutes. **Needs:** payments with ~1M rows (experiment 2).

## Run

```bash
scripts/sql.sh sql/04-explain.sql
```

Or interactively: `docker exec -it yb-1 bin/ysqlsh -h yb-1` and paste queries from the file.

## What to look at

The `DIST` option adds `Storage Table Read Requests`, `Storage Index Read Requests`, `Storage Rows Scanned` and `Catalog Read Requests` per node and in total. Results from a test run with 1M rows and 12 tablets:

| query | plan | read requests | rows scanned | time |
|---|---|---|---|---|
| A. `payment_id = 424242` | Index Scan on pkey | 1 | 1 | ~1 ms |
| B. `payment_id BETWEEN 1000 AND 2000` | **Seq Scan**, storage filter | 6 (12 ops) | 1,000,100 | ~220 ms |
| C. `trace_number = ...`, no index | Seq Scan | 6 (12 ops) | 1,000,100 | ~165 ms |
| D. same, with HASH index on trace_number | Index Scan | 1 index + 1 table | 2 | ~1 ms |
| E. `file_id = 3 AND batch_number = 7` (ASC index) | Index Scan | 1 index + 1 table (12 ops) | 1,000 | ~5 ms |
| E'. same with covering index `INCLUDE (payment_id, amount_cents)` | Index **Only** Scan | 1 index | 1,000 | ~1.4 ms |
| F. `count, sum` per batch for file 3 | Index Only Scan, partial aggregate | 99 | 100,000 | ~50 ms |

Lessons:

1. **A range on a HASH key can't use the key.** B scans every row on every tablet. If you need ranges, use `ASC` (range sharding) for that column, or a range index.
2. **`Storage Filter`** means the filter was pushed down to the tservers. Good, but they still read every row.
3. **Index Scan = 2 hops** (index tablet, then table tablets). E shows `Table Read Ops: 12`: the 1,000 matching rows are spread over all 12 table tablets by hash.
4. **Covering indexes** remove the second hop. Include every selected column, the primary key too: with only `INCLUDE (amount_cents)` the planner still did an Index Scan with a table hop.
5. **Catalog Read Requests** are high the first time a connection touches a table (metadata cache warm-up). Run the query twice and they drop.
6. **Read requests are paged.** F reads 100k index rows in 99 requests: YSQL fetches ~1024 rows per request (`yb_fetch_row_limit`). Try `SET yb_fetch_row_limit = 10000;` and rerun F.
7. **Partial Aggregate: true** (B, C) means `count/sum` was pushed down to the tablets, which return one partial result each.

Also try `EXPLAIN (ANALYZE, DIST, DEBUG)` for the per-RocksDB metrics (seeks, nexts).

## NACHA mapping

Batch control records need `count` and `sum(amount)` per batch, and returns processing looks up by `trace_number`. Those are queries D, E and F, so a pipeline schema wants a HASH index on `trace_number` and an ASC index on `(file_id, batch_number)`, ideally covering.
