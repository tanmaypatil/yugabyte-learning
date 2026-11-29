# 10. Backup and point-in-time restore (PITR)

**Goal:** recover from "someone deleted 10 batches of today's file" by rewinding the database to a moment just before the mistake, without restoring from last night's backup.

**Time:** 15 minutes. **Needs:** `payments` with data.

## Two kinds of backup

| | how | good for |
|---|---|---|
| **Snapshot schedule + PITR** | `yb-admin create_snapshot_schedule`: distributed snapshots kept for a retention window | undoing mistakes within minutes or hours, in place |
| **Logical dump** | `ysql_dump` | moving data, schema history, small tables |

Production also has full and incremental backups to S3 via YugabyteDB Anywhere or Aeon. **Out of syllabus:** look up how those relate to snapshots.

## Run

```bash
source scripts/env.sh
scripts/create-payments.sh 3 && scripts/load-payments.sh 50000

# 1. Snapshot every 1 minute, keep 1440 minutes (24 h), for the yugabyte database
ybadmin create_snapshot_schedule 1 1440 ysql.yugabyte
ybadmin list_snapshot_schedules           # copy the schedule "id"; wait for a first snapshot

# 2. Write one row AFTER the first snapshot (proves we restore to a time, not just a snapshot)
ysql yb-1 -c "update payments set individual_name = 'AFTER SNAPSHOT' where payment_id = 7"

# 3. Note the good time, in UTC, to the microsecond
ysql yb-1 -tAc "select to_char(now() at time zone 'UTC','YYYY-MM-DD HH24:MI:SS.US')"

# 4. The mistake
ysql yb-1 -c "delete from payments where file_id = 1 and batch_number <= 10"
ysql yb-1 -c "select count(*) from payments"

# 5. Rewind
ybadmin restore_snapshot_schedule <schedule-id> "<good time from step 3>"
ybadmin list_snapshot_restorations        # wait for "state": "RESTORED"

# 6. Check
ysql yb-1 -c "select count(*), count(*) filter (where individual_name = 'AFTER SNAPSHOT') from payments"
```

## What to look at

1. **Test-run numbers:** 50,000 rows → `DELETE 9999` → 40,001 → restore → **50,000 rows, and payment 7 still says `AFTER SNAPSHOT`** even though that update came after the last snapshot. PITR replays history up to the exact time you give, not just to the nearest snapshot.
2. **Restore is in place and whole-database.** Everything in `ysql.yugabyte` goes back, including writes made *after* the mistake. In a real incident you might restore into a clone instead. **Out of syllabus:** look up YugabyteDB's *instant database cloning* (`CREATE DATABASE ... CLONE ... AS OF`).
3. **The cost:** snapshots keep old versions of rows (history retention) for the whole window. Longer retention means more disk and compaction work.
4. **Logical dump**, for comparison:
   ```bash
   docker exec yb-1 postgres/bin/ysql_dump -h yb-1 -U yugabyte -d yugabyte -t payments -f /tmp/payments.sql
   docker exec yb-1 ls -lh /tmp/payments.sql
   ```
   It's a plain SQL file (`CREATE TABLE` plus `COPY`). In the test run it was 6.9 MB for 50k payments.

## Cleanup

```bash
ybadmin delete_snapshot_schedule <schedule-id>
```

## NACHA mapping

A bad deploy that double-posts or deletes entries during the 2 PM same-day window can't wait for a nightly restore. PITR to the minute before the deploy, then replaying the file through your idempotent pipeline, is a realistic recovery plan. It's also why your design keeps the raw NACHA file and the outbox: they let you rebuild state *after* the restore point.
