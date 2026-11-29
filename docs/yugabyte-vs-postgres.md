# YugabyteDB vs PostgreSQL: what this lab taught

"YugabyteDB is Postgres plus high availability" is half right. A more accurate one-liner:

> **YugabyteDB = PostgreSQL's SQL layer on top of a distributed, sharded, Raft-replicated storage engine.**

You get scale-out writes, zero-data-loss failover and multi-region. You pay for them in network latency per query, and you have to design keys and indexes for sharding.

## The differences, with the experiment that shows each

| | PostgreSQL (incl. Patroni / RDS Multi-AZ / Aurora) | YugabyteDB | See |
|---|---|---|---|
| | *Both have the client → database network hop. The rows below are about what happens inside the database after a query arrives.* | | |
| **Writers** | One primary. Standbys or replicas only read. | Every node leads some tablets, so every node takes writes. Write capacity grows with nodes. | Exp 1, 2 (leaders 4/4/5) |
| **Data placement** | Whole database on one machine | Tables split into tablets (hash or range), spread over nodes | Exp 1, 2 |
| **Replication** | Async or sync streaming to standbys, usually async | Raft per tablet: a commit needs a majority (2 of 3), so there's no data loss on one failure | Exp 3 |
| **Failover** | External tooling (Patroni, RDS) promotes a standby | Built in, per tablet. ~16 s stall in this lab, no errors | Exp 3 |
| **Primary key** | B-tree, ordered: ranges are cheap | Default `HASH` on the first column: **ranges scan everything** | Exp 4B |
| **Index lookup** | After the query arrives: index page + heap page read locally, in the same process (microseconds) | After the query arrives: an **internal RPC** to the index tablet's leader, then another to the table tablet's leader, often on other nodes (~0.5-2 ms each). `DIST` counts these | Exp 4D |
| **Covering indexes** | Nice to have | Important: they remove a cross-node hop (12 tablets → 1 here) | Exp 4E′ |
| **Result fetching** | Streams rows locally | Pages of ~1024 rows per RPC (`yb_fetch_row_limit`) | Exp 4F |
| **Multi-row transaction** | Local | Touches many tablets, so it's a distributed transaction (provisional records + status tablet) | Exp 2 pre-split, Exp 6 |
| **Hot rows** | Lock contention on one machine | Same, plus every waiter is queued on one tablet leader on one node | Exp 5 |
| **Geo-distribution** | Not one logical database across regions | Tablespaces pin partitions or leaders to regions | Exp 7 |
| **Many small tables** | Free | Each table costs tablets × replicas, unless **colocated** | Exp 8 |
| **Isolation default** | Read Committed | Read Committed only with `yb_enable_read_committed_isolation=true`; otherwise it maps to Snapshot | compose flags, Exp 5 |
| **CDC** | Logical replication slots | Also slots (pgoutput / test_decoding), but `REPLICA IDENTITY FULL` needs extra setup | Exp 9 |
| **Backup** | pg_dump, base backups + WAL archive (PITR) | `ysql_dump`, distributed snapshot schedules + PITR | Exp 10 |
| **Benchmarks** | One box tells the truth | Laptop numbers mislead: 3 "nodes" on one CPU add hops without adding hardware | Exp 2 pre-split |

## Rules of thumb for designing on YugabyteDB

1. **Choose HASH vs ASC per column deliberately.** HASH for point lookups and spreading writes, ASC for ranges. ASC on a sequential key is a hot spot.
2. **Turn small ranges into lists** when the values are discrete: `= ANY(ARRAY[...])` lets a hash key do batched point lookups (8 ms vs 285 ms in this lab).
3. **Cover hot queries**, and include every selected column, the primary key too.
4. **Keep transactions tablet-local when you can.** Group a batch's rows by key range, or keep batches modest.
5. **Never update one row per payment** (clearing accounts, counters). Summary-post, or shard the counter.
6. **Pre-split known-big tables** (`SPLIT INTO N TABLETS`), and measure on real separate nodes.
7. **Set client timeouts above the failover window** (~20 s), and make retries idempotent.
8. **Colocate reference data.** Give big, write-heavy tables their own tablets.
9. **Use `yb_hash_code()` ranges to split work** across parallel workers.
10. **Check compatibility early.** Most PostgreSQL works, but not all of it (see the assignments).

## Assignments

Each one needs either a small lab on this cluster or some research. Write down your answer *before* you run anything.

1. **Sequential ASC key.** Create `payments_asc` with `PRIMARY KEY (payment_id ASC)`, load 1M rows with `load-payments.sh`'s SQL, and watch `scripts/tablets.sh payments_asc` during the load. Where do the writes go? How does that compare with the HASH table, and why?
2. **Same query, two databases.** Run `docker run --rm -d --name pg -p 5440:5432 -e POSTGRES_HOST_AUTH_METHOD=trust postgres:16`, create the same `payments` table, load 1M rows, and run 4B, 4D and 4E there. Explain every difference in plan and time. (Stop it afterwards with `docker rm -f pg`.)
3. **Distributed vs single-shard transaction.** With `payments` split into 12 tablets, time 10,000 single-row inserts against 10 inserts of 1,000 rows each. Then repeat with a 1-tablet table. Which combination is fastest, and why?
4. **Isolation.** Turn `yb_enable_read_committed_isolation` off (edit `docker-compose.yml`, then `teardown` and `up`). Open two sessions and do a classic lost-update test at Read Committed. What does YugabyteDB actually do?
5. **Compatibility audit (research).** Find YugabyteDB's list of unsupported or partially supported PostgreSQL features for your version. Which ones would your NACHA pipeline (Spring Batch, JPA/JDBC, Flyway or Liquibase) hit?
6. **Failover vs your timeouts.** Set `socketTimeout=5` in the Java loader's JDBC URL, start a 1M-row load, and stop yb-3 halfway. What error do you get? Does the retry logic save the load? Is the final row count exact?
7. **Aurora or YugabyteDB? (design)** Write half a page on which one your phase-1 pipeline should use and at what point phase 2 justifies switching. Use at least three rows of the table above as evidence.
