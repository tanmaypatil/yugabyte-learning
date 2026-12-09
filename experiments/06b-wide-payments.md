# 6b. Wide payments: a realistic row in three shapes

**Goal:** see what a production-sized payment row costs. Real payment tables carry 200 to 300 columns. This experiment measures load speed, bytes per row and query time for three ways of storing one, so the NACHA pipeline's schema is a measured choice rather than a guess.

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

**Three shapes of the same 249 fields:**

| Shape | Tables | Idea |
|---|---|---|
| `wide` | `payments_wide` (249 columns) | Every field a real column |
| `split` | `payments_core` (26 hot columns) + `payments_detail` (the other 223 in one JSONB) | Hot table small, cold detail written once |
| `hybrid` | `payments_hybrid` (153 dense columns + one `sparse` JSONB) | Real columns for fields every row has, JSONB only for the sparse groups |

Values are synthetic but sized realistically: `varchar(n)` filled to about 2/3 of `n`, `char(n)` to `n`. SQL and Java loaders follow the same rules (`lab_fill_expr` in `sql/06b-functions.sql`, `WideRows.java`), so they write the same data.

## Run

```bash
scripts/create-wide.sh                               # tables + row generators

# Load the same 40k payments into each shape, from Java (8 threads, batch 1000)
SHAPE=wide   ROWS=40000 scripts/run-loader.sh
SHAPE=split  ROWS=40000 scripts/run-loader.sh
SHAPE=hybrid ROWS=40000 scripts/run-loader.sh

# Compare with the 12-column table from experiment 6
scripts/create-payments.sh && ROWS=40000 scripts/run-loader.sh

scripts/table-size.sh payments payments_wide payments_core payments_detail payments_hybrid
scripts/sql.sh sql/06b-queries.sql      # run it twice; use the second run's times
```

There's also a server-side loader, `scripts/load-wide.sh wide|split|hybrid N`. It's useful for bigger runs, but the Java numbers are the ones that match the pipeline.

## Results from a test run (4 vCPU cloud box, 40k rows)

**Load, Java, 8 threads, batch 1000:**

| Shape | Time | Rows/s |
|---|---|---|
| narrow (12 columns) | 1.6 s | 24,273 |
| wide (249 columns) | 9.3 s | 4,317 |
| split (core + JSONB) | 7.6 s | 5,229 |
| hybrid | 8.0 s | 4,976 |

**Size per row** (`table-size.sh`; disk is one replica after compaction, so RF3 stores 3× this):

| Table | Disk bytes/row | Logical bytes/row |
|---|---|---|
| payments (narrow) | 81 | 160 |
| payments_wide | 2,267 | 2,186 |
| payments_core | 142 | 288 |
| payments_detail (JSONB) | 2,909 | 5,328 |
| payments_hybrid | 2,186 | 2,414 |

**Queries** (`sql/06b-queries.sql`, second run, ms):

| Query | wide | split | hybrid |
|---|---|---|---|
| Q1. Read 1,000 whole payments by id | 148 | 137 | 78 |
| Q2. Read 1,000 payments, 3 fields | 13 | 8 | 8 |
| Q3. Posting summary: scan + join to batch headers | 78 | 38 | 58 |
| Q4. Find IAT payments (sparse field) | 27 | 59 | 37 |
| Q5. Status update, 10,000 rows | 470 | 385 | 586 |
| Q5b. Update one field inside the JSONB, 10,000 rows | | 873 | |

## What to look at

1. **Width costs load speed.** 249 columns load about 5× slower than 12. The rows are about 14× bigger, so per byte the wide load is actually more efficient: the fixed cost per row and per batch gets spread over more data. For a 1M-payment file, that's the difference between seconds and minutes. It's a real input to your cutoff SLA.
2. **JSONB is not free on disk.** `payments_detail` is the biggest table: every row stores all ~140 key names again. Logically it's 2.4× the size of the same fields as columns (5,328 vs 2,186 bytes). Compression narrows that on disk, but not fully.
3. **NULL columns are nearly free.** The wide table's 95 sparse columns cost little, because YugabyteDB packs a row into one value and NULLs take almost no space. That's why hybrid isn't smaller than wide on disk: moving sparse fields to JSONB saves nothing when they're mostly NULL anyway.
4. **The hot table wins the hot paths.** Posting reads (Q2), the posting summary (Q3) and status updates (Q5) are fastest on the 142-byte `payments_core`. A scan reads about 16× fewer bytes on disk than the wide table.
5. **But a field inside JSONB is expensive to change.** Q5b rewrites the whole ~3 KB document to change one field, which makes it the slowest update. Anything the pipeline updates (status, screening result, posting reference) belongs in a real column.
6. **Sparse lookups are fastest on a real column** (Q4). With JSONB you can add a GIN index or an expression index on `(sparse->>'iat_iso_destination_country')`. Try it.
7. **Headers in their own tables.** Q3 joins every payment to `payment_batch` to group by effective date and SEC code. That join is cheap: there are only 40 batch rows. Check it with `EXPLAIN (ANALYZE, DIST)`.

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
- **JSONB:** only truly sparse or variable data (IAT, returns and NOC, remittance, bank-specific extras).
