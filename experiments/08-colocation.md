# 8. Colocated tables

**Goal:** see how many small tables can share **one** tablet, why that makes joins and metadata cheap, and when a table should opt out.

**Time:** 10 minutes. **Needs:** cluster up.

## Why it exists

Every table normally gets its own tablets (at least 1, often 3 to 12), each with 3 Raft replicas. A pipeline with 50 small reference tables (originators, ODFI banks, holiday calendar, SEC codes, return reason codes...) would mean 150+ tablets × 3 replicas of overhead for a few MB of data, and every join between them would cross tablets. **Colocation** puts all of a database's small tables into one shared tablet.

## Run

```bash
scripts/sql.sh sql/08-colocation.sql
```

It creates the database `refdata WITH COLOCATION = true`, three small tables, and one big table that opts out with `WITH (COLOCATION = false)`.

## What to look at

1. **`yb_table_properties`:** the three reference tables show `is_colocated = t`, `num_tablets = 1` and the **same `tablegroup_oid`**. `payment_events` shows `f` and its own 3 tablets.
2. **Same tablet UUID.** Check with yb-admin:
   ```bash
   source scripts/env.sh
   ybadmin list_tablets ysql.refdata originators 0
   ybadmin list_tablets ysql.refdata odfi_banks 0
   ```
   In the test run both printed the same tablet ID: the two tables literally live in the same tablet. The range shows `range: [<start>, <end>)`, meaning no hash split.
3. **The join plan.** The `EXPLAIN (ANALYZE, DIST)` at the end shows **1 Storage Read Request per side**, against the same tablet.
4. **The flip side:** one tablet means one leader on one node. A colocated table that suddenly gets heavy writes becomes a hot spot. Move it out. Pre-2.20 versions needed a dump and restore for that; look up how your version does it.

## Try this

Connect with `docker exec -it yb-1 bin/ysqlsh -h yb-1 -d refdata`, create a fourth small table, and confirm it is colocated without you asking.

## NACHA mapping

Reference data your pipeline reads on every entry (originator config, ODFI routing, holiday calendar for settlement dates, return codes) belongs in a colocated database or tablegroup. Payments, journal entries and the outbox are big and write-heavy, so they get their own hash-sharded tablets.
