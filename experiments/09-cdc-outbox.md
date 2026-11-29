# 9. Outbox + change data capture (CDC)

**Goal:** publish "payment posted" and "payment returned" events reliably, without dual writes, using the **transactional outbox** pattern and YugabyteDB's **logical replication** (CDC). This is the "outbox to Kafka" stage in your pipeline design, minus Kafka (see the end).

**Time:** 15 minutes. **Needs:** `payments` with some rows (any of experiment 2's loads, or `scripts/create-payments.sh 3 && scripts/load-payments.sh 100`).

## The problem it solves

After posting a payment you must tell downstream systems (notifications, GL, fraud). Writing to the DB *and* then calling Kafka is a **dual write**: crash in between and the two disagree. The outbox pattern writes the event **into a table, in the same transaction** as the business change. A CDC reader then streams committed outbox rows to Kafka. An event exists if and only if the change committed.

## Run

Set up the outbox table, a publication and a replication slot:

```bash
scripts/sql.sh sql/09-outbox.sql
```

Terminal 1, the CDC consumer (leave it running):

```bash
scripts/cdc-watch.sh
```

Terminal 2, post payments:

```bash
scripts/sql.sh sql/09-post-payment.sql
```

`09-post-payment.sql` does three transactions: post payment 42 (commit), post payment 43 (**rollback**), and return payment 40 with R01 (commit).

## What to look at in terminal 1

1. **Changes arrive as committed transactions**: `BEGIN`, the `payments` UPDATE, the `outbox` INSERT, `COMMIT`. Both writes travel together.
2. **The rolled-back transaction never shows up.** No event for payment 43. But notice that the committed events are `event_id` 1 and 3: the rollback burned sequence value 2. Gaps in IDs are normal, so never use them to detect lost events.
3. **You also see `payments` changes**, not just `outbox`. `test_decoding` ignores publications and streams every table. The `pgoutput` plugin, which Debezium and Kafka Connect use, honours the `outbox_pub` publication and would send only outbox rows.
4. **`unchanged-toast-datum`** for columns the UPDATE didn't touch: YugabyteDB's default replica identity (`CHANGE`) sends only changed columns. That's why consumers should read the **outbox payload**, which carries the full event, rather than reconstruct it from table diffs.
5. **Resume after a crash.** Ctrl-C the watcher, run `09-post-payment.sql` again, then restart the watcher. It picks up the new transactions, because the **slot** stores the consumer's position.

Check the slot: `source scripts/env.sh; ysql yb-1 -c "select slot_name, plugin, active from pg_replication_slots"`.

## A gotcha found while building this

With `ALTER TABLE outbox REPLICA IDENTITY FULL` (before images of every row), the stream in the test run failed with `Failed to get the beforeimage for tablet_id ...`. FULL needs extra history retention that this lab doesn't configure. The outbox is insert-only, so the default `CHANGE` is all you need.

## Cleanup

A slot that nobody reads keeps change history around forever. Drop it when you're done:

```bash
source scripts/env.sh; ysql yb-1 -c "select pg_drop_replication_slot('outbox_slot')"
```

(`scripts/teardown.sh` removes everything anyway.)

## To Kafka (out of syllabus)

The production path is **Debezium's YugabyteDB connector** (Kafka Connect) reading the slot with `pgoutput`, plus the Debezium **outbox event router** SMT, which routes each outbox row to a topic by `event_type`. This lab doesn't ship Kafka: Kafka plus Connect needs another 2 to 3 GB of memory next to the 3 nodes on a MacBook Air. Researching and adding it as a compose profile is a good stretch exercise.

## NACHA mapping

Every state change of a payment (RECEIVED → POSTED → SETTLED / RETURNED) writes an outbox event in the same transaction. The CDC stream feeds Kafka, and replay is just re-reading from a slot or topic offset. That gives you the **replayability** and **exactly-once-effect** downstream (with idempotent consumers keyed by `event_id`) that your design doc asks for.
