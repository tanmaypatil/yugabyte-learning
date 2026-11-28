# 1. Observe tablets and leaders

**Goal:** see how a table becomes tablets, how each tablet has 3 replicas (RF3), and that one replica per tablet is the Raft leader that serves reads and writes.

**Time:** 10 minutes. **Needs:** `scripts/up.sh` done.

## Run

```bash
scripts/sql.sh sql/01-observe.sql
scripts/tablets.sh originators
```

`sql/01-observe.sql` creates `originators` with `SPLIT INTO 3 TABLETS`, inserts 100 rows, and prints `yb_table_properties` and `yb_hash_code` for a few keys.

## What to look at

1. **`yb_table_properties('originators'::regclass)`**: `num_tablets = 3`, `num_hash_key_columns = 1` (the first primary-key column is HASH sharded by default), `is_colocated = f`.
2. **`yb_hash_code(originator_id)`**: every key hashes into 0 to 65535. Each tablet owns a contiguous range of that space.
3. **`scripts/tablets.sh originators`** (wraps `yb-admin list_tablets ysql.yugabyte originators 0`): one row per tablet with its hash range, like `[0x0000, 0x5554]`, and its leader. The "Leaders per node" footer should show one leader on each node. The load balancer spreads leaders.
4. Match the two up. Key 3 hashes to about 2116 (0x0844), so it lives in the `[0x0000, 0x5554]` tablet.
5. **Master UI** at http://localhost:7000:
   - *Tables* → `originators` shows the tablets and, for each, the replicas with the LEADER/FOLLOWER role.
   - *Tablet Servers* shows per-node tablet and leader counts (user + system tablets).
6. **TServer UI** at http://localhost:9000/tablets lists the tablet *peers* that live on yb-1. Every node hosts a replica of every tablet (RF3 on 3 nodes), but each node leads only some.
7. Optional, from SQL only: `SELECT tablet_id, partition_key_start, partition_key_end FROM yb_local_tablets WHERE table_name = 'originators';`

## Questions to answer for yourself

- Why does a 3-node RF3 cluster store every row 3 times, and what does adding a 4th node change? (Hint: replicas spread over 4 nodes, each holds ~3/4 of data.)
- A write to key 3 goes to which node first? (The leader of its tablet. It commits once 2 of 3 replicas have it.)

## NACHA mapping

Hash sharding on `payment_id` spreads one file's 1M entries evenly over all nodes. That's good for insert throughput, but "give me all entries of batch 7 in file 3" then touches every tablet. Experiment 4 shows the cost and fixes it with a range index.
