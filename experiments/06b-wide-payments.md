# 6b. Wide payments: a realistic row in four shapes

**Goal:** see what a production-sized payment row costs. Real payment tables carry 200 to 300 columns. This experiment measures load speed, bytes per row and query time for four ways of storing one, so the NACHA pipeline's schema is a measured choice rather than a guess.

**Time:** 20 minutes. **Needs:** a fresh cluster (`scripts/teardown.sh && scripts/up.sh`). Wide rows fill memory fast, so start clean.

## The model

**File and batch headers are stored once**, not on every payment:

| Table | Rows | Columns |
|---|---|---|
| `payment_file` | 1 per file (here 100,000 payments) | 12 file header fields (`fh_*`) |
| `payment_batch` | 1 per batch (here 1,000 payments) | 14 batch header fields: SEC code, company, effective and settlement dates, ... |

Each payment carries only `file_id` and `batch_id`. Repeating the headers would store 26 columns × 1M rows to hold a handful of distinct values.

**The payment itself, 249 entry-level columns** in 13 groups: identity and keys, entry detail, addenda, IAT (international), parties and customer, routing and method of payment, screening and risk, posting and ledger, returns and NOC, fees and FX, status timeline, audit, custom attributes. See `sql/06b-wide-schema.sql`.

Like real data, **some groups are sparse**: IAT fields are set on 2% of rows, returns on 5%, NOC on 1%, addenda on 25%, custom attributes on 30%. Everything else is set on every row.

**Four shapes of the same 249 fields:**

| Shape | Tables | Idea |
|---|---|---|
| `wide` | `payments_wide` (249 columns) | Every field a real column |
| `split` | `payments_core` (26 hot columns) + `payments_detail` (the other 223 in one JSONB) | Hot table small, cold detail written once |
| `hybrid` | `payments_hybrid` (153 dense columns + one `sparse` JSONB) | Real columns for fields every row has, JSONB only for the sparse groups |
| `typed` | `payments_tcore` (the same 26 hot columns) + `payments_tdetail` (the other 223 as typed columns) | Split without JSONB: sparse fields are ordinary columns, mostly NULL |

The four shapes vary two things, so they form a grid:

| | Sparse fields as columns | Sparse fields in JSONB |
|---|---|---|
| **1 table** | wide | hybrid |
| **2 tables (hot core + detail)** | typed | split |

- **Is JSONB worth it?** Compare across a row: wide with hybrid, typed with split. Only the JSONB changes.
- **Is a separate hot table worth it?** Compare down a column: wide with typed, hybrid with split.

Values are synthetic but sized realistically: `varchar(n)` filled to about 2/3 of `n`, `char(n)` to `n`. SQL and Java loaders follow the same rules (`lab_fill_expr` in `sql/06b-functions.sql`, `WideRows.java`), so they write the same data.

## Run

```bash
scripts/create-wide.sh                               # tables + row generators

# Load the same 40k payments into each shape, from Java (8 threads, batch 1000)
SHAPE=wide   ROWS=40000 scripts/run-loader.sh
SHAPE=split  ROWS=40000 scripts/run-loader.sh
SHAPE=hybrid ROWS=40000 scripts/run-loader.sh
SHAPE=typed  ROWS=40000 scripts/run-loader.sh

# Compare with the 12-column table from experiment 6
scripts/create-payments.sh && ROWS=40000 scripts/run-loader.sh

scripts/table-size.sh payments payments_wide payments_core payments_detail payments_hybrid payments_tcore payments_tdetail
scripts/sql.sh sql/06b-queries.sql      # run it twice; use the second run's times
```

There's also a server-side loader, `scripts/load-wide.sh wide|split|hybrid|typed N`. It's useful for bigger runs, but the Java numbers are the ones that match the pipeline.

## Results from a test run (4 vCPU cloud box, 40k rows)

Single runs, so treat small gaps as noise. `payments_core` and `payments_tcore` are identical tables, and their Q5 times still differ by about 40% (307 vs 428 ms). Only gaps bigger than that mean something here.

**Load, Java, 8 threads, batch 1000:**

| Shape | Time | Rows/s |
|---|---|---|
| narrow (12 columns, experiment 6) | 1.6 s | 24,273 |
| wide (249 columns) | 10.3 s | 3,878 |
| split (core + JSONB) | 7.7 s | 5,214 |
| hybrid | 9.0 s | 4,441 |
| typed (core + typed detail) | 9.8 s | 4,089 |

All four wide shapes load at about the same speed: the cost is the 249 fields, not how they're stored.

**Size per row** (`table-size.sh`; disk is one replica after compaction, so RF3 stores 3× this):

| Table | Disk bytes/row | Logical bytes/row |
|---|---|---|
| payments (narrow) | 81 | 160 |
| payments_wide | 2,266 | 2,186 |
| payments_core | 289 | 288 |
| payments_detail (JSONB) | 2,902 | 5,328 |
| payments_hybrid | 1,885 | 2,414 |
| payments_tcore | 286 | 288 |
| payments_tdetail (typed) | 1,553 | 1,934 |

Logical size is the stable number. Disk size varies by 10 to 20% from run to run with compression and compaction timing.

**Queries** (`sql/06b-queries.sql`, second run, ms):

| Query | wide | split | hybrid | typed |
|---|---|---|---|---|
| Q1. Read 1,000 whole payments by id | 86 | 84 | 43 | 56 |
| Q2. Read 1,000 payments, 3 fields | 11.6 | 4.7 | 5.9 | 5.2 |
| Q3. Posting summary: scan + join to batch headers | 74 | 33 | 33 | 23 |
| Q4. Find IAT payments (sparse field) | 19.5 | 54 | 29 | 19.4 |
| Q5. Status update, 10,000 rows | 365 | 307 | 484 | 428 |
| Q5b. Update a cold field (`ofac_status`), 10,000 rows | 559 | 1,124 (JSONB) | 637 | 389 |
| Q5c. Update a sparse field (`ext_attr_01`), 10,000 rows | 704 | 1,058 (JSONB) | 1,098 (JSONB) | 523 |

"(JSONB)" marks where the field sits inside a JSONB document, so `jsonb_set` rewrites the whole document.

## What to look at

1. **Width costs load speed.** 249 columns load about 5× slower than 12. The rows are about 14× bigger, so per byte the wide load is actually more efficient: the fixed cost per row and per batch gets spread over more data. For a 1M-payment file, that's the difference between seconds and minutes. It's a real input to your cutoff SLA.
2. **JSONB is not free on disk.** `payments_detail` is the biggest table: every row stores all ~140 key names again. Logically it's 2.4× the size of the same fields as columns (5,328 vs 2,186 bytes). Compression narrows that on disk, but not fully.
3. **NULL columns are nearly free.** The wide table's 95 sparse columns cost little, because YugabyteDB packs a row into one value and NULLs take almost no space. That's why hybrid isn't smaller than wide on disk: moving sparse fields to JSONB saves nothing when they're mostly NULL anyway.
4. **The hot table wins the hot paths.** Posting reads (Q2), the posting summary (Q3) and status updates (Q5) are fastest on the 142-byte `payments_core`. A scan reads about 16× fewer bytes on disk than the wide table.
5. **But a field inside JSONB is expensive to change.** In Q5b and Q5c, every JSONB update is the slowest of its row, about 2× to 3× the typed column. That holds even for hybrid's small `sparse` document (Q5c). Anything the pipeline updates (status, screening result, posting reference) belongs in a real column.
6. **Typed beats JSONB.** Compare typed with split: same tables, same core. The typed detail is about half the size on disk and a third of the size logically. It's faster for sparse lookups (Q4) and about 3× faster to update (Q5b). JSONB bought nothing here, because packed rows already store NULL columns almost for free.
7. **Sparse lookups are fastest on a real column** (Q4). With JSONB you can add a GIN index or an expression index on `(sparse->>'iat_iso_destination_country')`. Try it.
8. **Headers in their own tables.** Q3 joins every payment to `payment_batch` to group by effective date and SEC code. That join is cheap: there are only 40 batch rows. Check it with `EXPLAIN (ANALYZE, DIST)`.

## Memory: why the lab sets `memory_limit_hard_bytes`

YugabyteDB sizes its memory, including the block cache, from the machine's RAM, and it can't see Docker's `mem_limit`. Without a limit, a node in a 2 GB container believed it could use a ~2.9 GB block cache. Scans and compactions over wide rows filled it until Docker killed a process. `docker-compose.yml` now gives each node a budget: master 256 MiB and tserver 1 GiB, leaving room for YSQL backends. Override with `YB_MASTER_MEM_BYTES` / `YB_TSERVER_MEM_BYTES` in `.env`. The same rule applies on Kubernetes: set the memory flags to match the pod's limit.

Watch it during a load: `docker stats`, and the tserver's mem-trackers page at http://localhost:9000/mem-trackers.

## Stretch

- Scale to 400k or 1M rows per shape (`ROWS=1000000`), then run `table-size.sh` and `06b-queries.sql` again. Do the gaps grow or shrink?
- Try `BATCH=100` and `BATCH=5000` for `SHAPE=wide`. Is the best batch size the same as for the 12-column table?
- Add a partial expression index, `CREATE INDEX ON payments_hybrid ((sparse->>'iat_iso_destination_country')) WHERE sparse ? 'iat_iso_destination_country'`, and rerun Q4. Does the planner use it? (The synthetic country value is the same on every IAT row; the point is the plan, not the filter.)
- Move 2 or 3 batch fields (`effective_entry_date`, `sec_code`) back onto `payments_core` and compare Q3. That's denormalization: when is it worth it?

## NACHA mapping

This is the core table design decision for the pipeline:
- **Headers:** store `payment_file` and `payment_batch` once each, and keep only `file_id` and `batch_id` on the entry.
- **Hot table:** what every stage reads or updates (ids, amount, routing, method of payment, status, posting refs).
- **Real columns:** dense fields and anything you filter, join, aggregate or update.
- **Detail table:** every other field the NACHA spec defines, as typed columns, sparse ones too (IAT, returns, NOC, addenda). Packed rows make NULLs nearly free.
- **Repeating data in a child table, not JSONB or arrays:** CTX can carry up to 9,999 addenda per entry. Use `payment_addenda (payment_id, addenda_seq, ...)` with `PRIMARY KEY (payment_id HASH, addenda_seq ASC)`. All of one payment's addenda then sit in one tablet, in order, and are read with one range scan.
- **JSONB:** only data you can't model ahead of time (per-originator custom fields) or a write-once copy of the raw record. Never update fields inside it on a hot path.
