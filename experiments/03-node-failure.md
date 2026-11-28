# 3. Node failure and leader failover

**Goal:** kill a node while queries run and watch Raft elect new leaders, then bring the node back and watch it catch up and get leaders back.

**Time:** 15 minutes. **Needs:** experiment 2 loaded (payments with 12 tablets).

## Run

Terminal 1, a query every second (via yb-1):

```bash
source scripts/env.sh
while true; do ysql yb-1 -tAc "select now()::time(0), count(*) from payments where payment_id between 1 and 50000"; sleep 1; done
```

Terminal 2:

```bash
scripts/tablets.sh payments | tail -5    # leaders per node before
docker stop yb-3                         # hard stop of node 3 (master + tserver)
scripts/tablets.sh payments | tail -5    # leaders now only on yb-1 and yb-2
```

Wait a minute or two, then:

```bash
docker start yb-3
sleep 60; scripts/tablets.sh payments | tail -5   # leaders rebalanced back to 4/4/4
```

## What to look at

1. **The pause.** In a test run of this repo, one query after `docker stop` took **~15 s**, then everything was normal again. That's the window where yb-3's leaders are gone and followers have to notice (Raft heartbeats, leader lease ~2s, plus the YSQL client's RPC retry timing). No query failed. Note how long yours takes.
2. **Leaders moved**: the 4 that were on yb-3 now sit on yb-1 and yb-2.
3. **yb-3 still shows ALIVE for a while** in `ybadmin list_all_tablet_servers` and the master UI *Tablet Servers* page. The master marks a tserver dead only after `tserver_unresponsive_timeout_ms` (60s). Watch it flip to DEAD.
4. **Writes still work** with 2 of 3 replicas (majority). Try `scripts/load-payments.sh 10000` while yb-3 is down.
5. **No re-replication here.** With RF3 on 3 nodes there's nowhere to put a third copy. On a bigger cluster the master would re-create replicas after `follower_unavailable_considered_failed_sec` (15 min).
6. **After restart** yb-3 catches up from the Raft log (or a remote bootstrap if it was down long), and the load balancer moves leaders back.

## Variations

- **Stop the master leader.** Find it with `ybadmin list_all_masters`. If it's yb-1, run the queries through yb-2 (`ysql yb-2 ...`) and the admin commands still work (the helper switches to yb-2). Ports 5433/7010 on your Mac belong to yb-1, so use 5434/7001.
- **Lose two nodes.** `docker stop yb-2 yb-3`. Reads and writes stop: no majority. This is the RF3 limit. Start them again.
- **`docker pause yb-3`** instead of stop. That's a hung node rather than a dead one; compare the pause length.

## NACHA mapping

A file loader in the middle of posting 1M entries sees one ~15s stall, not a failure. Your pipeline's timeouts and retries have to tolerate that. If your JDBC socket timeout is 5s you'll see errors and need idempotent retries (experiment 6 retries batches on 40001).
