# 6. (Optional) Java loader with the YugabyteDB smart driver

**Goal:** load payments from Java the way the NACHA pipeline will, with the cluster-aware smart driver, batched inserts and retries, and see connections spread across nodes.

**Time:** 10 minutes (first run downloads Maven dependencies). **Needs:** experiment 2's `payments` table.

## Run

```bash
ROWS=1000000 THREADS=8 BATCH=1000 scripts/run-loader.sh
```

The script runs Maven and the JVM in a `maven:3.9-eclipse-temurin-21` container **on the lab's Docker network**. The cluster advertises itself as `yb-1/yb-2/yb-3`, and the smart driver connects to the addresses the cluster reports (`yb_servers()`), which your Mac can't resolve. Inside the network they resolve. Dependencies are cached in the `yblab-m2` volume, which `teardown.sh` removes.

Code: `java-loader/src/main/java/lab/PaymentsLoader.java`.

- URL `jdbc:yugabytedb://yb-1:5433,yb-2:5433,yb-3:5433/yugabyte?load-balance=true&reWriteBatchedInserts=true`
- HikariCP pool of `THREADS` connections; each thread commits `BATCH` rows per transaction.
- Retries a batch on transient errors (`40001`, `40P01`, server-side `XX`/`57`/`58`) up to 10 times with backoff, and replaces a connection whose node went away (`08xxx`). Every INSERT is `ON CONFLICT (payment_id) DO NOTHING`, so a replayed batch can't double-insert. Experiment 11 tests this with a node kill.

## What to look at

1. **"Rows written per node the connection landed on"**: in a test run, 200k rows split ~73k/76k/51k over the three nodes. Without `load-balance=true` every connection would land on yb-1.
2. **Throughput**: ~9,700 rows/s in a test run (8 threads, batch 1000, 4 vCPU). Compare with `scripts/load-payments.sh` (~50k rows/s), which generates rows server-side with no network round trips. The gap is client-side cost and round trips.
3. Tune and rerun: `BATCH=100`, `BATCH=5000`, `THREADS=2`, `THREADS=32`. Find where it stops scaling on your laptop.
4. **Combine with experiment 3**: run the loader, `docker stop yb-3` mid-load, and check the final count is exact (`select count(*) from payments`). Note the stall and any retries.
5. Pre-split vs auto-split: recreate `payments` with `SPLIT INTO 12 TABLETS` and compare rows/s.

## NACHA mapping

This is the skeleton of the pipeline's "load entry details" stage: idempotent batches keyed by `payment_id`, a retry policy for serialization errors, and a pool spread over nodes. The loader makes retries safe with `INSERT ... ON CONFLICT (payment_id) DO NOTHING`: a batch replayed after a timeout, whose first attempt may have committed, can't double-insert.
