# 11. Observability: watch the database, the containers and the app on one timeline

**Goal:** see what a load is doing while it runs, at every layer: SQL, tablet servers, storage, the cluster's shape, container resources and the application. Then break something and watch each layer react. This is the monitoring you'd want on the NACHA pipeline before its first production file.

**Time:** 30 minutes. **Needs:** experiment 6b's tables (`scripts/create-wide.sh`).

## Start the cluster with monitoring

```bash
scripts/teardown.sh
scripts/up.sh --monitoring
```

This adds four containers to the lab:

| Container | What it does | URL |
|---|---|---|
| `yblab-prometheus` | Scrapes every target every 5 s and stores 1 day | http://localhost:9090 |
| `yblab-grafana` | The dashboard (no login) | http://localhost:3000 |
| `yblab-docker-stats` | Per-container CPU, memory, network and disk, from the Docker API (`monitoring/docker_stats_exporter.py`) | (internal) |
| the Java loader | Serves its own metrics on `:9464` while it runs | (internal) |

Open http://localhost:3000. The **YugabyteDB lab** dashboard is the home page. Check http://localhost:9090/targets: every target should be `UP` except `loader`, which is up only while a load runs.

The extra containers use about 500 MB of memory.

## What is scraped

Every YugabyteDB process publishes Prometheus metrics at `/prometheus-metrics`:

| Port | Process | Examples |
|---|---|---|
| 9000 | tserver | write RPC latency, WAL bytes, flushes, compactions, leaders, follower lag, memory |
| 7000 | master | cluster metadata, load balancer |
| 13000 | YSQL | statements per second and their latency, by type |

Look at one yourself: `docker exec yb-1 curl -s http://yb-1:9000/prometheus-metrics | grep log_bytes_logged`. Table-level metrics carry `table_name` and `namespace_name` labels. The dashboard filters them to the `yugabyte` database.

## The dashboard

![dashboard during a wide load with a node kill](../docs/img/exp11-dashboard.png)

| Row | Panels | Question it answers |
|---|---|---|
| **Workload** | rows inserted/s per table; YSQL statements/s; YSQL insert latency; write RPC latency (avg, p99); write RPCs/s per node | How much work, how fast, and is it spread evenly? |
| **Storage I/O** | WAL bytes/s; flush and compaction bytes/s; SST size per table | Where do the bytes go? Compaction often writes more than the load itself. |
| **Cluster shape** | leaders per node; tablet replicas per node; follower lag | Is the cluster balanced? What happens during a split or a failure? |
| **Resources** | CPU, memory against the limit, disk writes, network, per container; tserver memory and block cache | Which resource runs out first? |
| **Application** | loader rows/s, retries, reconnects; batch latency p50/p99; HikariCP active, idle and waiting connections | Is the app waiting on the database, the network or its own pool? |

## Run 1: a load, watched

```bash
scripts/create-wide.sh
SHAPE=wide ROWS=250000 scripts/run-loader.sh
```

That takes about 1 to 2 minutes. While it runs, set the dashboard to "Last 5 minutes" and look at:

1. **Rows inserted/s (DB) and loader rows/s (app).** They should match. If the app counts more, something is lost; if the DB counts more, something else is writing.
2. **WAL vs compaction bytes/s.** Every row is written to the WAL on all 3 nodes, then flushed, then rewritten by compactions. Add the curves up: how many bytes reach disk for each byte of payment data? That's write amplification.
3. **Leaders per node.** As `payments_wide` splits (experiment 2's low thresholds), new tablets appear and the load balancer moves leaders around.
4. **Batch latency p99 vs YSQL insert latency.** The gap is the client side: building rows, the network, waiting on the pool.
5. **Memory vs limit.** Each node should stay under its 2 GB line. The tserver's own budget is 1 GiB (experiment 6b).

## Run 2: kill a node mid-load

```bash
scripts/create-wide.sh
SHAPE=wide ROWS=600000 scripts/run-loader.sh > /tmp/load.log 2>&1 &
until grep -q '^Loading' /tmp/load.log; do sleep 1; done   # Maven build done, rows flowing
sleep 15; echo "stopping yb-3";  docker stop yb-3
sleep 30; echo "starting yb-3";  docker start yb-3
wait
tail -8 /tmp/load.log
source scripts/env.sh; ysql yb-1 -c "select count(*), count(distinct payment_id) from payments_wide"
```

The kill is timed from the loader's `Loading` line, not from the start of the script: the Maven build takes a variable amount of time, and a fast machine (a MacBook loads wide rows at about 12k rows/s) would otherwise finish before the kill. Watch the log live in another tab with `tail -f /tmp/load.log`. If the load still ends before yb-3 is back, raise `ROWS`. 600k wide rows take about 4 GB of disk across the three nodes; `scripts/teardown.sh` frees it.

The test run below used 250k rows on a slower cloud box, with the kill 45 s after the start.

In a test run, the loader printed:

```
  connection lost (08006: An I/O error occurred while sending to the backend.), reconnecting
  connection lost (08006: Batch entry 0 INSERT INTO payments_wide ...), reconnecting
  connection lost (08006: ...), reconnecting
Done: 250,000 rows in 79.5s = 3,145 rows/s, 3 retried batches, 3 reconnects
```

and the count was **exactly 250,000 rows, 250,000 distinct**. Your count should equal `ROWS` exactly. What to look at on the dashboard:

1. **Write RPC latency p99 spikes** at the kill. Writes to yb-3's tablets wait until Raft elects new leaders and the old leaders' leases expire. Experiment 3 measured that stall at about 16 s.
2. **Leaders per node:** yb-3's leaders move to yb-1 and yb-2. After yb-3 returns, the load balancer moves some back over the next minute.
3. **Follower lag** spikes on yb-3 after it restarts, while it catches up from the leaders' WALs.
4. **Loader reconnects and retries:** the 3 connections that were on yb-3 died (`08006`). The loader took new connections from the pool (the smart driver sent them to live nodes) and replayed the batches that were in flight. Other batches hit a transient error while leaders moved (`GetTransactionStatus RPC timed out`, a server-side `XX000`) and were retried on the same connection.
5. **Rows/s dips but doesn't stop.**

### Why the count is exact

A batch that failed with a lost connection may or may not have committed: the client can't tell. So the loader treats every replay as possibly a duplicate, and every INSERT is `ON CONFLICT (payment_id) DO NOTHING`. The retry rules are in `PaymentsLoader.retryInPlace` and `connectionLost`:

| Error | SQLSTATE | What the loader does |
|---|---|---|
| Serialization failure, deadlock | `40001`, `40P01` | Retry on the same connection |
| Server-side transient (RPC timeout during failover, shutdown) | `XX…`, `57…`, `58…` | Retry on the same connection |
| Connection lost | `08…`, or the pool's "Connection is closed" | New connection, replay the batch |
| Data or SQL error | `22…`, `23…`, `42…` | Fail: retrying won't help |

Before this experiment, the loader retried only `40001`/`40P01`. The first node-kill test failed: it threw on the lost connection, and the other threads kept the JVM running with no work. Observability is how you find gaps like that before production does.

## Try it

- Run the same kill with `SHAPE=split`. Do the retries and the dip look different?
- Kill yb-1 instead of yb-3. yb-1 is where `scripts/env.sh` runs its commands, and its master may be the leader. What changes on the master's own metrics?
- Run `scripts/hot-row.sh 32 30` (experiment 5) with the dashboard open. Which panel shows the hot row? (Hint: compare write RPCs per node with YSQL statements per node.)
- **Out of syllabus:** add a Grafana alert rule that fires when any node's memory goes above 90% of its limit for 30 s. Where does Grafana send it, and what would you wire it to for the NACHA pipeline?
- **Out of syllabus:** YugabyteDB also exports metrics per tablet rather than per table (look up the `/prometheus-metrics` query parameters). When would you need that, and what does it cost Prometheus?

## NACHA mapping

The same layers apply to the pipeline on AWS:
- **Metrics stack:** Amazon Managed Service for Prometheus with Amazon Managed Grafana, or CloudWatch.
- **Database:** the same `/prometheus-metrics` endpoints, or the vendor's managed metrics.
- **Containers:** ECS/EKS container insights instead of `docker-stats`.
- **Application:** the same Micrometer metrics from the Spring Batch workers, plus pipeline metrics the lab doesn't have: entries per file, file-level lag against the cutoff, and returns per batch.

The node-kill test is your **failover drill**: run it before go-live and after every major upgrade, and check the totals reconcile exactly.
